import Foundation
import Combine

// MARK: - 下载音质

/// 下载复用第三方音源音质枚举，但与播放音质使用不同的 UserDefaults key。
typealias DownloadQuality = ThirdPartyAudioQuality

extension ThirdPartyAudioQuality {
    static var low: Self { .kb128 }
    static var high: Self { .kb320 }
    static var lossless: Self { .flac }

    var label: String { displayName }

    /// 网易云 player/url 的 level 参数。
    var neteaseLevel: String {
        switch self {
        case .kb128: return "standard"
        case .kb320: return "exhigh"
        case .flac: return "lossless"
        case .flac24bit, .hires, .atmos, .atmosPlus, .master: return "hires"
        }
    }

    /// QQ vkey 的 br 参数。高于 FLAC 的档位使用无损请求，第三方接口仍会
    /// 收到原始质量名称并负责按能力降级。
    var qqBR: String {
        switch self {
        case .kb128: return "M500"
        case .kb320: return "M800"
        case .flac, .flac24bit, .hires, .atmos, .atmosPlus, .master: return "F000"
        }
    }

    /// 酷狗官方接口所能理解的质量档位。
    var beansQuality: BeansAudioQuality {
        switch self {
        case .kb128: return .standard
        case .kb320: return .exhigh
        case .flac: return .lossless
        case .flac24bit, .hires, .atmos, .atmosPlus, .master: return .hires
        }
    }

    var defaultFileExtension: String {
        switch self {
        case .kb128, .kb320: return "mp3"
        case .flac, .flac24bit, .hires, .atmos, .atmosPlus, .master: return "flac"
        }
    }
}

