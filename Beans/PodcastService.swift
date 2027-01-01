import Foundation

// MARK: - 播客数据

/// 一集节目。和电台回听共用播放链路，所以字段尽量对齐。
struct PodcastEpisode: Identifiable, Hashable {
    let id: String
    let title: String
    let audioURL: String
    /// 发布日期文案，拿不到就给空
    let dateText: String
    /// 时长（秒），未知为 0
    let duration: Int
    let cover: String
    /// 第几集（网易云给 serialNum）。拿不到就是 0，排序时退回原始顺序
    var serial: Int = 0

    /// 转成电台侧的节目模型，这样播放页、收藏、进度条全都能直接复用
    func program(show: PodcastPick, cover fallback: String) -> RadioProgram {
        RadioProgram(
            id: "pod-\(id)",
            title: title,
            stationName: show.name,
            broadcastId: "",
            date: dateText,
            audioURL: audioURL,
            duration: duration,
            cover: cover.isEmpty ? fallback : cover,
            kind: "podcast",
            // 只有喜马拉雅那种 RSS 音源才要伪装播客客户端，网易云和蜻蜓用默认 UA 就行
            userAgent: show.isRSS ? PodcastService.playerUserAgent : nil
        )
    }
}

/// 一个专辑解析出来的结果
struct PodcastShowDetail {
    var title: String
    var cover: String
    var episodes: [PodcastEpisode]
    /// 源站那边已经翻到底了。分页的分源（网易云）第一页不算全，
    /// 靠这个标记决定要不要接着往后要，免得只拿到 100 集就当成全部。
    var complete: Bool = false
}

// MARK: - 播客服务

enum PodcastService {
    /// 喜马拉雅 CDN 只认播客客户端 UA，浏览器 UA 直接 403。
    /// AVPlayer 默认 UA 本来就是 AppleCoreMedia，这里显式再给一次更保险。
    static let playerUserAgent = "AppleCoreMedia/1.0.0.21A329 (iPhone; U; CPU OS 17_0 like Mac OS X; zh_cn)"
    /// 有些源站只认浏览器 UA，第一次拿不到时换它再试一次
    static let browserUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    // MARK: 推荐（按关键词现搜，不写死节目）

    private static let recommendKey = "beans.podcast.recommend.v1"

    /// 配置里只放搜索词，这里拿每个词去公开目录搜第一条，凑成推荐位。
    /// 结果缓存一天，重开 App 不必每次重搜。
    static func recommend(queries: [String]) async -> [PodcastPick] {
        let words = queries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return cachedRecommend() }

        if isRecommendFresh() {
            let cached = cachedRecommend()
            if !cached.isEmpty { return cached }
        }

        var picks: [PodcastPick] = []
        var seenFeed = Set<String>()
        // 几个词一起搜，别一个词一个词排队等
        let batches = await withTaskGroup(of: (String, [PodcastPick]).self) { group in
            for word in words {
                group.addTask {
                    let hits = await search(word, limit: 3)
                    return (word, Array(hits.prefix(2)))
                }
            }
            var collected: [(String, [PodcastPick])] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }
        // 按配置里的词序排，输出稳定
        for word in words {
            guard let pair = batches.first(where: { $0.0 == word }) else { continue }
            for hit in pair.1 where !seenFeed.contains(hit.feed) {
                seenFeed.insert(hit.feed)
                picks.append(hit)
            }
        }
        guard !picks.isEmpty else { return cachedRecommend() }

