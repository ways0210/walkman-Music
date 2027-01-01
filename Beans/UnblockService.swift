import Foundation

enum UnblockService {
    struct Resolved: Sendable {
        let url: URL
        let source: String
        let quality: ThirdPartyAudioQuality
        /// 提供该地址的音源 id（官方直连时为空）。
        let sourceID: String

        var sourceTitle: String { source }

        init(
            url: URL,
            source: String,
            quality: ThirdPartyAudioQuality = .kb320,
            sourceID: String = ""
        ) {
            self.url = url
            self.source = source
            self.quality = quality
            self.sourceID = sourceID
        }
    }

    private struct ResolutionCacheEntry {
        let resolved: Resolved
        let expiresAt: Date
    }

    private struct PersistentResolutionCacheEntry: Codable {
        let url: String
        let source: String
        let quality: String
        let expiresAt: Date
    }

    /// 用户在播放页手动锁定的音源 id；nil 表示自动挑选。
    static var forcedSourceID: String?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        // 音源解析是切歌关键路径，缩短单个失效源的阻塞时间，让其它源更快接管。
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
    private static let resolutionCacheLock = NSLock()
    private static var resolutionCache: [String: ResolutionCacheEntry] = [:]
    // 播过一次的歌，十分钟内直接复用地址，避免每次都重新跑脚本（这是"卡一会"的主因）。
    /// 解析结果的缓存时长：以前只有 10 分钟（内存）/ 30 分钟（落盘），
    /// 同一首歌上午听过、下午再点还得把整条解析链重走一遍。
    /// 现在默认 2 小时 / 6 小时，都能用远程配置改（beans.resolve.*CacheMinutes），
    /// 地址真过期了有「播放失败自动换源」兜底，不会卡住。
    private static var resolutionCacheTTL: TimeInterval {
        let minutes = UserDefaults.standard.object(forKey: "beans.resolve.memoryCacheMinutes") as? Int ?? 120
        return TimeInterval(min(max(minutes, 1), 24 * 60)) * 60
    }
    private static let persistentResolutionCacheKey = "beans.thirdPartyPlaybackURLCache.v1"
    private static var persistentResolutionCacheTTL: TimeInterval {
        let minutes = UserDefaults.standard.object(forKey: "beans.resolve.persistCacheMinutes") as? Int ?? 360
        return TimeInterval(min(max(minutes, 5), 7 * 24 * 60)) * 60
    }
    private static let persistentResolutionCacheLimit = 200
    private static var persistentResolutionCache: [String: PersistentResolutionCacheEntry] = [:]
    private static var persistentCacheLoaded = false