/// 下载结果（downgraded 表示目标音质不可用，已自动降级）
/// 下载文件名里歌名与歌手的先后顺序。
enum DownloadNameOrder: String, CaseIterable, Identifiable {
    case songFirst
    case artistFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .songFirst: return "歌名 - 歌手"
        case .artistFirst: return "歌手 - 歌名"
        }
    }

    static let storageKey = "beans.downloadNameOrder"

    static var current: DownloadNameOrder {
        DownloadNameOrder(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .songFirst
    }

    func fileName(name: String, artists: String) -> String {
        // 任一字段为空时不留悬空的分隔符，避免出现「- 歌名」或「歌名 - 」这种文件名
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtists = artists.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String
        if cleanName.isEmpty && cleanArtists.isEmpty {
            base = "未命名"
        } else if cleanName.isEmpty {
            base = cleanArtists
        } else if cleanArtists.isEmpty {
            base = cleanName
        } else {
            switch self {
            case .songFirst: base = "\(cleanName) - \(cleanArtists)"
            case .artistFirst: base = "\(cleanArtists) - \(cleanName)"
            }
        }
        let cleaned = base
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "未命名" : cleaned
    }

    /// 下载文件统一落盘目录（音乐的下载管理页读的就是这里）
    static var downloadDirectory: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

struct DownloadResult {
    let url: URL
    let requestedQuality: DownloadQuality
    let actualQuality: DownloadQuality
    let downgraded: Bool
    let sourceName: String?
}

struct ResolvedDownloadURL {
    let url: URL
    let actualQuality: DownloadQuality
    let sourceName: String?
}

struct SongDownloadProgress: Equatable {
    let title: String
    let fractionCompleted: Double?
}

// MARK: - 歌曲下载

/// 下载歌曲到临时目录（不自动保存到本地）：下载完成后交给播放页弹原生分享，由用户自行选择保存或转发
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var songProgress: [String: SongDownloadProgress] = [:] {
        didSet {
            // 列表每一行都要知道「自己是不是正在下载」。
            // 如果每行都去订阅上面那个每 0.1 秒就变一次的大字典，长列表会被拖垮；
            // 这里单独维护一个只在「下载集合」变化时才发的轻量集合。
            let keys = Set(songProgress.keys)
            if keys != activeKeys { activeKeys = keys }
        }
    }
    /// 正在下载的歌曲 key 集合：低频发布，列表行订阅这个就够了
    @Published private(set) var activeKeys: Set<String> = []
    private var progressOrder: [String] = []
    private var transferTokens: [String: UUID] = [:]

    var visibleProgress: SongDownloadProgress? {
        progressOrder.lazy.compactMap { self.songProgress[$0] }.first
    }

    private init() {}

    @discardableResult
    func download(
        song: Song,
        quality: DownloadQuality,
        destinationDirectory: URL? = nil
    ) async -> Result<DownloadResult, Error> {
        guard LicenseGate.downloadGateOpen else {
            return .failure(DownloadLock.Locked())
        }
        guard song.source != .webdav else {
            return .failure(WebDAVDownloadUnsupported())
        }
        let progressKey = song.identityKey
        guard songProgress[progressKey] == nil else {
            return .failure(NetEaseError.unknown("这首歌正在下载"))
        }
        progressOrder.append(progressKey)
        songProgress[progressKey] = SongDownloadProgress(title: song.name, fractionCompleted: nil)
        defer {
            transferTokens.removeValue(forKey: progressKey)
            progressOrder.removeAll { $0 == progressKey }
            songProgress.removeValue(forKey: progressKey)
        }
        let policySteps = DownloadPolicyStore.shared.activeSteps
        let songKey = UnblockService.songKey(
            name: song.name,
            artists: song.artists,
            neteaseID: song.source == .netease ? song.id : 0,
            songSource: song.source,
            qqMid: song.qqMid,
            kugouID: song.kugouHash ?? song.kugouAlbumAudioId
        )
        let currentSourceID = UnblockService.forcedSourceID
            ?? UnblockService.recentResolution(forSongKey: songKey)?.sourceID
        let attempts = DownloadPolicyPlanner.attempts(requested: quality, steps: policySteps)
        var lastError: Error = NetEaseError.unknown("下载失败")
        BeansLogger.shared.log(
            "下载开始：\(song.name) 平台=\(song.source.rawValue) 请求音质=\(quality.rawValue) 策略=\(policySteps.map(\.rawValue).joined(separator: ">"))",
            level: .info
        )

        for (index, attempt) in attempts.enumerated() {
            guard !Task.isCancelled else { return .failure(CancellationError()) }
            transferTokens.removeValue(forKey: progressKey)
            songProgress[progressKey] = SongDownloadProgress(title: song.name, fractionCompleted: nil)
            // 1) 解析播放地址：先同源同平台原音质，再按设置里的顺序放宽平台/音源/音质
            var resolved: ResolvedDownloadURL?
            if attempt.usesPlayingFallback {
                if let recent = UnblockService.recentResolution(forSongKey: songKey) {
                    BeansLogger.shared.log(
                        "下载保底：直接使用当前播放地址 \(recent.source) 音质=\(recent.quality.rawValue)",
                        level: .info
                    )
                    resolved = ResolvedDownloadURL(
                        url: recent.url,
                        actualQuality: recent.quality,
                        sourceName: recent.source
                    )
                }
            } else {
                resolved = await resolveURL(
                    song: song,
                    quality: attempt.quality,
                    scope: attempt,
                    currentSourceID: currentSourceID
                )
            }
            guard let resolved else {
                lastError = NetEaseError.unknown("无法解析播放地址（可能为 VIP 歌曲或音源不可用）")
                BeansLogger.shared.log(
                    "下载尝试失败：\(song.name) 音质=\(attempt.quality.rawValue) 平台=\(attempt.platform == .all ? "全部" : "当前") 音源=\(attempt.source == .allSources ? "全部" : "当前")",
                    level: .debug
                )
                continue
            }
            guard !Task.isCancelled else { return .failure(CancellationError()) }

            // 2) 下载到临时文件
            let tempURL: URL
            let response: URLResponse
            do {
                let request = downloadRequest(for: resolved.url, song: song)
                let token = UUID()
                transferTokens[progressKey] = token
                let transfer = SongFileDownloadTransfer { [weak self] progress in
                    guard let self, self.transferTokens[progressKey] == token else { return }
                    let next = SongDownloadProgress(
                        title: song.name,
                        fractionCompleted: progress
                    )
                    if self.songProgress[progressKey] != next {
                        self.songProgress[progressKey] = next
                    }
                }
                let (downloaded, downloadResponse) = try await transfer.download(for: request)
                transferTokens.removeValue(forKey: progressKey)
                response = downloadResponse
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: downloaded)
                    return .failure(CancellationError())
                }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    lastError = NetEaseError.unknown("下载失败（HTTP \(http.statusCode)）")
                    try? FileManager.default.removeItem(at: downloaded)
                    continue
                }
                guard isUsableAudioFile(at: downloaded, response: response) else {
                    lastError = NetEaseError.unknown("返回内容不是有效音频")
                    BeansLogger.shared.log(
                        "下载音频校验失败，继续尝试降级：\(song.name) 平台=\(song.source.rawValue) 音质=\(attempt.quality.rawValue) MIME=\(response.mimeType ?? "未知")",
                        level: .debug
                    )
                    try? FileManager.default.removeItem(at: downloaded)
                    continue
                }
                tempURL = downloaded
            } catch {
                if Task.isCancelled { return .failure(error) }
                lastError = NetEaseError.unknown("下载失败：\(error.localizedDescription)")
                continue
            }

            // 3) 保存到临时目录（不占用户存储；分享面板自带「存储到文件 / 转发」选项）
            let dir = destinationDirectory ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("BeansShare", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safeName = DownloadNameOrder.current.fileName(name: song.name, artists: song.artists)
            let actualQuality = resolved.actualQuality
            let ext = fileExtension(for: resolved.url, response: response, quality: actualQuality, fileURL: tempURL)
            let dest = availableDestination(
                named: safeName,
                fileExtension: ext,
                in: dir
            )
            do {
                try FileManager.default.moveItem(at: tempURL, to: dest)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                lastError = NetEaseError.unknown("保存失败：\(error.localizedDescription)")
                continue
            }
            let downgraded = index > 0 || attempt.quality != quality || actualQuality != quality
            DownloadedLibraryIndex.shared.record(song: song, quality: actualQuality, fileURL: dest)
            // 顺手给播放缓存留一份：能下载说明地址是好的，
            // 这样这首歌再也不用等找源，也不会出现"下载成功但播放还在转圈"。
            let playbackKey = AudioPlaybackCache.key(song: song, variant: AudioPlaybackCache.variantTag())
            let importedOrigin: AudioPlaybackCache.Origin = resolved.sourceName.map { .thirdParty($0) }
                ?? (song.source == .netease ? .official : .unknown)
            let importedSong = song
            Task.detached(priority: .utility) {
                AudioPlaybackCache.importFile(dest, key: playbackKey, origin: importedOrigin)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: .beansPlaybackCacheImported,
                        object: importedSong.identityKey
                    )
                }
            }
            BeansLogger.shared.log(
                "下载成功：\(song.name) 平台=\(song.source.rawValue) 请求音质=\(quality.rawValue) 实际音质=\(actualQuality.rawValue) 降级=\(downgraded ? "是" : "否") 地址=\(safeURLSummary(resolved.url))",
                level: .info
            )
            return .success(
                DownloadResult(
                    url: dest,
                    requestedQuality: quality,
                    actualQuality: actualQuality,
                    downgraded: downgraded,
                    sourceName: resolved.sourceName
                )
            )
        }
        BeansLogger.shared.log(
            "下载失败：\(song.name) 平台=\(song.source.rawValue) 请求音质=\(quality.rawValue) 所有策略均失败",
            level: .error
        )
        return .failure(lastError)
    }

    /// 音源检测专用：只解析地址并探一下文件大小，不整首下载
    func probe(
        song: Song,
        quality: ThirdPartyAudioQuality,
        allowedSourceIDs: Set<String>? = nil
    ) async -> (bytes: Int64?, reason: String?) {
        guard let resolved = await resolveURL(song: song, quality: quality, allowedSourceIDs: allowedSourceIDs) else {
            return (nil, "当前音源解析不出地址")
        }
        var request = downloadRequest(for: resolved.url, song: song)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return (nil, "没有拿到响应")
            }
            guard (200...299).contains(http.statusCode) else {
                return (nil, "HTTP \(http.statusCode)")
            }
            if let range = http.value(forHTTPHeaderField: "Content-Range"),
               let totalPart = range.split(separator: "/").last,
               let total = Int64(totalPart) {
                return (total, nil)
            }
            if let length = http.value(forHTTPHeaderField: "Content-Length"), let value = Int64(length) {
                return (value, nil)
            }
            return data.isEmpty ? (nil, "没有内容") : (Int64(data.count), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private func resolveURL(
        song: Song,
        quality: DownloadQuality,
        allowedSourceIDs: Set<String>? = nil,
        scope: DownloadAttempt? = nil,
        currentSourceID: String? = nil
    ) async -> ResolvedDownloadURL? {
        if song.source == .bilibili || song.source == .qishui {
            return nil
        }

        // 下载优先复用已配置的第三方音源，避免播放能用第三方而下载仍走官方地址。
        let thirdPartyID = song.source == .netease ? song.id : 0
        let thirdPartyKugouID = song.kugouHash ?? song.kugouAlbumAudioId
        // 下载严格按策略顺序走：这一步只试指定的平台/音源范围，不放宽。
        let platformLimit: [SongSource]? = (scope?.platform == .current) ? [song.source] : nil
        let sourceLimit: Set<String>? = {
            guard let scope else { return allowedSourceIDs }
            guard scope.source == .currentSource, let currentSourceID, !currentSourceID.isEmpty else {
                return nil
            }
            return [currentSourceID]
        }()
        // 酷我：官方那条接口现在能稳定给整首（带 user 参数），下载先走它，
        // 拿不到再交给第三方，跟播放保持一致。
        if song.source == .kuwo,
           let urlString = await KuwoMusicAPI.shared.songURL(
               rid: song.id,
               quality: quality.beansQuality,
               expectedDuration: song.duration
           ),
           let url = URL(string: urlString) {
            BeansLogger.shared.log(
                "下载使用酷我官方：\(song.name) 请求音质=\(quality.rawValue)",
                level: .info
            )
            return ResolvedDownloadURL(url: url, actualQuality: quality, sourceName: nil)
        }

        if let resolved = await UnblockService.resolve(
            name: song.name,
            artists: song.artists,
            neteaseID: thirdPartyID,
            songSource: song.source,
            qqMid: song.qqMid,
            qqMediaMid: song.qqMediaMid,
            kugouID: thirdPartyKugouID,
            quality: quality,
            allowedSourceIDs: sourceLimit,
            platforms: platformLimit,
            strictSourceScope: scope != nil
        ) {
            BeansLogger.shared.log(
                "下载使用第三方音源：\(song.name) 来源=\(resolved.source) 请求音质=\(quality.rawValue) 实际音质=\(resolved.quality.rawValue)",
                level: .info
            )
            return ResolvedDownloadURL(
                url: resolved.url,
                actualQuality: resolved.quality,
                sourceName: resolved.source
            )
        }

        if song.source == .qq, let mid = song.qqMid {
            guard let result = try? await QQMusicAPI.shared.songURLResult(
                songmid: mid,
                mediaMid: song.qqMediaMid,
                quality: quality.beansQuality
            ),
            let url = URL(string: result.url) else { return nil }
            return ResolvedDownloadURL(
                url: url,
                actualQuality: Self.downloadQuality(forQQBR: result.br),
                sourceName: nil
            )
        } else if song.source == .kugou {
            guard let urlString = try? await KugouMusicAPI.shared.songURL(song: song, quality: quality.beansQuality),
                  let url = URL(string: urlString) else { return nil }
            return ResolvedDownloadURL(url: url, actualQuality: quality, sourceName: nil)
        } else {
            let urls = try? await NetEaseAPI.shared.songURLs(ids: [song.id], level: quality.neteaseLevel)
            guard let urlString = urls?[song.id], let url = URL(string: urlString) else { return nil }
            return ResolvedDownloadURL(url: url, actualQuality: quality, sourceName: nil)
        }
    }

    private func downloadRequest(for url: URL, song: Song) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0", forHTTPHeaderField: "User-Agent")

        if url.host?.lowercased().contains("kuwo") == true {
            request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
        } else if isQQHost(url.host) {
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            let cookie = QQMusicAuth.shared.cookieHeader
            if !cookie.isEmpty {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
        } else if url.host?.lowercased().contains("kugou") == true
                    || url.host?.lowercased().contains("kgimg.com") == true {
            request.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
            let cookie = KugouMusicAuth.shared.cookieHeader
            if !cookie.isEmpty {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
        }
        return request
    }

    private func isQQHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host.contains("qq.com")
            || host.contains("qqmusic")
            || host.contains("ptqqmusic")
            || host.contains("gitv.tv")
    }

    private static func downloadQuality(forQQBR br: String) -> DownloadQuality {
        switch br.uppercased() {
        case "M500": return .kb128
        case "M800": return .kb320
        case "C400": return .kb320
        case "F000": return .flac
        default: return .kb128
        }
    }

    private func fileExtension(for url: URL, response: URLResponse, quality: DownloadQuality, fileURL: URL) -> String {
        if let detected = detectedAudioExtension(at: fileURL) {
            return detected
        }
        if let mimeType = response.mimeType?.lowercased() {
            if mimeType.contains("flac") { return "flac" }
            if mimeType.contains("mpeg") || mimeType.contains("mp3") { return "mp3" }
            if mimeType.contains("mp4") || mimeType.contains("m4a") { return "m4a" }
            if mimeType.contains("aac") { return "aac" }
            if mimeType.contains("ogg") { return "ogg" }
            if mimeType.contains("wav") { return "wav" }
        }

        let knownExtensions = Set(["mp3", "m4a", "flac", "aac", "ogg", "wav"])
        let urlExtension = url.pathExtension.lowercased()
        if knownExtensions.contains(urlExtension) {
            return urlExtension
        }
        if let suggestedFilename = response.suggestedFilename,
           let responseExtension = suggestedFilename.split(separator: ".").last.map({ String($0).lowercased() }),
           knownExtensions.contains(responseExtension) {
            return responseExtension
        }
        return quality.defaultFileExtension
    }

    private func detectedAudioExtension(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        guard header.count >= 4 else { return nil }
        if header.starts(with: Data("fLaC".utf8)) { return "flac" }
        if header.starts(with: Data("ID3".utf8)) { return "mp3" }
        if header.starts(with: Data("OggS".utf8)) { return "ogg" }
        if header.count >= 12,
           header[0] == 0x52, header[1] == 0x49, header[2] == 0x46, header[3] == 0x46,
           header[8] == 0x57, header[9] == 0x41, header[10] == 0x56, header[11] == 0x45 {
            return "wav"
        }
        if header.count >= 8,
           header[4] == 0x66, header[5] == 0x74, header[6] == 0x79, header[7] == 0x70 {
            return "m4a"
        }
        if header[0] == 0xFF, (header[1] & 0xF6) == 0xF0 { return "aac" }
        return nil
    }

    /// 防止接口返回 HTTP 200 的 JSON/HTML 错误页被保存为歌曲，并阻断音质降级。
    private func isUsableAudioFile(at url: URL, response: URLResponse) -> Bool {
        if let mimeType = response.mimeType?.lowercased(),
           mimeType.contains("text/") || mimeType.contains("json") || mimeType.contains("html") {
            return false
        }

        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.int64Value > 1024 else {
            return false
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 64)) ?? Data()
        guard !prefix.isEmpty else { return false }
        let text = String(data: prefix, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return !text.hasPrefix("{")
            && !text.hasPrefix("[")
            && !text.hasPrefix("<html")
            && !text.hasPrefix("<!doctype")
    }

    private func safeURLSummary(_ url: URL) -> String {
        let host = url.host ?? "?"
        let path = url.path.isEmpty ? "/" : url.path
        let shortPath = path.count > 64 ? String(path.prefix(64)) + "..." : path
        return "\(host)\(shortPath)"
    }

    private func availableDestination(named name: String, fileExtension: String, in directory: URL) -> URL {
        let fileManager = FileManager.default
        var candidate = directory.appendingPathComponent("\(name).\(fileExtension)")
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(name) (\(suffix)).\(fileExtension)")
            suffix += 1
        }
        return candidate
    }
}

