import Foundation

/// 一条通过筛选的 B 站 MV 候选。
struct BiliMV: Codable, Equatable, Identifiable {
    let bvid: String
    let title: String
    let author: String
    let cover: String?
    let durationSeconds: Int
    let playCount: Int
    let score: Int
    /// 命中官方 MV 库时（网易云）填它的 MV id，平台标记为 netease
    var neteaseId: Int? = nil
    /// bili / netease，老缓存没有这个字段时按 B 站处理
    var platform: String? = nil
    /// 官方源播不通时退回来的 B 站地址
    var fallbackBvid: String? = nil
    /// 命中 QQ 音乐官方 MV 时填它的 vid，平台标记为 qq
    var qqVid: String? = nil
    /// 命中酷狗 MV 时填它的 hash，平台标记为 kugou
    var kugouHash: String? = nil
    /// 命中自己网盘里的视频时填它的文件 id，平台标记为 netdisk
    var netdiskFileId: String? = nil

    var id: String {
        if platform == "netease", let neteaseId { return "ne-\(neteaseId)" }
        if platform == "qq", let qqVid, !qqVid.isEmpty { return "qq-\(qqVid)" }
        if platform == "kugou", let kugouHash, !kugouHash.isEmpty { return "kg-\(kugouHash)" }
        if platform == "netdisk", let netdiskFileId, !netdiskFileId.isEmpty { return "nd-\(netdiskFileId)" }
        return bvid
    }

    var isNetease: Bool { platform == "netease" && (neteaseId ?? 0) > 0 }
    var isQQ: Bool { platform == "qq" && (qqVid?.isEmpty == false) }
    var isKugou: Bool { platform == "kugou" && (kugouHash?.isEmpty == false) }
    var isNetdisk: Bool { platform == "netdisk" && (netdiskFileId?.isEmpty == false) }

    /// 列表里直接标来源，别把 B 站的视频挂成「官方 MV」
    var platformLabel: String {
        if isNetease { return "网易云" }
        if isQQ { return "QQ 音乐" }
        if isKugou { return "酷狗音乐" }
        if isNetdisk { return "网盘" }
        return "B 站"
    }

    var coverURL: URL? {
        guard var text = cover, !text.isEmpty else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        text = text.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: text)
    }
}

/// B 站公开接口的最薄一层封装：搜索、详情、播放直链。
final class BiliMVClient {
    static let shared = BiliMVClient()