    /// 入口：并发尝试用户导入且可用于当前平台的音源，返回第一个可用地址。
    /// 用户导入的脚本音源在当前平台没有可用地址时，可继续尝试其它已声明的平台。
    static func resolve(
        name: String,
        artists: String,
        neteaseID: Int,
        songSource: SongSource = .netease,
        qqMid: String? = nil,
        qqMediaMid: String? = nil,
        kugouID: String? = nil,
        quality: ThirdPartyAudioQuality = NetworkAudioQuality.thirdPartyPreferred,
        strict: Bool = false,
        excludedHosts: Set<String> = [],
        allowPlatformFallback: Bool? = nil,
        allowedSourceIDs: Set<String>? = nil,
        platforms: [SongSource]? = nil,
        strictSourceScope: Bool = false
    ) async -> Resolved? {
        let hasSongIdentity = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !artists.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasSongIdentity else { return nil }
        // 默认只在「这首歌自己的平台」找源。
        // 跨平台兜底看着能多救几首，实际上是拿「歌名 + 歌手」去别的平台猜同款，
        // 猜错了就是歌词对、歌不对，比找不到更坑。
        let fallbackEnabled = allowPlatformFallback
            ?? (UserDefaults.standard.object(forKey: "beans.enableSourcePlatformFallback") as? Bool ?? false)
        let candidatePlatforms = (platforms?.isEmpty == false)
            ? (platforms ?? [songSource])
            : sourceCandidates(for: songSource, includeFallbacks: fallbackEnabled)
        let requestedLock: Set<String>? = {
            let list = allowedSourceIDs ?? forcedSourceID.map { [$0] }
            guard let list, !list.isEmpty else { return nil }
            return list
        }()
        // 锁定某个音源失败时，自动回退到全部音源再试一遍，避免"锁死播不了"。
        // 下载换源时要求严格按策略顺序走，所以 strictSourceScope 下不自动放宽。
        let passes: [Set<String>?] = (requestedLock == nil || strictSourceScope)
            ? [requestedLock]
            : [requestedLock, nil]
        let songLabel = "\(name) - \(artists)"
        PlaybackDiag.shared.log("解析开始：\(songLabel) 平台=\(candidatePlatforms.map(\.rawValue).joined(separator: "/")) 锁定源=\(requestedLock?.count ?? 0)")

        for (passIndex, allowList) in passes.enumerated() {
        if passIndex == 1 {
            PlaybackDiag.shared.log("锁定音源没解析出来，自动回退全部音源重试")
        }
        // 用户实测受不了「点歌十几秒才出声」：之前单个平台敢等 25 秒、
        // 一整遍敢等 45 秒，卡一个慢脚本就是十几秒的白等。
        // 现在单个平台最多 6 秒、一整遍最多 10 秒，命中就立刻返回，
        // 超时立刻放弃，让上层给结论或换源，不再默默耗着。
        let deadline = Date().addingTimeInterval(10)

        for candidate in candidatePlatforms {
            if Date() > deadline {
                PlaybackDiag.shared.log("平台 \(candidate.rawValue) 跳过：已超出本遍时间预算")
                break
            }
            let sources = UnblockSourceStore.shared.sources
                .filter { source in
                    guard source.enabled else { return false }
                    if let allowList, !allowList.isEmpty, !allowList.contains(source.id) {
                        return false
                    }
                    // Preset sources generally require a provider-specific id, so only
                    // user scripts participate when this is a name-based fallback.
                    if candidate != songSource { return isScriptSource(source) }
                    return isScriptSource(source)
                        || canUse(source: source, songSource: candidate, neteaseID: neteaseID, qqMid: qqMid, kugouID: kugouID)
                }
            guard !sources.isEmpty else {
                PlaybackDiag.shared.log("平台 \(candidate.rawValue)：没有可用于该平台的音源，跳过")
                continue
            }

            let cacheKey = resolutionCacheKey(
                name: name,
                artists: artists,
                neteaseID: neteaseID,
                songSource: candidate,
                qqMid: qqMid,
                qqMediaMid: qqMediaMid,
                kugouID: kugouID,
                quality: quality,
                strict: strict,
                sources: sources
            )
            if let cached = cachedResolution(for: cacheKey, excludedHosts: excludedHosts) {
                return cached
            }

            let remaining = min(6.0, max(3.0, deadline.timeIntervalSinceNow))
            let startedAt = Date()
            let resolved = await withTimeout(seconds: remaining) {
                await resolveSources(
                    sources,
                    name: name,
                    artists: artists,
                    neteaseID: neteaseID,
                    songSource: candidate,
                    qqMid: qqMid,
                    qqMediaMid: qqMediaMid,
                    kugouID: kugouID,
                    quality: quality,
                    excludedHosts: excludedHosts
                )
            }
            let elapsed = String(format: "%.1fs", Date().timeIntervalSince(startedAt))
            if let resolved {
                // 拿到的是「别的歌刚用过的地址」：脚本串台了，别拿它当这首的地址
                if urlBelongsToAnotherSong(resolved.url, cacheKey: cacheKey) {
                    PlaybackDiag.shared.log("平台 \(candidate.rawValue) 给的是另一首歌刚用过的地址（脚本串台），丢弃重试")
                    continue
                }
                claimURL(resolved.url, cacheKey: cacheKey)
                PlaybackDiag.shared.log("平台 \(candidate.rawValue) 命中：音源「\(resolved.source)」耗时 \(elapsed)")
                storeResolution(resolved, for: cacheKey)
                rememberRecentResolution(
                    resolved,
                    name: name,
                    artists: artists,
                    neteaseID: neteaseID,
                    songSource: songSource,
                    qqMid: qqMid,
                    kugouID: kugouID
                )
                return resolved
            }
            PlaybackDiag.shared.log("平台 \(candidate.rawValue) 无结果：\(sources.count) 个音源都没给地址，耗时 \(elapsed)")
        }
        }
        PlaybackDiag.shared.log("解析失败：所有音源都没给出可用地址")
        return nil
    }

    /// 给一段异步工作套一个硬超时：脚本音源卡住时别把整条播放链路拖死。
    private static func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func sourceCandidates(for primary: SongSource, includeFallbacks: Bool) -> [SongSource] {
        guard includeFallbacks else { return [primary] }
        return [primary, .netease, .qq, .kugou, .kuwo, .migu].reduce(into: []) { result, item in
            if !result.contains(item) { result.append(item) }
        }
    }

    private static func resolutionCacheKey(
        name: String,
        artists: String,
        neteaseID: Int,
        songSource: SongSource,
        qqMid: String?,
        qqMediaMid: String?,
        kugouID: String?,
        quality: ThirdPartyAudioQuality,
        strict: Bool,
        sources: [ThirdPartySource]
    ) -> String {
        let sourceFingerprint = sources.map { requestFingerprint(for: $0) }.joined(separator: "||")
        return [
            songSource.rawValue,
            String(neteaseID),
            qqMid ?? "",
            qqMediaMid ?? "",
            kugouID ?? "",
            name,
            artists,
            quality.rawValue,
            strict ? "strict" : "normal",
            sourceFingerprint
        ].joined(separator: "|")
    }

