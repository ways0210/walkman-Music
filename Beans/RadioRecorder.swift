import Foundation
import Combine
import CryptoKit

/// 直播录音。
///
/// 不碰播放器（播放器吐出来的音频拿不到），而是对着蜻蜓的直连 mp3 流再拉一路，
/// 把收到的字节原样写进文件，所以录下来就是标准 mp3：
/// 本地能直接放，导出去别的播放器也认，还比整档下载小得多。
///
/// 这条流有个脾气：偶发 503。所以先「探通」再计时，
/// 通了才开始录，避免界面上一会儿有一会儿没有地闪。
final class RadioRecorder: NSObject, ObservableObject {
    static let shared = RadioRecorder()

    @Published private(set) var isRecording = false
    @Published private(set) var isPreparing = false
    @Published private(set) var seconds = 0
    @Published private(set) var bytes: Int64 = 0
    @Published private(set) var stationName = ""
    /// 录完的临时文件，交给界面弹分享面板；用完由界面删掉
    @Published var finishedURL: URL?
    /// 给界面弹提示用
    @Published var message: String?

    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var tempURL: URL?
    private var timer: Timer?
    private var preparingTimer: Timer?
    private var channelId = ""
    private var cover = ""
    private var programTitle = ""
    private var startedAt = Date()
    private var attempt = 0

    private static let signKey = "Lwrpu$K5oP"
    private static let maxAttempts = 6

    // MARK: - 对外

    func start(resId: String, name: String, cover: String, programTitle: String = "") {
        guard !isRecording, !isPreparing else { return }
        stationName = name
        self.cover = cover
        self.programTitle = programTitle
        attempt = 0
        isPreparing = true
        message = nil

        Task { [weak self] in
            guard let self else { return }
            let cid = await RadioMetaService.channelId(forResId: resId)
            await MainActor.run {
                guard let cid, !cid.isEmpty else {
                    self.isPreparing = false
                    self.message = resId.hasPrefix("cnr-")
                        ? "央广的台暂时录不了，地方台可以录"
                        : "这个台暂时录不了，换一个试试"
                    return
                }
                self.channelId = cid
                self.connect()
            }
        }
    }

    /// 正在准备时点一下就是取消
    func cancel() {
        guard isPreparing, !isRecording else { return }
        attempt = Self.maxAttempts + 1
        isPreparing = false
        cleanupSession()
        discardTemp()
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        seconds = 0
        timer?.invalidate()
        timer = nil
        cleanupSession()

        guard let url = tempURL else { return }
        tempURL = nil

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int64) ?? 0
        guard size > 2048 else {
            try? FileManager.default.removeItem(at: url)
            message = "没录到声音，再试一次"
            return
        }