    private let session: URLSession
    private var warmed = false

    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private init() {
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.httpCookieStorage = .shared
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    private func applyHeaders(_ request: inout URLRequest) {
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
    }

    /// 详情接口没有 buvid3 会直接 412，先走一遍首页把 cookie 拿回来。
    private func warmupIfNeeded() async {
        if warmed { return }
        guard let url = URL(string: "https://www.bilibili.com/") else { warmed = true; return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        applyHeaders(&request)
        _ = try? await session.data(for: request)
        warmed = true
    }

    private func requestJSON(_ urlString: String, allowRetry: Bool = true) async -> [String: Any]? {
        await warmupIfNeeded()
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        applyHeaders(&request)

        guard let (data, response) = try? await session.data(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, http.statusCode == 412, allowRetry {
            warmed = false
            await warmupIfNeeded()
            return await requestJSON(urlString, allowRetry: false)
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        guard (object["code"] as? Int) == 0 else { return nil }
        return object
    }

    /// 关键词搜索（只看 10 分钟以内的视频，过滤掉整张专辑合集）。
    func search(keyword: String, page: Int = 1) async -> [[String: Any]] {
        let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let url = MVSourceConfig.shared.fill("bili.search", ["keyword": encoded, "page": "\(page)"])
        guard let object = await requestJSON(url),
              let data = object["data"] as? [String: Any],
              let result = data["result"] as? [[String: Any]] else { return [] }
        return result
    }

    /// 详情：拿 cid 与真实时长。
    func detail(bvid: String) async -> (cid: Int, duration: Int)? {
        let url = MVSourceConfig.shared.fill("bili.view", ["bvid": bvid])
        guard let object = await requestJSON(url), let data = object["data"] as? [String: Any] else { return nil }
        var cid = data["cid"] as? Int ?? 0
        if cid == 0, let pages = data["pages"] as? [[String: Any]], let first = pages.first {
            cid = first["cid"] as? Int ?? 0
        }
        let duration = data["duration"] as? Int ?? 0
        guard cid > 0 else { return nil }
        return (cid, duration)
    }

    /// 回 B 站兜底：只认过分门槛的候选，绝不拿搜索第一条能播的就上。
    /// 以前是「第一条能播就用」，结果经常播成器材演示、混音室试听那种配歌视频。
    func firstMatchedPlayable(title: String, artist: String, duration: Double) async -> String? {
        var tried = 0
        for query in ["\(title) \(artist) MV", "\(title) \(artist)"] {
            let items = await search(keyword: query)
            for item in items {
                guard let candidate = BiliMVMatcher.score(
                    item: item,
                    songName: title,
                    artist: artist,
                    songDuration: duration
                ), candidate.score >= BiliMVMatcher.threshold else { continue }
                tried += 1
                if tried > 4 { return nil }
                guard let detail = await detail(bvid: candidate.bvid) else { continue }
                if await playURL(bvid: candidate.bvid, cid: detail.cid) != nil { return candidate.bvid }
            }
        }
        return nil
    }

    /// 网易云 MV 取不到直链时，用「歌名 + 歌手」回 B 站临时找一条真能播的。
    /// 只试前几条，避免拖慢进入播放的速度。
    func firstPlayable(keyword: String) async -> String? {
        let items = await search(keyword: keyword)
        var failures = 0
        for item in items {
            guard let bvid = item["bvid"] as? String, !bvid.isEmpty else { continue }
            guard let detail = await detail(bvid: bvid) else {
                failures += 1
                if failures >= 4 { break }
                continue
            }
            if await playURL(bvid: bvid, cid: detail.cid) != nil { return bvid }
            failures += 1
            if failures >= 4 { break }
        }
        return nil
    }

    /// 播放直链：免登录走 html5 通道，先要 720p，失败再降档。
    func playURL(bvid: String, cid: Int) async -> URL? {
        for qn in [64, 32, 16] {
            let url = MVSourceConfig.shared.fill("bili.playurl", ["bvid": bvid, "cid": "\(cid)", "qn": "\(qn)"])
            guard let object = await requestJSON(url), let data = object["data"] as? [String: Any] else { continue }
            if let durl = data["durl"] as? [[String: Any]],
               let first = durl.first,
               let text = first["url"] as? String,
               let link = URL(string: text) {
                return link
            }
        }
        return nil
    }
}

/// 匹配引擎：四道硬门槛 + 加权打分，宁可不出也不出错。
enum BiliMVMatcher {
    /// 分数低于这个值就当没有 MV，入口不显示。
    static let threshold = 75

    private static let blockWords = [
        "翻唱", "伴奏", "remix", "dj", "ktv", "纯音乐", "钢琴", "吉他",
        "鬼畜", "混剪", "串烧", "慢速", "加速", "8d", "片段", "副歌",
        "教学", "教程", "reaction", "舞蹈", "合唱", "抄袭", "模仿",
        // 器材演示、录音棚试听这类「配歌视频」，跟 MV 没关系
        "混音", "监听", "音箱", "音响", "耳机", "声卡", "麦克风", "录音棚",
        "工作室", "母带", "试听", "试音", "音质", "hifi", "hi-res", "无损", "升频",
        "调音", "器材", "测评", "开箱", "设备", "对比测试", "声学",
        "功放", "解码", "耳放", "分频", "声场", "发烧", "鉴赏", "播放器"
    ]

    /// UP 主本身是器材 / 音频类账号的一律不要
    private static let blockAuthors = [
        "测评", "评测", "声学", "音响", "音频", "监听", "器材", "发烧", "开箱", "声卡", "试音"
    ]

    /// 分区是数码 / 科技这类的一律不要（器材演示基本都在这些区）
    private static let blockCategories = ["数码", "科技", "机械", "家居房产"]

    /// 现场、综艺、饭拍这类降权，官方 MV 才是第一优先。
    private static let weakWords = ["现场", "live", "演唱会", "综艺", "节目", "彩排", "饭拍", "采访"]

    private static let officialWords = ["官方", "official", "高清mv", "mv版", "官摄"]

    static func primaryArtist(_ raw: String) -> String {
        let separators = CharacterSet(charactersIn: "/、,&;；|")
        let parts = raw.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.first ?? raw
    }

    /// 只留下中文、字母、数字，去掉空格、符号和 B 站搜索的高亮标签。
    static func normalize(_ text: String) -> String {
        var value = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        value = value.lowercased()
        var view = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value) || CharacterSet.alphanumerics.contains(scalar) {
                view.append(scalar)
            }
        }
        return String(view)
    }

    /// 去掉【4K修复】这类括号内容，只留主干标题。
    static func stripBrackets(_ text: String) -> String {
        var value = text
        let patterns = ["【[^】]*】", "\\[[^\\]]*\\]", "（[^）]*）", "\\([^)]*\\)", "「[^」]*」", "『[^』]*』"]
        for pattern in patterns {
            value = value.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return value
    }

    private static func parseDuration(_ raw: Any?) -> Int {
        if let value = raw as? Int { return value }
        if let value = raw as? Double { return Int(value) }
        guard let text = raw as? String else { return 0 }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        return Int(text) ?? 0
    }

    static func score(item: [String: Any], songName: String, artist: String, songDuration: Double) -> BiliMV? {
        guard let bvid = item["bvid"] as? String,
              let rawTitle = item["title"] as? String else { return nil }

        let title = rawTitle.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let author = (item["author"] as? String) ?? ""
        let tag = (item["tag"] as? String) ?? ""
        let description = (item["description"] as? String) ?? ""
        let typeName = (item["typename"] as? String) ?? ""
        let play = (item["play"] as? Int) ?? 0
        let seconds = parseDuration(item["duration"])

        let songKey = normalize(stripBrackets(songName))
        let songRawKey = normalize(songName)
        let artistKey = normalize(artist)
        guard songKey.count >= 2, !artistKey.isEmpty else { return nil }

        // 门槛一：标题里要有准确歌名
        let titleKey = normalize(stripBrackets(title))
        let titleRawKey = normalize(title)
        guard titleKey.contains(songKey) || titleRawKey.contains(songRawKey) else { return nil }

        // 门槛二：歌手必须出现在标题 / UP 主 / 标签 / 简介里
        let blob = normalize(title + " " + author + " " + tag + " " + description)
        guard blob.contains(artistKey) else { return nil }

        // 门槛三：标题带翻唱、伴奏、器材演示这类词一律不要
        let lowerTitle = title.lowercased()
        for word in blockWords where lowerTitle.contains(word) { return nil }
        let lowerAuthor = author.lowercased()
        for word in blockAuthors where lowerAuthor.contains(word) { return nil }
        if blockCategories.contains(where: { typeName.contains($0) }) { return nil }

        // 门槛四：时长不能离谱（单曲 MV 不会超过 10 分钟）
        guard seconds > 30, seconds <= 600 else { return nil }

        var score = 40 + 20

        if songDuration > 30 {
            let ratio = Double(seconds) / songDuration
            guard ratio >= 0.65, ratio <= 1.45 else { return nil }
            if abs(ratio - 1) <= 0.08 {
                score += 15
            } else if abs(ratio - 1) <= 0.2 {
                score += 8
            }
        }

        if weakWords.contains(where: { lowerTitle.contains($0) }) { score -= 20 }
        if officialWords.contains(where: { lowerTitle.contains($0) }) { score += 20 }
        if normalize(typeName) == "mv" { score += 10 }
        if normalize(author).contains(artistKey) { score += 12 }
        if author.contains("官方") { score += 8 }
        if play >= 1_000_000 {
            score += 10
        } else if play >= 100_000 {
            score += 6
        } else if play >= 10_000 {
            score += 3
        }

        guard score >= threshold else { return nil }

        let cover = (item["pic"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
        return BiliMV(
            bvid: bvid,
            title: title,
            author: author,
            cover: cover,
            durationSeconds: seconds,
            playCount: play,
            score: score
        )
    }

    static func find(song: Song) async -> BiliMV? {
        let artist = primaryArtist(song.artists)
        guard normalize(song.name).count >= 2, !normalize(artist).isEmpty else { return nil }

        var best: BiliMV?
        let queries = ["\(song.name) \(artist) MV", "\(song.name) \(artist)"]
        for query in queries {
            let items = await BiliMVClient.shared.search(keyword: query)
            for item in items {
                guard let candidate = score(item: item, songName: song.name, artist: artist, songDuration: song.duration) else { continue }
                if candidate.score > (best?.score ?? 0) { best = candidate }
            }
            if (best?.score ?? 0) >= 95 { break }
        }
        return best
    }
}

/// 官方 MV 库（网易云）这一层：按歌名 + 歌手精确查，命中就是权威。
enum NetEaseMVMatcher {
    /// 和 B 站用同一套尺子打分：歌名一致、歌手一致、时长贴不贴，谁的分数高用谁
    static func score(title: String, artist: String, duration: Int, song: Song) -> Int? {
        let songKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(song.name))
        let titleKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(title))
        guard songKey.count >= 2 else { return nil }
        // 歌名必须对得上，官方库里同名不同歌的情况也不少
        guard titleKey == songKey || titleKey.contains(songKey) || songKey.contains(titleKey) else { return nil }

        let artistKey = BiliMVMatcher.normalize(BiliMVMatcher.primaryArtist(song.artists))
        let resultArtist = BiliMVMatcher.normalize(artist)
        guard !artistKey.isEmpty, !resultArtist.isEmpty else { return nil }
        guard resultArtist.contains(artistKey) || artistKey.contains(resultArtist) else { return nil }

        for word in ["翻唱", "伴奏", "remix", "dj", "ktv", "片段", "预告"] where title.lowercased().contains(word) {
            return nil
        }

        var score = 40 + 30
        if song.duration > 30, duration > 0 {
            let diff = abs(Double(duration) - song.duration)
            if diff <= 5 { score += 25 }
            else if diff <= 15 { score += 12 }
            else if diff > 60 { return nil }
        }
        // 官方 MV 时长天然贴合，给一点平台加权，只用于同分时胜出
        score += 5
        return score
    }

    static func find(song: Song, biliFallback: BiliMV?) async -> BiliMV? {
        guard let results = try? await NetEaseAPI.shared.searchMVs(keyword: "\(song.name) \(BiliMVMatcher.primaryArtist(song.artists))", limit: 8),
              !results.isEmpty else { return nil }
        var best: (score: Int, item: (id: Int, name: String, artist: String, duration: Int, cover: URL?))?
        for item in results {
            guard let value = score(title: item.name, artist: item.artist, duration: item.duration, song: song) else { continue }
            if value > (best?.score ?? 0) { best = (value, item) }
        }
        guard let best, best.score >= 75 else { return nil }
        return BiliMV(
            bvid: "",
            title: best.item.name,
            author: best.item.artist,
            cover: best.item.cover?.absoluteString,
            durationSeconds: best.item.duration,
            playCount: 0,
            score: best.score,
            neteaseId: best.item.id,
            platform: "netease",
            fallbackBvid: biliFallback?.bvid
        )
    }
}

/// 全局入口状态：当前歌曲对应哪条 MV，以及视频页是否打开。
final class MVEntryCenter: ObservableObject {
    static let shared = MVEntryCenter()

    @Published private(set) var match: BiliMV?
    @Published var isPlayerPresented = false

    private struct CachedMatch: Codable {
        let mv: BiliMV?
        let savedAt: Double
    }

    private static let cacheKey = "beans.mvMatchCache.v2"
    private static let cacheLifetime: Double = 24 * 60 * 60

    private var task: Task<Void, Never>?
    private var currentKey = ""
    private var cache: [String: CachedMatch] = [:]

    private init() {
        loadCache()
    }

    func refresh(song: Song?) {
        let key: String
        if let song {
            key = "\(song.name)|\(song.artists)|\(Int(song.duration))"
        } else {
            key = ""
        }
        guard key != currentKey else { return }
        currentKey = key
        task?.cancel()
        task = nil
        match = nil

        guard let song, normalizeSongKey(song.name).count >= 2 else { return }

        if let cached = cache[key], Date().timeIntervalSince1970 - cached.savedAt < Self.cacheLifetime {
            match = cached.mv
            return
        }

        task = Task { [weak self] in
            // 播三秒再搜，划过去切歌不发请求。
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }

            // 接口地址在远程配置里，先用兜底值，拉到新配置就换
            await MVSourceConfig.shared.load()
            // 来源的默认顺序/默认开关也跟着远程走（用户自己排过的不动）
            await MainActor.run { VideoSourceOrderStore.shared.applyRemoteDefaultsIfNeeded() }

            // 按「播放设置 → 视频来源」里的顺序和开关来：开着的才问，排前面的优先。
            let plan = await MainActor.run { VideoSourceOrderStore.shared.enabledOrder }
            guard !plan.isEmpty else {
                await MainActor.run { self?.publish(nil, for: key) }
                return
            }

            var found: [MVSourceKind: BiliMV] = [:]
            var best: BiliMV?

            await withTaskGroup(of: (MVSourceKind, BiliMV?).self) { group in
                for kind in plan {
                    group.addTask { (kind, await Self.match(kind, song: song)) }
                }
                for await (kind, mv) in group {
                    if Task.isCancelled { return }
                    guard let mv else { continue }
                    found[kind] = mv
                    // 谁排在前用谁；前面的还没回来就先亮一个，别让人干等
                    let picked = plan.first { found[$0] != nil }.flatMap { found[$0] }
                    if let picked, picked.id != best?.id {
                        best = picked
                        await MainActor.run { self?.publish(picked, for: key) }
                    }
                }
            }

            if best == nil {
                await MainActor.run { self?.publish(nil, for: key) }
            }
        }
    }

    /// 一个来源问一次，失败就当没有
    private static func match(_ kind: MVSourceKind, song: Song) async -> BiliMV? {
        switch kind {
        case .kugou:
            return await KugouMVMatcher.find(song: song)
        case .bilibili:
            return await BiliMVMatcher.find(song: song)
        case .qq:
            return await QQMusicMVMatcher.find(song: song)
        case .netease:
            return await NetEaseMVMatcher.find(song: song, biliFallback: nil)
        case .netdisk:
            return await NetdiskVideoMatcher.find(song: song)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        currentKey = ""
        match = nil
    }

    /// 改了视频来源的排序/开关：清掉当前结果和缓存，下一首按新设置重新匹配
    func clearMatch() {
        task?.cancel()
        task = nil
        currentKey = ""
        match = nil
        cache.removeAll()
        saveCache()
    }

    /// 发布结果：当前歌已经切走就丢掉，避免上一首的结果写到下一首头上
    private func publish(_ mv: BiliMV?, for key: String) {
        guard currentKey == key else { return }
        match = mv
        store(CachedMatch(mv: mv, savedAt: Date().timeIntervalSince1970), for: key)
    }

    private func normalizeSongKey(_ text: String) -> String {
        BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(text))
    }

    private func store(_ entry: CachedMatch, for key: String) {
        cache[key] = entry
        if cache.count > 60 {
            let sorted = cache.sorted { $0.value.savedAt > $1.value.savedAt }
            cache = Dictionary(uniqueKeysWithValues: sorted.prefix(40).map { ($0.key, $0.value) })
        }
        saveCache()
    }

    private func loadCache() {
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let decoded = try? JSONDecoder().decode([String: CachedMatch].self, from: data) else { return }
        cache = decoded
    }

    private func saveCache() {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        UserDefaults.standard.set(data, forKey: Self.cacheKey)
    }
}