    // MARK: - 同一个地址不能被两首歌共用（脚本串台的最后一道闸）

    private static let urlOwnerLock = NSLock()
    private static var urlOwner: [String: (key: String, at: Date)] = [:]
    private static let urlOwnerTTL: TimeInterval = 30 * 60

    /// 这个地址是不是刚被「另一首歌」用过？
    /// 第三方脚本共用一份全局状态，偶尔会把上一首的结果交给这一首；
    /// 真出现时两首歌会拿到同一个地址，这里直接认定它串台、丢弃重来。
    private static func urlBelongsToAnotherSong(_ url: URL, cacheKey: String) -> Bool {
        urlOwnerLock.lock()
        defer { urlOwnerLock.unlock() }
        let now = Date()
        urlOwner = urlOwner.filter { $0.value.at.addingTimeInterval(urlOwnerTTL) > now }
        guard let owner = urlOwner[url.absoluteString] else { return false }
        return owner.key != cacheKey
    }

    private static func claimURL(_ url: URL, cacheKey: String) {
        urlOwnerLock.lock()
        urlOwner[url.absoluteString] = (cacheKey, Date())
        urlOwnerLock.unlock()
    }

    // MARK: - 最近一次真正播出来的地址（下载兜底用）

    private static let recentLock = NSLock()
    private static var recentResolutions: [String: (resolved: Resolved, savedAt: Date)] = [:]
    private static let recentTTL: TimeInterval = 15 * 60

    /// 一首歌的稳定标识，播放与下载共用，用来串起"刚刚播出来的是哪个地址"。
    static func songKey(
        name: String,
        artists: String,
        neteaseID: Int,
        songSource: SongSource,
        qqMid: String?,
        kugouID: String?
    ) -> String {
        [songSource.rawValue, String(neteaseID), qqMid ?? "", kugouID ?? "", name, artists]
            .joined(separator: "|")
    }

    private static func rememberRecentResolution(
        _ resolved: Resolved,
        name: String,
        artists: String,
        neteaseID: Int,
        songSource: SongSource,
        qqMid: String?,
        kugouID: String?
    ) {
        let key = songKey(
            name: name,
            artists: artists,
            neteaseID: neteaseID,
            songSource: songSource,
            qqMid: qqMid,
            kugouID: kugouID
        )
        recentLock.lock()
        let now = Date()
        recentResolutions = recentResolutions.filter { $0.value.savedAt.addingTimeInterval(recentTTL) > now }
        recentResolutions[key] = (resolved, now)
        recentLock.unlock()
    }

    /// 下载兜底：直接拿这首歌最近一次成功播放的地址（也就是"当前播放音质"）。
    static func recentResolution(forSongKey key: String) -> Resolved? {
        recentLock.lock()
        defer { recentLock.unlock() }
        guard let entry = recentResolutions[key] else { return nil }
        guard entry.savedAt.addingTimeInterval(recentTTL) > Date() else {
            recentResolutions.removeValue(forKey: key)
            return nil
        }
        return entry.resolved
    }

    // MARK: - 音源速度（用来决定先试谁）

    private static let latencyLock = NSLock()
    private static var sourceLatency: [String: Double] = [:]
    private static var sourceFailureStreak: [String: Int] = [:]
    /// 给错过版本（同名不同版本、时长差太多）的次数，多的往后排
    private static var sourceWrongMatch: [String: Int] = [:]

    /// 某个音源给了个版本不对的地址：记一笔，之后排到后面去。
    static func noteWrongMatch(id: String) {
        guard !id.isEmpty else { return }
        latencyLock.lock()
        sourceWrongMatch[id, default: 0] += 1
        latencyLock.unlock()
    }

    /// 这个音源以前给错过版本吗（给过就在播放前先验时长，别让错的那首先响）。
    static func hasWrongMatchHistory(id: String) -> Bool {
        guard !id.isEmpty else { return false }
        latencyLock.lock()
        let count = sourceWrongMatch[id] ?? 0
        latencyLock.unlock()
        return count >= 1
    }

    static func noteSourceLatency(id: String, seconds: Double) {
        guard !id.isEmpty else { return }
        latencyLock.lock()
        if seconds > 0 {
            let old = sourceLatency[id] ?? seconds
            // 指数平滑，避免一次抖动就改变顺序。
            sourceLatency[id] = old * 0.6 + seconds * 0.4
            sourceFailureStreak[id] = 0
        }
        latencyLock.unlock()
    }

