import Foundation
import Combine
import CryptoKit

/// 直播录音。
///
/// 不碰播放器（播放器吐出来的音频拿不到），而是对着蜻蜓的直连 mp3 流再拉一路，
/// 把收到的字节原样写进文件，所以录下来就是标准 mp3：
/// 本地能直接放，导出去别的播放器也认，还比整档下载小得多。
final class RadioRecorder: NSObject, ObservableObject {
    static let shared = RadioRecorder()

    @Published private(set) var isRecording = false
    @Published private(set) var seconds = 0
    @Published private(set) var stationName = ""

    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var tempURL: URL?
    private var timer: Timer?
    private var channelId = ""
    private var resId = ""
    private var cover = ""
    private var startedAt = Date()
    private var attempt = 0

    private static let signKey = "Lwrpu$K5oP"

    // MARK: - 对外

    func start(resId: String, name: String, cover: String) {
        guard !isRecording else { return }
        self.resId = resId
        self.stationName = name
        self.cover = cover
        attempt = 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let cid = await RadioMetaService.channelId(forResId: resId) else { return }
            self.channelId = cid
            self.begin()
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        seconds = 0
        timer?.invalidate()
        timer = nil
        task?.cancel()
        session?.invalidateAndCancel()
        task = nil
        session = nil
        handle?.closeFile()
        handle = nil

        guard let url = tempURL else { return }
        tempURL = nil

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int64) ?? 0
        guard size > 1024 else {
            try? FileManager.default.removeItem(at: url)
            return
        }

        let titleFormatter = DateFormatter()
        titleFormatter.dateFormat = "MM-dd HH:mm"
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"

        let id = "rec-\(Int(startedAt.timeIntervalSince1970))"
        let minutes = max(1, seconds / 60)
        let title = "录音 \(titleFormatter.string(from: startedAt)) · \(minutes) 分钟"
        let day = dayFormatter.string(from: startedAt)
        let name = stationName
        let art = cover

        Task { @MainActor in
            RadioDownloadManager.shared.adopt(
                id: id,
                title: title,
                stationName: name,
                date: day,
                cover: art,
                fileURL: url
            )
        }
    }

    // MARK: - 内部

    private func begin() {
        guard !channelId.isEmpty else { return }
        attempt += 1
        if attempt > 3 { return }

        // 先把上一轮的收尾，最多试三次（这条流会偶发 503）
        task?.cancel()
        session?.invalidateAndCancel()
        handle?.closeFile()
        handle = nil

        guard let url = Self.signedURL(channelId: channelId) else { return }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("rec-\(UUID().uuidString).mp3")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        guard let file = try? FileHandle(forWritingTo: tmp) else { return }

        handle = file
        tempURL = tmp
        startedAt = Date()
        seconds = 0

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let newSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = newSession

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let newTask = newSession.dataTask(with: request)
        task = newTask
        isRecording = true
        newTask.resume()

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.isRecording else { return }
            self.seconds = Int(Date().timeIntervalSince(self.startedAt))
        }
    }

    static func signedURL(channelId: String) -> URL? {
        let path = "/live/\(channelId)/64k.mp3"
        let ts = String(Int(Date().timeIntervalSince1970) + 3600, radix: 16)
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        let message = "app_id=web&path=\(encoded)&ts=\(ts)"
        let key = SymmetricKey(data: Data(signKey.utf8))
        let mac = HMAC<Insecure.MD5>.authenticationCode(for: Data(message.utf8), using: key)
        let sign = mac.map { String(format: "%02x", $0) }.joined()
        let text = "https://lhttp-hw.qtfm.cn\(path)?app_id=web&ts=\(ts)&sign=\(sign)"
        return URL(string: text)
    }
}

extension RadioRecorder: URLSessionDataDelegate {

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            completionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in
                self?.retry()
            }
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle else { return }
        try? handle.write(contentsOf: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.stop()
        }
    }

    private func retry() {
        task?.cancel()
        session?.invalidateAndCancel()
        handle?.closeFile()
        handle = nil
        if let url = tempURL { try? FileManager.default.removeItem(at: url) }
        tempURL = nil
        isRecording = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.begin()
        }
    }
}