private final class SongFileDownloadTransfer: NSObject, URLSessionDownloadDelegate {
    private let onProgress: @MainActor (Double?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var cancellationRequested = false
    private var lastProgressUpdate = Date.distantPast

    init(onProgress: @escaping @MainActor (Double?) -> Void) {
        self.onProgress = onProgress
    }

    func download(for request: URLRequest) async throws -> (URL, URLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(URL, URLResponse), Error>) in
                lock.lock()
                self.continuation = continuation
                let delegateQueue = OperationQueue()
                delegateQueue.name = "com.beans.music.song-download"
                delegateQueue.qualityOfService = .utility
                delegateQueue.maxConcurrentOperationCount = 1
                let session = URLSession(configuration: .default, delegate: self, delegateQueue: delegateQueue)
                let task = session.downloadTask(with: request)
                self.session = session
                self.downloadTask = task
                let cancelImmediately = cancellationRequested
                lock.unlock()

                task.resume()
                if cancelImmediately { task.cancel() }
            }
        } onCancel: {
            cancel()
        }
    }

    private func cancel() {
        lock.lock()
        cancellationRequested = true
        let task = downloadTask
        lock.unlock()
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        guard now.timeIntervalSince(lastProgressUpdate) >= 0.1
                || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite) else { return }
        lastProgressUpdate = now
        let progress: Double? = totalBytesExpectedToWrite > 0
            ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            : nil
        publishProgress(progress)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let response = downloadTask.response else {
            finish(.failure(NetEaseError.unknown("下载服务器没有返回响应")))
            return
        }
        let stagedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeansSongDownload-\(UUID().uuidString).tmp")
        do {
            try FileManager.default.moveItem(at: location, to: stagedURL)
            publishProgress(1)
            finish(.success((stagedURL, response)))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }

    private func publishProgress(_ progress: Double?) {
        let handler = onProgress
        Task { @MainActor in handler(progress) }
    }

    private func finish(_ result: Result<(URL, URLResponse), Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.downloadTask = nil
        lock.unlock()

        guard let continuation else { return }
        session?.finishTasksAndInvalidate()
        continuation.resume(with: result)
    }
}