    static func noteSourceFailure(id: String) {
        guard !id.isEmpty else { return }
        latencyLock.lock()
        sourceFailureStreak[id, default: 0] += 1
        latencyLock.unlock()
    }

    /// 第一个源历史上又快又稳时，只跑它一个。
    /// 多开一个只会抢 JS 运行时，每个都变慢，反而拖时间；只有它没底时才并跑第二个兜底。
    private static func sourceIsTrusted(_ source: ThirdPartySource) -> Bool {
        latencyLock.lock()
        let latency = sourceLatency[source.id]
        let streak = sourceFailureStreak[source.id] ?? 0
        latencyLock.unlock()
        guard streak == 0, let latency else { return false }
        return latency <= 2.0
    }

    private static func sourceRank(of source: ThirdPartySource) -> Double {
        latencyLock.lock()
        let latency = sourceLatency[source.id] ?? 4.0
        let streak = Double(sourceFailureStreak[source.id] ?? 0)
        let wrong = Double(sourceWrongMatch[source.id] ?? 0)
        latencyLock.unlock()
        // 平均耗时越长、最近连续失败越多、给错版本的次数越多，越靠后。
        return latency + streak * 5.0 + wrong * 3.0
    }

    private static func cachedResolution(for key: String, excludedHosts: Set<String>) -> Resolved? {
        resolutionCacheLock.lock()
        defer { resolutionCacheLock.unlock() }
        loadPersistentCacheIfNeededLocked()
        let now = Date()

        if let entry = resolutionCache[key] {
            if entry.expiresAt <= now {
                resolutionCache.removeValue(forKey: key)
            } else {
                guard let host = entry.resolved.url.host?.lowercased(), !excludedHosts.contains(host) else {
                    return nil
                }
                return entry.resolved
            }
        }

        guard let persistentEntry = persistentResolutionCache[key] else {
            return nil
        }
        guard persistentEntry.expiresAt > now else {
            persistentResolutionCache.removeValue(forKey: key)
            persistCacheLocked()
            return nil
        }
        guard let url = URL(string: persistentEntry.url),
              let quality = ThirdPartyAudioQuality(rawValue: persistentEntry.quality),
              let host = url.host?.lowercased(),
              !excludedHosts.contains(host) else {
            persistentResolutionCache.removeValue(forKey: key)
            persistCacheLocked()
            return nil
        }

        let resolved = Resolved(url: url, source: persistentEntry.source, quality: quality)
        resolutionCache[key] = ResolutionCacheEntry(
            resolved: resolved,
            expiresAt: now.addingTimeInterval(resolutionCacheTTL)
        )
        return resolved
    }

    private static func storeResolution(_ resolved: Resolved, for key: String) {
        resolutionCacheLock.lock()
        loadPersistentCacheIfNeededLocked()
        let now = Date()
        resolutionCache[key] = ResolutionCacheEntry(
            resolved: resolved,
            expiresAt: now.addingTimeInterval(resolutionCacheTTL)
        )
        // 避免长期运行的应用持续保留已经过期的地址。
        resolutionCache = resolutionCache.filter { $0.value.expiresAt > now }
        persistentResolutionCache[key] = PersistentResolutionCacheEntry(
            url: resolved.url.absoluteString,
            source: resolved.source,
            quality: resolved.quality.rawValue,
            expiresAt: now.addingTimeInterval(persistentResolutionCacheTTL)
        )
        persistentResolutionCache = persistentResolutionCache
            .filter { $0.value.expiresAt > now }
            .sorted { $0.value.expiresAt > $1.value.expiresAt }
            .prefix(persistentResolutionCacheLimit)
            .reduce(into: [String: PersistentResolutionCacheEntry]()) { result, item in
                result[item.key] = item.value
            }
        persistCacheLocked()
        resolutionCacheLock.unlock()
    }

    private static func loadPersistentCacheIfNeededLocked() {
        guard !persistentCacheLoaded else { return }
        persistentCacheLoaded = true
        guard let data = UserDefaults.standard.data(forKey: persistentResolutionCacheKey),
              let decoded = try? JSONDecoder().decode(
                [String: PersistentResolutionCacheEntry].self,
                from: data
              ) else {
            return
        }
        let now = Date()
        persistentResolutionCache = decoded.filter { $0.value.expiresAt > now }
        if persistentResolutionCache.count != decoded.count {
            persistCacheLocked()
        }
    }

    private static func persistCacheLocked() {
        guard let data = try? JSONEncoder().encode(persistentResolutionCache) else { return }
        UserDefaults.standard.set(data, forKey: persistentResolutionCacheKey)
    }

