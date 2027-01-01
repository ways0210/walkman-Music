import AVFoundation
import Foundation

// MARK: - 边播边存（旁路续传）
//
// 播放的同时，在后台把这一首按顺序下载一份存到本地缓存：
// · 听完整首 → 缓存就是完整的，下次点开直接读本地，零请求
// · 只听一半就切走 → 已下的部分和续传数据留着，下次接着下，不从头来
//
// 这里刻意"不接管播放器的取流"（不做 AVAssetResourceLoader 那一套）：
// 接管能让流量只走一份，但一旦写错就是所有歌都放不了；旁路最坏也只是"没存上"，
// 播放本身完全不受影响。所以它只是加速用的帮手，不碰播放内核。
//
// 开关：设置 → 播放 → 「边播边存」，默认关（`beans.cache.mirror.enabled`）。

final class AudioMirrorStore {

    static let shared = AudioMirrorStore()
    static let enabledKey = "beans.cache.mirror.enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? false
    }

    private let queue = DispatchQueue(label: "beans.audio.mirror")
    private var task: URLSessionDownloadTask?
    private var currentKey: String?
    private var currentOrigin: AudioPlaybackCache.Origin = .unknown
    private var currentSourceID: String = ""
    private var expectedDuration: Double = 0
    /// 续传数据失效时只允许从零重下一次，避免死循环
    private var restartedFromScratch = false

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 900
        return URLSession(configuration: config)
    }()

    /// 播放稳了以后调用：把这首剩下的部分下完。
    func start(
        remote: URL,
        key: String,
        origin: AudioPlaybackCache.Origin,
        sourceID: String = "",
        expectedDuration: Double = 0,
        delay: Int = 6
    ) {
        guard Self.isEnabled else { return }
        guard AudioPlaybackCache.cachedFile(key: key) == nil else { return }
        queue.async { [weak self] in
            guard let self else { return }
            if self.currentKey == key, self.task != nil { return }
            self.stopLocked(saveResume: true)
            self.currentKey = key
            self.currentOrigin = origin
            self.currentSourceID = sourceID
            self.expectedDuration = expectedDuration
            self.restartedFromScratch = false
            if delay > 0 {
                self.queue.asyncAfter(deadline: .now() + Double(delay)) { [weak self] in
                    guard let self, self.currentKey == key, self.task == nil else { return }
                    self.beginLocked(remote: remote, key: key)
                }
            } else {
                self.beginLocked(remote: remote, key: key)
            }
        }
    }

    /// 切歌/换源时调用：停掉手上的下载，把已下的部分保存成续传数据。
    func stop(saveResume: Bool) {
        queue.async { [weak self] in
            self?.stopLocked(saveResume: saveResume)
        }
    }

    // MARK: - 内部

    private func beginLocked(remote: URL, key: String) {
        task?.cancel()
        task = nil
        // 有上次的断点就接着下，没有再从头
        if let data = try? Data(contentsOf: resumeFile(key: key)), !data.isEmpty {
            let resumed = session.downloadTask(withResumeData: data) { [weak self] url, response, error in
                self?.handleFinished(tempURL: url, response: response, error: error, key: key, remote: remote)
            }
            task = resumed
            resumed.resume()
            PlaybackDiag.shared.log("边播边存：从断点续传 \(key.prefix(8))")
            return
        }
        var request = URLRequest(url: remote)
        request.timeoutInterval = 30
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        let fresh = session.downloadTask(with: request) { [weak self] url, response, error in
            self?.handleFinished(tempURL: url, response: response, error: error, key: key, remote: remote)
        }
        task = fresh
        fresh.resume()
    }

    private func stopLocked(saveResume: Bool) {
        guard let task else { return }
        self.task = nil
        guard saveResume, let key = currentKey else {
            task.cancel()
            return
        }
        let resumeURL = resumeFile(key: key)
        task.cancel { data in
            guard let data, !data.isEmpty else { return }
            try? data.write(to: resumeURL)
        }
    }

    private func handleFinished(
        tempURL: URL?,
        response: URLResponse?,
        error: Error?,
        key: String,
        remote: URL
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            self.task = nil
            // 不是这一首的下载结果，直接丢掉
            guard self.currentKey == key else { return }

            if let error {
                let nsError = error as NSError
                if let data = nsError.userInfo["NSURLSessionDownloadTaskResumeData"] as? Data, !data.isEmpty {
                    try? data.write(to: self.resumeFile(key: key))
                } else {
                    try? FileManager.default.removeItem(at: self.resumeFile(key: key))
                }
                // 断点过期、地址失效：清掉续传，从零再来一次
                if !self.restartedFromScratch {
                    self.restartedFromScratch = true
                    try? FileManager.default.removeItem(at: self.resumeFile(key: key))
                    PlaybackDiag.shared.log("边播边存：续传失败，改从头下一次 \(key.prefix(8))")
                    self.beginLocked(remote: remote, key: key)
                } else {
                    PlaybackDiag.shared.log("边播边存：下载失败，本次放弃（不影响播放）")
                }
                return
            }

            guard let tempURL else { return }
            if let http = response as? HTTPURLResponse, !(200..<300 ~= http.statusCode) { return }
            let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            guard size > 96 * 1024, size < 48 * 1024 * 1024 else {
                PlaybackDiag.shared.log("边播边存：文件大小不合适（\(size / 1024)KB），不存")
                return
            }
            AudioPlaybackCache.importFile(tempURL, key: key, origin: self.currentOrigin)
            try? FileManager.default.removeItem(at: self.resumeFile(key: key))
            // 存下来的是不是这首？时长差太多就删掉，别把错版本留在缓存里
            self.verifyDurationLocked(key: key)
        }
    }

    private func verifyDurationLocked(key: String) {
        guard expectedDuration > 45 else { return }
        guard let file = AudioPlaybackCache.cachedFile(key: key) else { return }
        guard let seconds = Self.audioFileDuration(file), seconds > 5 else { return }
        guard abs(seconds - expectedDuration) > 20 else { return }
        AudioPlaybackCache.remove(key: key)
        UnblockService.noteWrongMatch(id: currentSourceID)
        PlaybackDiag.shared.log("边播边存：存下来的版本不对（\(Int(seconds))s vs \(Int(expectedDuration))s），已删掉")
    }

    /// 读本地音频文件时长（本地文件，同步读一次很快）。
    static func audioFileDuration(_ file: URL) -> Double? {
        let asset = AVURLAsset(url: file)
        let seconds = asset.duration.seconds
        guard seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    private func resumeFile(key: String) -> URL {
        AudioPlaybackCache.directory.appendingPathComponent(key).appendingPathExtension("resume")
    }
}