// MARK: - 批量下载

/// 批量下载顺序保存到应用 Documents 中，避免多个音源请求同时抢占网络和内存。
@MainActor
final class BatchDownloadManager: ObservableObject {
    static let shared = BatchDownloadManager()

    @Published private(set) var totalCount = 0
    @Published private(set) var completedCount = 0
    @Published private(set) var succeededCount = 0
    @Published private(set) var failedSongs: [String] = []
    @Published private(set) var currentSongName = ""
    @Published private(set) var currentSongKey = ""
    @Published private(set) var downloadedFiles: [URL] = []
    @Published private(set) var isDownloading = false
    @Published private(set) var wasCancelled = false

    private var downloadTask: Task<Void, Never>?

    private init() {}

    var progress: Double {
        guard totalCount > 0 else { return 0 }
        return Double(completedCount) / Double(totalCount)
    }

    var statusText: String {
        if isDownloading {
            return "正在下载 \(completedCount + 1)/\(totalCount)"
        }
        if wasCancelled {
            return "已取消：成功 \(succeededCount) 首，失败 \(failedSongs.count) 首"
        }
        guard totalCount > 0 else { return "尚未开始" }
        return "已完成：成功 \(succeededCount) 首，失败 \(failedSongs.count) 首"
    }

    func start(songs: [Song], quality: DownloadQuality) {
        guard LicenseGate.allowDownload() else { return }
        guard !isDownloading else { return }
        let uniqueSongs = unique(songs)
        guard !uniqueSongs.isEmpty else { return }

        totalCount = uniqueSongs.count
        completedCount = 0
        succeededCount = 0
        failedSongs = []
        currentSongName = ""
        currentSongKey = ""
        downloadedFiles = []
        wasCancelled = false
        isDownloading = true

        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansDownloads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            isDownloading = false
            failedSongs = uniqueSongs.map(\.name)
            ToastCenter.shared.show("无法创建批量下载目录", duration: 3)
            return
        }