    private static func resolveSources(
        _ sources: [ThirdPartySource],
        name: String,
        artists: String,
        neteaseID: Int,
        songSource: SongSource,
        qqMid: String?,
        qqMediaMid: String?,
        kugouID: String?,
        quality: ThirdPartyAudioQuality,
        excludedHosts: Set<String>
    ) async -> Resolved? {
        guard !sources.isEmpty else { return nil }

        // 相同配置只保留每个请求指纹的第一个，避免重复请求同一个服务。
        var seen = Set<String>()
        let uniqueSources = sources.filter { seen.insert(requestFingerprint(for: $0)).inserted }

        // 谁快先试谁：按历史耗时排序后，只同时跑 2 个。
        // 之前 5 个脚本一起上会把 JS 运行时挤满，每个都更慢，反而拖时间。
        let ordered = uniqueSources.sorted { sourceRank(of: $0) < sourceRank(of: $1) }
        let windowSize = sourceIsTrusted(ordered[0]) ? 1 : min(2, ordered.count)
        return await withTaskGroup(of: (String, Resolved?).self) { group in
            var nextIndex = 0
            while nextIndex < windowSize {
                let source = ordered[nextIndex]
                group.addTask {
                    await requestOneSource(
                        source,
                        name: name,
                        artists: artists,
                        neteaseID: neteaseID,
                        songSource: songSource,
                        qqMid: qqMid,
                        qqMediaMid: qqMediaMid,
                        kugouID: kugouID,
                        quality: quality,
                        excludedHosts: excludedHosts
                    )
                }
                nextIndex += 1
            }
            while let finished = await group.next() {
                if let result = finished.1 {
                    group.cancelAll()
                    return result
                }
                if nextIndex < ordered.count {
                    let source = ordered[nextIndex]
                    group.addTask {
                        await requestOneSource(
                            source,
                            name: name,
                            artists: artists,
                            neteaseID: neteaseID,
                            songSource: songSource,
                            qqMid: qqMid,
                            qqMediaMid: qqMediaMid,
                            kugouID: kugouID,
                            quality: quality,
                            excludedHosts: excludedHosts
                        )
                    }
                    nextIndex += 1
                }
            }
            return nil
        }
    }

    /// 单独向一个音源要地址，顺便记下它快不快。
    private static func requestOneSource(
        _ source: ThirdPartySource,
        name: String,
        artists: String,
        neteaseID: Int,
        songSource: SongSource,
        qqMid: String?,
        qqMediaMid: String?,
        kugouID: String?,
        quality: ThirdPartyAudioQuality,
        excludedHosts: Set<String>
    ) async -> (String, Resolved?) {
        let startedAt = Date()
        let result: Resolved?
        if isScriptSource(source) {
            result = await scriptSourceRequest(
                source: source,
                name: name,
                artists: artists,
                neteaseID: neteaseID,
                songSource: songSource,
                qqMid: qqMid,
                qqMediaMid: qqMediaMid,
                kugouID: kugouID,
                preferredQuality: quality,
                excludedHosts: excludedHosts
            )
        } else {
            result = await presetSourceRequest(
                source: source,
                name: name,
                artists: artists,
                neteaseID: neteaseID,
                songSource: songSource,
                qqMid: qqMid,
                qqMediaMid: qqMediaMid,
                kugouID: kugouID,
                preferredQuality: quality,
                excludedHosts: excludedHosts
            )
        }
        if result != nil {
            noteSourceLatency(id: source.id, seconds: Date().timeIntervalSince(startedAt))
        } else {
            noteSourceFailure(id: source.id)
        }
        return (source.id, result)
    }

    private static func canUse(source: ThirdPartySource, songSource: SongSource, neteaseID: Int, qqMid: String?, kugouID: String?) -> Bool {
        let expectedProvider = providerCode(for: songSource)
        if let provider = source.headers["source"], !provider.isEmpty, provider != expectedProvider {
            return false
        }
        if songSource == .qq {
            return qqMid?.isEmpty == false
        }
        if songSource == .kugou {
            return kugouID?.isEmpty == false
        }
        return neteaseID > 0
    }

