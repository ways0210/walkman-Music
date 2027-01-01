import Foundation
import Combine
import CryptoKit
import AVFoundation

/// 录音方式，用户在「电台设置」里自己选
enum RadioRecordMode: String, CaseIterable, Identifiable {
    /// 对着电台的流录：音质跟听到的一样，戴耳机也能录
    case direct
    /// 录外放的声音：点了立刻开始，但戴耳机就录不到，音质差一些
    case microphone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .direct: return "直连录音"
        case .microphone: return "麦克风录音"
        }
    }

    var detail: String {
        switch self {
        case .direct:
            return "直接录电台的流，音质跟听到的一样，戴耳机也能录"
        case .microphone:
            return "录外放的声音，点了立刻开始，但戴耳机就录不到，音质差一些"
        }
    }
}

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

    // 直连录音（网络台 / 海外台）：不走蜻蜓，直接对着台自己的流录
    private var directURL: URL?
    private var isHLS = false
    private var hlsPlaylist: URL?
    private var hlsSeen: Set<String> = []
    private var hlsTimer: Timer?
    private var fileExt = "mp3"

    private static let signKey = "Lwrpu$K5oP"
    private static let maxAttempts = 6
    /// 连不上就赶紧换线路，别让用户干等
    private static let connectTimeout: TimeInterval = 4

    // channelId 缓存：同一个台第二次录音就不用再问蜻蜓
    private static var channelCache: [String: String] = [:]
    private static var prefetching: Set<String> = []
    private static let channelCachePrefix = "beans.radio.cid."

    // 麦克风录音
    private var micRecorder: AVAudioRecorder?
    private static let modeKey = "beans.radio.recordMode"

    /// 用户选的录音方式，默认直连
    static var recordMode: RadioRecordMode {
        get {
            RadioRecordMode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .direct
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }

    // MARK: - 对外

    func start(
        resId: String,
        name: String,
        cover: String,
        programTitle: String = "",
        directURL: String? = nil
    ) {
        guard !isRecording, !isPreparing else { return }
        stationName = name
        self.cover = cover
        self.programTitle = programTitle
        attempt = 0
        isPreparing = true
        message = nil
        fileExt = "mp3"
        isHLS = false
        hlsSeen = []
        hlsPlaylist = nil

        // 用户选了「麦克风录音」就录外放，不去拉流
        if Self.recordMode == .microphone {
            startMicrophone()
            return
        }

        // 网络台 / 海外台：流地址就在手边，直接对着它录，不用问蜻蜓
        if let directURL, !directURL.isEmpty, let url = URL(string: directURL) {
            self.directURL = url
            startDirect(url)
            return
        }
        self.directURL = nil

        Task { [weak self] in
            guard let self else { return }
            // 缓存命中就省掉这次网络往返
            if let hit = Self.cachedChannelId(for: resId) {
                await MainActor.run {
                    self.channelId = hit
                    self.connect()
                }
                return
            }
            let cid = await RadioMetaService.channelId(forResId: resId)
            await MainActor.run {
                guard let cid, !cid.isEmpty else {
                    self.isPreparing = false
                    self.message = resId.hasPrefix("cnr-")
                        ? "央广的台暂时录不了，地方台可以录"
                        : "这个台暂时录不了，换一个试试"
                    return
                }
                Self.rememberChannelId(cid, for: resId)
                self.channelId = cid
                self.connect()
            }
        }
    }

    /// 播放起来之后在后台悄悄把通道号查好，用户点录音时就不用等了。
    /// 只查当前这一个台，不会批量去查。
    static func prefetchChannelId(resId: String) {
        guard !resId.isEmpty, !resId.hasPrefix("cnr-") else { return }
        guard cachedChannelId(for: resId) == nil else { return }
        guard !prefetching.contains(resId) else { return }
        prefetching.insert(resId)
        Task {
            let cid = await RadioMetaService.channelId(forResId: resId)
            await MainActor.run {
                prefetching.remove(resId)
                if let cid, !cid.isEmpty { rememberChannelId(cid, for: resId) }
            }
        }
    }

    static func cachedChannelId(for resId: String) -> String? {
        if let hit = channelCache[resId], !hit.isEmpty { return hit }
        if let saved = UserDefaults.standard.string(forKey: channelCachePrefix + resId),
           !saved.isEmpty {
            channelCache[resId] = saved
            return saved
        }
        return nil
    }

    static func rememberChannelId(_ cid: String, for resId: String) {
        guard !cid.isEmpty else { return }
        channelCache[resId] = cid
        UserDefaults.standard.set(cid, forKey: channelCachePrefix + resId)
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
        if micRecorder != nil { stopMicrophone() }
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
            .appendingPathComponent(
                Self.displayName(station: stationName, program: programTitle, ext: fileExt)
            )
        var finalURL = url
        if (try? FileManager.default.moveItem(at: url, to: named)) != nil {
            finalURL = named
        }
        // App 不做任何备份，录完就交给分享面板，存不存由用户自己决定
        finishedURL = finalURL
    }

    // MARK: - 麦克风录音（录外放的声音）

    /// 用户选了麦克风方式：不拉流，直接开麦克风把外放的声音收进来。
    /// 好处是任何台都能录、点了立刻开始；代价是戴耳机就录不到、音质打折。
    private func startMicrophone() {
        let proceed: (Bool) -> Void = { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.isPreparing = false
                    self.message = "没有麦克风权限。到 设置 → 随身听 里把「麦克风」打开再试"
                    return
                }
                self.beginMicRecording()
            }
        }
        AVAudioApplication.requestRecordPermission(completionHandler: proceed)
    }

    private func beginMicRecording() {
        // 权限弹窗期间用户点了取消，就不要再开录
        guard isPreparing, !isRecording else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker, .allowBluetoothA2DP]
            )
            try session.setActive(true)
        } catch {
            isPreparing = false
            message = "麦克风这会儿用不了，换个方式试试"
            return
        }

        fileExt = "m4a"
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("rec-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        guard let rec = try? AVAudioRecorder(url: tmp, settings: settings), rec.record() else {
            isPreparing = false
            message = "麦克风这会儿用不了，换个方式试试"
            return
        }
        micRecorder = rec
        tempURL = tmp
        confirmStart()
    }

    private func stopMicrophone() {
        micRecorder?.stop()
        micRecorder = nil
        // 录完把音频会话还原，不然之后的播放声音会一直偏小
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    // MARK: - 直连录音（网络台 / 海外台）

    /// 网络台自己有流地址，直接对着它录：
    /// - 直连 mp3 / aac 流：收到字节原样写文件
    /// - HLS（m3u8）：按切片顺序下载，追加进同一个文件
    private func startDirect(_ url: URL) {
        isPreparing = true

        if url.path.lowercased().contains(".m3u8") {
            beginHLS(url)
            return
        }

        guard makeTempFile() != nil else {
            isPreparing = false
            message = "写不了临时文件"
            return
        }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let newSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = newSession

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let newTask = newSession.dataTask(with: request)
        task = newTask
        newTask.resume()
        armPrepareTimeout()
    }

    /// HLS 直播：轮询 m3u8，按顺序把新切片追加进同一个文件。
    /// 河南网络台那类是 mp3 切片，拼起来就是一段连续 mp3。
    private func beginHLS(_ playlist: URL) {
        isHLS = true
        fileExt = "mp3"
        hlsPlaylist = playlist
        hlsSeen = []

        guard makeTempFile() != nil else {
            isPreparing = false
            message = "写不了临时文件"
            return
        }

        pollHLS()
        hlsTimer?.invalidate()
        hlsTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            self?.pollHLS()
        }
        armPrepareTimeout(seconds: 8)
    }

    private func makeTempFile() -> URL? {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("rec-\(UUID().uuidString).mp3")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        guard let file = try? FileHandle(forWritingTo: tmp) else { return nil }
        handle = file
        tempURL = tmp
        return tmp
    }

    private func pollHLS() {
        guard let playlistURL = hlsPlaylist else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let text = await Self.fetchText(playlistURL) else { return }

            let lines = text
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            // 主 playlist 指向子 playlist，跟一层就够了
            if let idx = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }),
               idx + 1 < lines.count,
               let child = URL(string: lines[idx + 1], relativeTo: playlistURL)?.absoluteURL {
                await MainActor.run { self.hlsPlaylist = child }
                self.pollHLS()
                return
            }

            let segments = lines.filter { !$0.hasPrefix("#") }
            guard !segments.isEmpty else { return }

            // 开录那一刻只补最近的两个，不把缓存里攒的老切片全下下来
            let fresh = segments.filter { !self.hlsSeen.contains($0) }
            let pick = fresh.count > 2 ? Array(fresh.suffix(2)) : fresh
            for name in pick {
                self.hlsSeen.insert(name)
                await self.appendSegment(name, base: playlistURL)
            }
        }
    }

    private func appendSegment(_ name: String, base: URL) async {
        guard let url = URL(string: name, relativeTo: base)?.absoluteURL else { return }
        let ext = url.pathExtension.lowercased()
        // ts 切片拼出来不是标准音频文件，跳过
        if ext == "ts" { return }
        if ext == "aac" || ext == "m4a" { fileExt = "aac" }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              !data.isEmpty
        else { return }

        await MainActor.run {
            guard let handle = self.handle else { return }
            try? handle.write(contentsOf: data)
            if !self.isRecording { self.confirmStart() }
        }
    }

    static func fetchText(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return String(data: data, encoding: .utf8)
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
    private func armPrepareTimeout(seconds: TimeInterval? = nil) {
        let timeout = seconds ?? RadioRecorder.connectTimeout
        preparingTimer?.invalidate()
        preparingTimer = Timer.scheduledTimer(
            withTimeInterval: timeout,
            repeats: false
        ) { [weak self] _ in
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

        // 直连的台只有一条路，连不上就直说，不去走蜻蜓那套重试
        if let direct = directURL {
            attempt += 1
            guard attempt < Self.maxAttempts else {
                message = "这个台这会儿连不上，待会儿再试"
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, !self.isRecording else { return }
                self.isPreparing = true
                self.startDirect(direct)
            }
            return
        }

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
        hlsTimer?.invalidate()
        hlsTimer = nil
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
    static func displayName(station: String, program: String, ext: String = "mp3") -> String {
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
        return cleaned + "." + ext
    }
}

extension RadioRecorder: URLSessionDataDelegate {

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            completionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in
                self?.scheduleRetry()
            }
            return
        }

        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()

        // 直连时对方万一吐的是 m3u8，就改走切片录制
        if directURL != nil, type.contains("mpegurl") {
            completionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.task = nil
                self.session?.invalidateAndCancel()
                self.session = nil
                if let url = http.url { self.beginHLS(url) }
            }
            return
        }

        // 裸 AAC 流要存成 .aac，不然播放器不认
        if type.contains("aac") { fileExt = "aac" }
        completionHandler(.allow)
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