        let stamp = UserDefaults.standard
        if let data = try? JSONEncoder().encode(picks) {
            stamp.set(data, forKey: recommendKey)
            stamp.set(Date().timeIntervalSince1970, forKey: recommendKey + ".at")
        }
        return picks
    }

    private static func cachedRecommend() -> [PodcastPick] {
        guard let data = UserDefaults.standard.data(forKey: recommendKey),
              let saved = try? JSONDecoder().decode([PodcastPick].self, from: data)
        else { return [] }
        return saved
    }

    private static func isRecommendFresh() -> Bool {
        let at = UserDefaults.standard.double(forKey: recommendKey + ".at")
        guard at > 0 else { return false }
        return Date().timeIntervalSince1970 - at < 12 * 3600
    }

    // MARK: 本次进入电台后的会话缓存

    /// 进了播客以后，推荐和每个专辑的节目单都只拉一次；
    /// 返回上一层再进来不再重复拉，直到彻底退出电台入口才清掉。
    private static let sessionLock = NSLock()
    private static var sessionPicks: [PodcastPick] = []

    static func recommendOnce(queries: [String]) async -> [PodcastPick] {
        sessionLock.lock()
        let hit = sessionPicks
        sessionLock.unlock()
        if !hit.isEmpty { return hit }

        // 已知空的源不进推荐位（纯本地判断，零请求）
        let list = (await PodcastSources.search(queries: queries, limit: 12))
            .filter { !PodcastSourceHealth.shared.isHidden($0) }
        if !list.isEmpty {
            sessionLock.lock()
            sessionPicks = list
            sessionLock.unlock()
        }
        return list
    }

    /// 彻底退出电台入口时调用：下次再进来重新拉一遍
    static func resetSessionCache() {
        sessionLock.lock()
        sessionPicks = []
        sessionLock.unlock()

        cacheLock.lock()
        cache.removeAll()
        cacheLock.unlock()

        PodcastSources.clearSessionCaches()
    }

    // MARK: 搜索

    /// 用苹果公开的播客目录搜索，不带 key、不用登录。
    /// 搜出来的既有独立播客，也有喜马拉雅上架的专辑（feed 是 ximalaya.com/album/xxx.xml），
    /// 两种都是标准 RSS，后面一套解析就能吃。
    static func search(_ keyword: String, limit: Int = 30) async -> [PodcastPick] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "country", value: "cn"),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        guard let url = comps.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15

        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]]
        else { return [] }

        var seen = Set<String>()
        var picks: [PodcastPick] = []
        for row in results {
            guard let name = row["collectionName"] as? String,
                  let feed = row["feedUrl"] as? String,
                  !feed.isEmpty, !name.isEmpty
            else { continue }
            if seen.contains(feed) { continue }
            seen.insert(feed)
            let artwork = (row["artworkUrl600"] as? String)
                ?? (row["artworkUrl100"] as? String)
                ?? ""
            let count = row["trackCount"] as? Int ?? 0
            picks.append(PodcastPick(
                id: feed,
                name: name,
                feed: feed,
                cover: artwork,
                note: count > 0 ? "\(count) 集" : ""
            ))
        }
        return picks
    }

    // MARK: 专辑解析

    private static let cacheLock = NSLock()
    private static var cache: [String: PodcastShowDetail] = [:]

    /// 拉并解析一个 RSS。同一个专辑在本次运行里只解析一次。
    /// 拉一个 RSS：既给节目单，也告诉调用方「是不是被源站挡了」。
    /// blocked = true 表示拿回来的是网页/HTML（源站拦了），跟「网络抖了一下」不是一回事：
    /// 这种源不该一直挂着让人点进去看空白，界面上直接收起来。
    static func loadWithStatus(feed: String) async -> (detail: PodcastShowDetail?, blocked: Bool) {
        cacheLock.lock()
        if let hit = cache[feed] {
            cacheLock.unlock()
            return (hit, false)
        }
        cacheLock.unlock()

        guard let url = URL(string: feed) else { return (nil, true) }

        var blocked = false
        // 先按播客 UA 要，拿不到/拿到网页就换浏览器 UA 再来一次
        for (index, ua) in [playerUserAgent, browserUserAgent].enumerated() {
            var request = URLRequest(url: url)
            // 之前为了"别干等"压到 15 秒，结果把不少慢一点的 RSS 直接判死；
            // 现在回到 30 秒，宁可这一下多等一会儿，也不能把能听的判成没有。
            request.timeoutInterval = 30
            request.setValue(ua, forHTTPHeaderField: "User-Agent")
            request.setValue("application/rss+xml, application/xml;q=0.9, */*;q=0.8",
                             forHTTPHeaderField: "Accept")

            guard let (payload, response) = try? await URLSession.shared.data(for: request) else {
                if index == 0 {
                    // 两次挨着打只会各挨一刀，中间隔一下再问
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    continue
                }
                return (nil, false)
            }

            let mime = (response as? HTTPURLResponse)?.mimeType ?? ""
            let head = String(data: Data(payload.prefix(2048)), encoding: .utf8)?.lowercased() ?? ""
            if mime.contains("html") || head.contains("<html") || head.contains("<!doctype html") {
                // 源站给了个网页（跳转页 / 403 页 / 反爬页），换 UA 再试
                blocked = true
                continue
            }

            let parsed = await Task.detached(priority: .userInitiated) {
                RSSCenter.parse(payload)
            }.value
            if let parsed {
                cacheLock.lock()
                cache[feed] = parsed
                cacheLock.unlock()
                return (parsed, false)
            }

            // XMLParser 罢工（有些源里混着控制字符/坏转义）：换宽松扫描再解析一次
            let loose = await Task.detached(priority: .userInitiated) {
                RSSCenter.looseParse(payload)
            }.value
            if let loose {
                cacheLock.lock()
                cache[feed] = loose
                cacheLock.unlock()
                return (loose, false)
            }
            blocked = true
        }
        return (nil, blocked)
    }

    static func load(feed: String) async -> PodcastShowDetail? {
        await loadWithStatus(feed: feed).detail
    }

    /// 手动刷新时用：把这个地址的缓存（包括「上次是空」的结论）丢掉
    static func forget(feed: String) {
        cacheLock.lock()
        cache.removeValue(forKey: feed)
        cacheLock.unlock()
    }
}