    /// 只用"明显打得开/打不开"来判定：403/404 这类直接判死，
    /// 其它情况（CDN 拒绝探测、超时）一律放行，避免误杀能播的地址。
    private static func isObviouslyPlayable(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 3
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return true }
        switch http.statusCode {
        case 401, 403, 404, 410:
            return false
        default:
            return true
        }
    }

    private static func isScriptSource(_ source: ThirdPartySource) -> Bool {
        let kind = source.kind.lowercased()
        return kind.contains("script") || source.script?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private static func presetSourceRequest(
        source: ThirdPartySource,
        name: String,
        artists: String,
        neteaseID: Int,
        songSource: SongSource,
        qqMid: String?,
        qqMediaMid: String?,
        kugouID: String?,
        preferredQuality: ThirdPartyAudioQuality,
        excludedHosts: Set<String>
    ) async -> Resolved? {
        guard !source.template.isEmpty else { return nil }
        let expectedProvider = providerCode(for: songSource)
        if let provider = source.headers["source"], !provider.isEmpty, provider != expectedProvider {
            return nil
        }
        let songIDs: [String]
        switch songSource {
        case .netease where neteaseID > 0:
            songIDs = [String(neteaseID)]
        case .qq:
            guard let qqMid, !qqMid.isEmpty else { return nil }
            songIDs = qqIDCandidates(songID: neteaseID, songMid: qqMid, mediaMid: qqMediaMid)
        case .kugou:
            guard let kugouID, !kugouID.isEmpty else { return nil }
            songIDs = [kugouID]
        case .kuwo, .migu where neteaseID > 0:
            songIDs = [String(neteaseID)]
        default:
            return nil
        }
        let apiKeys = orderedAPIKeys(for: source)
        let apiKeyPlaceholders = ["{apiKey}", "{apikey}", "{key}"]
        let requiresAPIKey = apiKeyPlaceholders.contains { source.template.contains($0) }
        if requiresAPIKey && apiKeys.isEmpty {
            return nil
        }
        for songID in songIDs {
            var baseURLString = source.template
            let idValues: [String: String] = [
                "{id}": songID,
                "{songId}": songID,
                "{songid}": songID,
                "{songID}": songID,
                "{songmid}": qqMid ?? songID,
                "{mid}": qqMid ?? songID,
                "{hash}": kugouID ?? songID
            ]
            for (placeholder, value) in idValues {
                baseURLString = baseURLString.replacingOccurrences(of: placeholder, with: value)
            }
            baseURLString = baseURLString.replacingOccurrences(of: "{source}", with: expectedProvider)
            baseURLString = baseURLString.replacingOccurrences(of: "{name}", with: urlEncoded(name))
            let keyword = ([name, artists].filter { !$0.isEmpty }).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            baseURLString = baseURLString.replacingOccurrences(of: "{keyword}", with: urlEncoded(keyword))
            baseURLString = baseURLString.replacingOccurrences(of: "{artist}", with: urlEncoded(artists))
            for quality in qualityCandidates(for: source, songSource: songSource, preferredQuality: preferredQuality) {
                let urlString = replacingQualityPlaceholders(in: baseURLString, with: quality)
                if !apiKeys.isEmpty {
                    for (originalIndex, apiKey) in apiKeys {
                        let keyedURLString = apiKeyPlaceholders.reduce(urlString) { result, placeholder in
                            result.replacingOccurrences(of: placeholder, with: urlEncoded(apiKey))
                        }
                        guard let url = URL(string: keyedURLString) else { continue }
                        if let resolved = await presetSourceRequestOnce(
                            source: source,
                            url: url,
                            apiKey: apiKey,
                            quality: quality,
                            excludedHosts: excludedHosts
                        ) {
                            rememberWorkingKey(originalIndex, for: source)
                            return resolved
                        }
                    }
                } else if !requiresAPIKey,
                          let url = URL(string: urlString),
                          let resolved = await presetSourceRequestOnce(
                    source: source,
                    url: url,
                    apiKey: nil,
                    quality: quality,
                    excludedHosts: excludedHosts
                ) {
                    return resolved
                }
            }
        }

        return nil
    }

    private static func scriptSourceRequest(
        source: ThirdPartySource,
        name: String,
        artists: String,
        neteaseID: Int,
        songSource: SongSource,
        qqMid: String?,
        qqMediaMid: String?,
        kugouID: String?,
        preferredQuality: ThirdPartyAudioQuality,
        excludedHosts: Set<String>
    ) async -> Resolved? {
        guard let script = source.script?.trimmingCharacters(in: .whitespacesAndNewlines), !script.isEmpty else { return nil }
        let songIDs: [String]
        switch songSource {
        case .netease where neteaseID > 0:
            songIDs = [String(neteaseID)]
        case .qq:
            guard let qqMid, !qqMid.isEmpty else { return nil }
            var candidates: [String] = [qqMid]
            if let qqMediaMid, !qqMediaMid.isEmpty {
                candidates.append(qqMediaMid)
            }
            if neteaseID > 0 {
                candidates.append(String(neteaseID))
            }
            var seen = Set<String>()
            songIDs = candidates.filter { seen.insert($0).inserted }
        case .kugou:
            guard let kugouID, !kugouID.isEmpty else { return nil }
            songIDs = [kugouID]
        case .kuwo, .migu where neteaseID > 0:
            songIDs = [String(neteaseID)]
        default:
            return nil
        }

        // 最多试两档音质，别让一个失效源把整首歌拖到几十秒。
        let qualities = Array(qualityCandidates(for: source, songSource: songSource, preferredQuality: preferredQuality).prefix(2))
        for songID in songIDs {
            for quality in qualities {
                if let resolved = await LXScriptSourceRunner.shared.resolve(
                    source: source,
                    script: script,
                    songSource: songSource,
                    songID: songID,
                    qqMid: qqMid,
                    qqMediaMid: qqMediaMid,
                    kugouID: kugouID,
                    name: name,
                    artists: artists,
                    quality: quality,
                    excludedHosts: excludedHosts
                ) {
                    // 高音质经常"解析得到但打不开"（VIP/无权限），
                    // 先探一下再交出去，打不开就降到下一档，而不是卡在高音质上。
                    if await isObviouslyPlayable(resolved.url) {
                        return resolved
                    }
                    PlaybackDiag.shared.log("音源「\(source.name)」的 \(quality) 地址打不开，降到下一档")
                    continue
                }
            }
        }
        return nil
    }

    private static func presetSourceRequestOnce(
        source: ThirdPartySource,
        url: URL,
        apiKey: String?,
        quality: String,
        excludedHosts: Set<String>
    ) async -> Resolved? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 7
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("BeansMusic-UserSource/1.0", forHTTPHeaderField: "User-Agent")
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        }
        let metadataKeys: Set<String> = [
            "source", "quality", "qualities", "qualityOptions", "qualitys",
            "br", "level", "apiKey", "apiKeys", "apiKeyQuery"
        ]
        for (key, value) in source.headers where !metadataKeys.contains(key) {
            let resolvedValue = value
                .replacingOccurrences(of: "{quality}", with: quality)
                .replacingOccurrences(of: "{source}", with: source.headers["source"] ?? "")
            request.setValue(resolvedValue, forHTTPHeaderField: key)
        }
        request.setValue(quality, forHTTPHeaderField: "quality")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return nil
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let code = responseCode(from: obj), code != 0 && code != 200 {
            return nil
        }
        guard let value = valueAtAnyPath(obj, source.urlPath),
              let resolvedURL = value as? String, !resolvedURL.isEmpty,
              let rawPlayURL = URL(string: resolvedURL),
              let playURL = playablePlaybackURL(from: rawPlayURL, excludedHosts: excludedHosts) else {
            return nil
        }
        return Resolved(
            url: playURL,
            source: source.name,
            quality: ThirdPartyAudioQuality(sourceValue: quality) ?? .kb320,
            sourceID: source.id
        )
    }

    /// 部分第三方接口会固定返回不稳定的 QQ CDN 节点。
    /// 不在这里做 Range 探测：部分 QQ CDN 会拒绝探测请求，但 AVPlayer
    /// 带完整请求头后仍可正常播放。实际失败由 AVPlayer 反馈，再换下一个节点。
    private static func playablePlaybackURL(from rawURL: URL, excludedHosts: Set<String>) -> URL? {
        let candidates = qqPlaybackURLCandidates(for: rawURL)
        for candidate in candidates {
            guard let host = candidate.host?.lowercased() else { continue }
            if excludedHosts.contains(host) {
                continue
            }
            return candidate
        }
        return nil
    }

    private static func qqPlaybackURLCandidates(for url: URL) -> [URL] {
        guard let host = url.host?.lowercased(), isQQPlaybackHost(host) else {
            return [url]
        }
        let hosts = [
            host,
            "isure6.ptqqmusic.gitv.tv",
            "isure.stream.qqmusic.qq.com",
            "dl.stream.qqmusic.qq.com",
            "ws.stream.qqmusic.qq.com",
            "streamoc.music.tc.qq.com"
        ]
        var seen = Set<String>()
        return hosts.compactMap { replacement in
            guard seen.insert(replacement).inserted else { return nil }
            return replacingHost(of: url, with: replacement)
        }
    }

    private static func replacingHost(of url: URL, with replacementHost: String) -> URL? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.host = replacementHost
        return components?.url ?? url
    }

    private static func isQQPlaybackHost(_ host: String) -> Bool {
        host.contains("qq.com") || host.contains("qqmusic") || host.contains("ptqqmusic") || host.contains("gitv.tv")
    }

    private static func replacingQualityPlaceholders(in template: String, with quality: String) -> String {
        ["{quality}", "{br}", "{level}"].reduce(template) { result, placeholder in
            result.replacingOccurrences(of: placeholder, with: quality)
        }
    }

    private static func qualityCandidates(for source: ThirdPartySource, songSource: SongSource, preferredQuality: ThirdPartyAudioQuality) -> [String] {
        let provider = providerCode(for: songSource)
        let supported = Set(UnblockSourceStore.supportedQualities(for: source, providerCode: provider))
        let platformSupported = Set(ThirdPartyAudioQuality.supported(providerCode: provider))
        let sourceDefault = ThirdPartyAudioQuality(sourceValue: source.quality)
        let platformDefault: ThirdPartyAudioQuality = {
            switch songSource {
            case .netease, .qq, .kugou, .kuwo, .migu, .qishui, .bilibili, .webdav:
                return .kb320
            }
        }()

        var ordered: [ThirdPartyAudioQuality] = []
        ordered.append(contentsOf: preferredQuality.fallbackChain)
        if let sourceDefault, sourceDefault != preferredQuality {
            ordered.append(contentsOf: sourceDefault.fallbackChain)
        }
        if platformDefault != preferredQuality && platformDefault != sourceDefault {
            ordered.append(contentsOf: platformDefault.fallbackChain)
        }

        let filtered = ordered.filter {
            platformSupported.contains($0) && (supported.isEmpty || supported.contains($0))
        }
        var seen = Set<String>()
        let result = filtered.compactMap { quality -> String? in
            let trimmed = quality.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || !seen.insert(trimmed).inserted ? nil : trimmed
        }
        if !result.isEmpty { return result }

        // 若源只声明了非标准档位，至少尝试它声明过的档位，不能越过能力表强行请求未知音质。
        if !supported.isEmpty {
            return UnblockSourceStore
                .supportedQualities(for: source, providerCode: provider)
                .map(\.rawValue)
        }

        var fallbackSeen = Set<String>()
        return ordered.compactMap { quality -> String? in
            let trimmed = quality.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || !fallbackSeen.insert(trimmed).inserted ? nil : trimmed
        }
    }

    private static func qqIDCandidates(songID: Int, songMid: String, mediaMid: String?) -> [String] {
        var seen = Set<String>()
        let numericID = songID > 0 ? String(songID) : nil
        return [numericID, mediaMid, songMid].compactMap { raw in
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  seen.insert(value).inserted else { return nil }
            return value
        }
    }

    private static func requestFingerprint(for source: ThirdPartySource) -> String {
        let headers = source.headers
            .filter { $0.key != "source" }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
        let scriptFingerprint = source.script?.hashValue.description ?? ""
        return "\(source.template)|\(source.urlPath)|\(headers)|\(source.quality)|\(scriptFingerprint)"
    }

    private static func sourceAPIKeys(for source: ThirdPartySource) -> [String] {
        var keys: [String] = []
        if let raw = source.headers["apiKeys"], !raw.isEmpty {
            keys.append(contentsOf: raw
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty })
        }
        if let raw = source.headers["apiKey"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            keys.append(raw)
        }
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }

    private static func orderedAPIKeys(for source: ThirdPartySource) -> [(Int, String)] {
        let keys = sourceAPIKeys(for: source)
        var seen = Set<String>()
        let unique = keys.enumerated().compactMap { index, key -> (Int, String)? in
            seen.insert(key).inserted ? (index, key) : nil
        }
        let preferred = UserDefaults.standard.integer(forKey: preferredKeyIndexDefaultsKey(for: source))
        guard let hit = unique.firstIndex(where: { $0.0 == preferred }), hit > 0 else {
            return unique
        }
        var reordered = unique
        let item = reordered.remove(at: hit)
        reordered.insert(item, at: 0)
        return reordered
    }

    private static func rememberWorkingKey(_ index: Int, for source: ThirdPartySource) {
        UserDefaults.standard.set(index, forKey: preferredKeyIndexDefaultsKey(for: source))
    }

    private static func preferredKeyIndexDefaultsKey(for source: ThirdPartySource) -> String {
        "beans.unblock.preferredKeyIndex.\(source.id)"
    }

    private static func responseCode(from object: [String: Any]) -> Int? {
        if let code = object["code"] as? Int {
            return code
        }
        if let code = object["code"] as? NSNumber {
            return code.intValue
        }
        if let code = object["code"] as? String {
            return Int(code)
        }
        return nil
    }

    private static func providerCode(for source: SongSource) -> String {
        switch source {
        case .netease: return "wy"
        case .qq: return "tx"
        case .kugou: return "kg"
        case .kuwo: return "kw"
        case .migu: return "mg"
        case .qishui: return "qs"
        case .bilibili: return "bili"
        case .webdav: return ""
        }
    }

    /// 多个点分路径取值：data.music|data.url|url。
    private static func valueAtAnyPath(_ obj: Any, _ paths: String) -> Any? {
        for path in paths.split(separator: "|") {
            if let value = valueAtPath(obj, String(path)) {
                return value
            }
        }
        return nil
    }

    /// 点分路径取值：url / data.url / data.audioUrl ...
    private static func valueAtPath(_ obj: Any, _ path: String) -> Any? {
        var current: Any = obj
        for key in path.split(separator: ".") {
            if let dict = current as? [String: Any], let next = dict[String(key)] {
                current = next
            } else if let dict = current as? NSDictionary, let next = dict[String(key)] {
                current = next
            } else {
                return nil
            }
        }
        return current
    }

    private static func urlEncoded(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? string
    }

}