        downloadTask = Task { [weak self] in
            guard let self else { return }
            for song in uniqueSongs {
                guard !Task.isCancelled else { break }
                self.currentSongName = song.name
                self.currentSongKey = song.identityKey

                let result = await DownloadManager.shared.download(
                    song: song,
                    quality: quality,
                    destinationDirectory: directory
                )

                guard !Task.isCancelled else { break }
                switch result {
                case .success(let downloaded):
                    self.succeededCount += 1
                    let takenOverByLocal = await LocalSongDownloadBridge.handleDownloadFinished(
                        song: song,
                        quality: downloaded.actualQuality,
                        fileURL: downloaded.url
                    )
                    if takenOverByLocal {
                        try? FileManager.default.removeItem(at: downloaded.url)
                        DownloadedLibraryIndex.shared.reload()
                    } else {
                        self.downloadedFiles.append(downloaded.url)
                    }
                case .failure:
                    self.failedSongs.append(song.name)
                }
                self.completedCount += 1
            }

            self.wasCancelled = Task.isCancelled
            self.currentSongName = ""
            self.currentSongKey = ""
            self.isDownloading = false
            self.downloadTask = nil
            if self.wasCancelled {
                ToastCenter.shared.show("批量下载已取消", duration: 2)
            } else {
                ToastCenter.shared.show("批量下载完成：成功 \(self.succeededCount) 首", duration: 3)
            }
        }
    }

    func cancel() {
        guard isDownloading else { return }
        downloadTask?.cancel()
    }

    private func unique(_ songs: [Song]) -> [Song] {
        var identities = Set<String>()
        return songs.filter { identities.insert($0.identityKey).inserted }
    }
}


extension Notification.Name {
    /// 下载完成后播放缓存刚补好（object 是歌曲 identityKey）
    static let beansPlaybackCacheImported = Notification.Name("beans.playbackCacheImported")
}