        bytes = size
        // 改成「电台-节目-时间.mp3」，分享到「文件」时名字直接能认
        let named = url.deletingLastPathComponent()
            .appendingPathComponent(Self.displayName(station: stationName, program: programTitle))
        var finalURL = url
        if (try? FileManager.default.moveItem(at: url, to: named)) != nil {
            finalURL = named
        }
        // App 不做任何备份，录完就交给分享面板，存不存由用户自己决定
        finishedURL = finalURL
    }

    // MARK: - 连接

    private func connect() {
        guard !channelId.isEmpty else { return }
        attempt += 1
        guard attempt <= Self.maxAttempts else {
            isPreparing = false
            message = "直播信号这会儿不通，待会儿再录"
            cleanupSession()
            discardTemp()
            return
        }

        cleanupSession()
        discardTemp()

        let urls = Self.streamURLs(channelId: channelId)
        guard !urls.isEmpty else {
            isPreparing = false
            message = "取不到录音地址"
            return
        }
        // 每条线路轮流试：免签直连排第一，签名版兜底
        let url = urls[(attempt - 1) % urls.count]

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("rec-\(UUID().uuidString).mp3")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        guard let file = try? FileHandle(forWritingTo: tmp) else {
            isPreparing = false
            message = "写不了临时文件"
            return
        }
        handle = file
        tempURL = tmp

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let newSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = newSession

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=0-", forHTTPHeaderField: "Range")

        let newTask = newSession.dataTask(with: request)
        task = newTask
        isPreparing = true
        newTask.resume()
        armPrepareTimeout()
    }

    /// 连上了但一直没数据（服务端 200 却不出声）也会一直「接通中」，
    /// 这里给 9 秒兜底，到点还没开录就换下一条线路。
    private func armPrepareTimeout() {
        preparingTimer?.invalidate()
        preparingTimer = Timer.scheduledTimer(withTimeInterval: 9, repeats: false) { [weak self] _ in
            guard let self, self.isPreparing, !self.isRecording else { return }
            self.scheduleRetry()
        }
    }

    /// 真正通了，才开始计时
    private func confirmStart() {
        guard !isRecording else { return }
        preparingTimer?.invalidate()
        preparingTimer = nil
        isPreparing = false
        isRecording = true
        startedAt = Date()
        seconds = 0
        bytes = 0

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.isRecording else { return }
            self.seconds = Int(Date().timeIntervalSince(self.startedAt))
            if let path = self.tempURL?.path,
               let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attrs[.size] as? Int64 {
                self.bytes = size
            }
        }
    }

    private func scheduleRetry() {
        cleanupSession()
        discardTemp()
        isRecording = false
        isPreparing = false

        guard attempt < Self.maxAttempts else {
            message = "直播信号这会儿不通，待会儿再录"
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, !self.isRecording else { return }
            self.isPreparing = true
            self.connect()
        }
    }

    private func cleanupSession() {
        preparingTimer?.invalidate()
        preparingTimer = nil
        task?.cancel()
        session?.invalidateAndCancel()
        task = nil
        session = nil
        handle?.closeFile()
        handle = nil
    }

    private func discardTemp() {
        if let url = tempURL {
            try? FileManager.default.removeItem(at: url)
            tempURL = nil
        }
    }

    static func signedURL(channelId: String) -> URL? {
        let path = "/live/\(channelId)/64k.mp3"
        let ts = String(Int(Date().timeIntervalSince1970) + 3600, radix: 16)
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        let msg = "app_id=web&path=\(encoded)&ts=\(ts)"
        let key = SymmetricKey(data: Data(signKey.utf8))
        let mac = HMAC<Insecure.MD5>.authenticationCode(for: Data(msg.utf8), using: key)
        let sign = mac.map { String(format: "%02x", $0) }.joined()
        return URL(string: "https://lhttp-hw.qtfm.cn\(path)?app_id=web&ts=\(ts)&sign=\(sign)")
    }

    /// 直播录音的取流线路。
    /// 2026-12 实测：lhttp.qtfm.cn 的主域名免签名就能直接拉，
    /// 带 hw 的签名域名反而常年 503（上游连接超时），所以它只当兜底。
    static func streamURLs(channelId: String) -> [URL] {
        var list: [URL] = []
        // 配置里的模板优先（可以在 radio-config/sources.json 里远程换掉）
        for template in RadioSources.recordStreamTemplates {
            let filled = template.replacingOccurrences(of: "{channelId}", with: channelId)
            if let url = URL(string: filled), !list.contains(url) {
                list.append(url)
            }
        }
        // 全都拿不到再退回签名版
        if let signed = signedURL(channelId: channelId), !list.contains(signed) {
            list.append(signed)
        }
        return list
    }

    /// 「哈尔滨文艺广播-快乐老家-20261226-1530.mp3」
    static func displayName(station: String, program: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        var parts: [String] = []
        let stationName = station.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stationName.isEmpty { parts.append(stationName) }
        let programName = program.trimmingCharacters(in: .whitespacesAndNewlines)
        if !programName.isEmpty { parts.append(programName) }
        parts.append(formatter.string(from: Date()))
        let raw = parts.joined(separator: "-")
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        return cleaned + ".mp3"
    }
}

extension RadioRecorder: URLSessionDataDelegate {

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, http.statusCode == 200 {
            completionHandler(.allow)
        } else {
            completionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in
                self?.scheduleRetry()
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle else { return }
        try? handle.write(contentsOf: data)
        if !isRecording {
            DispatchQueue.main.async { [weak self] in
                self?.confirmStart()
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.stop()
        }
    }
}