// MARK: - RSS 解析

private final class RSSCenter: NSObject, XMLParserDelegate {
    private var cover = ""
    private var channelTitle = ""
    private var inChannel = true
    private var inItem = false

    private var itemTitle = ""
    private var itemAudio = ""
    private var itemDate = ""
    private var itemDuration = ""
    private var itemCover = ""

    private var currentElement = ""
    private var buffer = ""
    private var episodes: [PodcastEpisode] = []
    private var index = 0

    static func parse(_ data: Data) -> PodcastShowDetail? {
        let center = RSSCenter()
        let parser = XMLParser(data: data)
        parser.delegate = center
        guard parser.parse() else { return nil }
        return PodcastShowDetail(
            title: center.channelTitle,
            cover: center.cover,
            episodes: center.episodes,
            complete: true
        )
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        buffer = ""

        if elementName == "item" {
            inItem = true
            itemTitle = ""
            itemAudio = ""
            itemDate = ""
            itemDuration = ""
            itemCover = ""
        }

        if elementName == "enclosure" {
            if let url = attributeDict["url"], !url.isEmpty {
                itemAudio = url
            }
        }

        // 封面：<itunes:image href="..."/> 或 <image href="..."/>
        if elementName == "image", let href = attributeDict["href"], cover.isEmpty {
            cover = href
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    /// 大量源把标题塞在 <![CDATA[…]]> 里，不接这个回调标题就全丢了
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) {
            buffer += text
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch elementName {
        case "title":
            if inItem {
                if itemTitle.isEmpty { itemTitle = text }
            } else if inChannel, channelTitle.isEmpty {
                channelTitle = text
            }

        case "pubDate":
            if inItem { itemDate = text }

        case "duration", "itunes:duration":
            if inItem { itemDuration = text }

        case "url":
            // <image><url>…</url></image>
            if !inItem, cover.isEmpty, text.hasPrefix("http") { cover = text }

        case "item":
            inItem = false
            index += 1
            if !itemAudio.isEmpty {
                episodes.append(
                    PodcastEpisode(
                        id: "\(index)",
                        title: itemTitle.isEmpty ? "第 \(index) 集" : itemTitle,
                        audioURL: itemAudio,
                        dateText: Self.shortDate(itemDate),
                        duration: Self.seconds(itemDuration),
                        cover: itemCover.isEmpty ? cover : itemCover
                    )
                )
            }

        case "channel":
            inChannel = false

        default:
            break
        }

        buffer = ""
    }

    /// "Wed, 25 Dec 2026 08:00:00 +0800" 或 ISO 都吃，转成 2026-12-25
    private static func shortDate(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                let out = DateFormatter()
                out.dateFormat = "yyyy-MM-dd"
                return out.string(from: date)
            }
        }
        return String(raw.prefix(16))
    }

    /// 宽松解析：XMLParser 被坏字符/坏转义干趴时的兜底。
    /// 不追求严谨，只把 <item> 里的 <title> 和 <enclosure url> 抠出来，
    /// 能救回一档是一档——「解析失败」不该等于「这档节目没有」。
    static func looseParse(_ data: Data) -> PodcastShowDetail? {
        guard let raw = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else { return nil }

        // 先剔掉 XML 不允许的控制字符
        var text = ""
        text.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars
        where scalar.value == 9 || scalar.value == 10 || scalar.value == 13 || scalar.value >= 32 {
            text.unicodeScalars.append(scalar)
        }
        guard text.contains("<item") else { return nil }

        let parts = text.components(separatedBy: "<item")
        guard parts.count > 1 else { return nil }

        let head = parts[0]
        var cover = attributeValue("itunes:image", "href", in: head)
            ?? attributeValue("image", "href", in: head)
            ?? tag("url", in: head)
            ?? ""
        let channelTitle = tag("title", in: head) ?? ""

        var episodes: [PodcastEpisode] = []
        for (offset, part) in parts.dropFirst().enumerated() {
            guard let url = attributeValue("enclosure", "url", in: part), !url.isEmpty else { continue }
            let title = tag("title", in: part) ?? "第 \(episodes.count + 1) 集"
            let date = tag("pubDate", in: part) ?? tag("lastBuildDate", in: part) ?? ""
            let dur = tag("itunes:duration", in: part) ?? tag("duration", in: part) ?? ""
            if cover.isEmpty {
                cover = attributeValue("itunes:image", "href", in: part) ?? ""
            }
            episodes.append(
                PodcastEpisode(
                    id: "\(offset + 1)",
                    title: title,
                    audioURL: url,
                    dateText: shortDate(date),
                    duration: seconds(dur),
                    cover: cover
                )
            )
        }
        guard !episodes.isEmpty else { return nil }
        return PodcastShowDetail(title: channelTitle, cover: cover, episodes: episodes, complete: true)
    }

    /// 取 <name>…</name> 里的文字
    private static func tag(_ name: String, in block: String) -> String? {
        guard let open = block.range(of: "<\(name)") else { return nil }
        guard let gt = block[open.upperBound...].firstIndex(of: ">") else { return nil }
        let rest = block[block.index(after: gt)...]
        guard let close = rest.range(of: "</\(name)>") else { return nil }
        return decodeEntities(String(rest[..<close.lowerBound]))
    }

    /// 取 <element ... attr="值"> 里的属性
    private static func attributeValue(_ element: String, _ attr: String, in block: String) -> String? {
        guard let open = block.range(of: "<\(element)") else { return nil }
        guard let gt = block[open.upperBound...].firstIndex(of: ">") else { return nil }
        let tagText = String(block[open.upperBound..<gt])
        guard let r = tagText.range(of: "\(attr)=\"") else { return nil }
        let rest = tagText[r.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return decodeEntities(String(rest[..<end]))
    }

    private static func decodeEntities(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.hasPrefix("<![CDATA[") { out = String(out.dropFirst(9)) }
        if out.hasSuffix("]]>") { out = String(out.dropLast(3)) }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        let map = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&#39;": "'"]
        for (k, v) in map { out = out.replacingOccurrences(of: k, with: v) }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "3600" 或 "01:00:00" 两种写法
    private static func seconds(_ raw: String) -> Int {
        guard !raw.isEmpty else { return 0 }
        if let value = Int(raw) { return value }
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        return 0
    }
}
