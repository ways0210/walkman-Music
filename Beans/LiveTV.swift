import Foundation

// MARK: - 电视频道

/// 一个播放地址，连它自己要求的请求头一起带。
/// 有些源（APTV 那种）不带 http-user-agent 就回 404，所以每个地址的 UA 要各自存。
struct LiveSource: Codable, Hashable {
    var stream: String
    var referer: String?
    var userAgent: String?
}

/// 一个电视频道。地址里的 {code} 会被 code 替换，方便一条模板管 18 个台。
struct TVChannel: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    /// 分组名，比如「中央台」「地方台」「自定义」，列表按这个排序
    var group: String?
    /// 播放地址，可以写 {code} 占位
    var stream: String
    /// 台标
    var logo: String?
    /// 一句话说明，一般留空，卡片上不显示
    var note: String?
    /// 央视台代号，cctv1、cctvjilu 这种；节目单要靠它查
    var code: String?
    /// 请求这个流时要不要带 Referer（央视的流带一下更稳）
    var referer: String?
    /// 自定义 UserAgent
    var userAgent: String?
    /// 来自哪个订阅源（贴进来的 .m3u 列表），手加的台是 nil
    var subId: String? = nil
    /// 兜底源：主地址起不来就依次往下试，列表里这个台还是一个
    var backup: [LiveSource]? = nil

    /// 拼出真正能播的地址
    var playURL: URL? {
        var text = stream
        if text.contains("{code}"), let code {
            text = text.replacingOccurrences(of: "{code}", with: code)
        }
        return URL(string: text)
    }
}

// MARK: - 配置

struct LiveTVConfig: Codable {
    var version: Int?
    var updatedAt: String?
    var channels: [TVChannel]?
    /// 节目单接口模板，支持 {code} 和 {date}
    var epg: String?
    /// 节目单里时间用哪个时区，默认东八区
    var timezone: String?
    /// 卡片上「正在播」多久刷一次，单位秒
    var epgRefresh: Int?
    /// 远程下发的「常驻订阅源」：作者那边每天自动重建清单，App 这边按需同步就行。
    /// 用户手动删掉之后不会再被塞回来。
    var subscriptions: [LiveTVBuiltinSub]?
    /// 订阅源里只收这几个分组的台，别的一律不进列表；不填就全收
    var keepGroups: [String]?
    /// 第三方 XMLTV 节目单整份地址（老张 EPG），卫视这些没 CNTV code 的台靠它出节目单
    var xmltv: String?
}

// MARK: - 节目单

struct TVProgramSlot: Identifiable, Hashable {
    var id: String
    var title: String
    var startTime: Date?
    var endTime: Date?
    var startText: String
    var endText: String
    var isOnAir: Bool

    var timeText: String {
        if startText.isEmpty { return "" }
        return "\(startText)–\(endText)"
    }
}

// MARK: - 内置兜底

enum LiveTVBuiltin {
    /// 央视 18 个台的代号 → 名称。实测这条地址 18 个台全是 200，最高 1080p。
    static let cctvChannels: [(code: String, name: String)] = [
        ("cctv1", "CCTV-1 综合"),
        ("cctv2", "CCTV-2 财经"),
        ("cctv3", "CCTV-3 综艺"),
        ("cctv4", "CCTV-4 中文国际"),
        ("cctv5", "CCTV-5 体育"),
        ("cctv5plus", "CCTV-5+ 体育赛事"),
        ("cctv6", "CCTV-6 电影"),
        ("cctv7", "CCTV-7 国防军事"),
        ("cctv8", "CCTV-8 电视剧"),
        ("cctvjilu", "CCTV-9 纪录"),
        ("cctv10", "CCTV-10 科教"),
        ("cctv11", "CCTV-11 戏曲"),
        ("cctv12", "CCTV-12 社会与法"),
        ("cctv13", "CCTV-13 新闻"),
        ("cctvchild", "CCTV-14 少儿"),
        ("cctv15", "CCTV-15 音乐"),
        ("cctv16", "CCTV-16 奥林匹克"),
        ("cctv17", "CCTV-17 农业农村"),
    ]

    static let streamTemplate = "https://ldncctvwbcdbyte.volcfcdn.com/ldncctvwbcd/cdrmld{code}_1/index.m3u8"
    static let epgTemplate = "https://api.cntv.cn/epg/getEpgInfoByChannelNew?c={code}&d={date}&serviceId=tvcctv&t=json"

    /// 远程一条都没拉到的时候，至少还有这 18 个台可用
    static var channels: [TVChannel] {
        cctvChannels.map { item in
            TVChannel(
                id: item.code,
                name: item.name,
                group: "中央台",
                stream: streamTemplate,
                logo: nil,
                note: nil,
                code: item.code,
                referer: "https://tv.cctv.com/",
                userAgent: nil
            )
        }
    }
}

// MARK: - 自己加的台

/// 一个订阅源：用户贴进来的 .m3u 播放列表。
/// 台是每次现拉现解的，作者那边改了、加了台，这边刷新一下就跟上，不用重新贴。
struct LiveTVSubscription: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var url: String
    /// 上次同步成功时源里有多少台
    var count: Int
    /// 上次同步的时间戳，用来判断该不该自动刷
    var lastAt: Double?
}

/// 远程配置里带的常驻订阅源（作者每天自动重建那种），不是用户手贴的
struct LiveTVBuiltinSub: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var url: String
}

/// 记一下常驻源哪些装过、哪些被用户删了：
/// 装过的不重复装（免得把用户改过的名字又覆盖回去），删了的不再塞回来。
enum LiveTVBuiltinSubStore {
    private static let installedKey = "beans.live.builtinSubs.installed.v1"
    private static let removedKey = "beans.live.builtinSubs.removed.v1"

    static var installed: [String] {
        UserDefaults.standard.stringArray(forKey: installedKey) ?? []
    }

    static var removed: [String] {
        UserDefaults.standard.stringArray(forKey: removedKey) ?? []
    }

    static func markInstalled(_ id: String) {
        var list = installed
        guard !list.contains(id) else { return }
        list.append(id)
        UserDefaults.standard.set(list, forKey: installedKey)
    }

    static func markRemoved(_ id: String) {
        var list = removed
        guard !list.contains(id) else { return }
        list.append(id)
        UserDefaults.standard.set(list, forKey: removedKey)
    }
}

/// 验过的地址缓存：同一条地址 12 小时内不重复验，反复进直播页也不会一直等
struct LiveTVVerifyRecord: Codable {
    var ok: Bool
    var at: Double
}

enum LiveTVVerifyCache {
    private static let key = "beans.live.verified.v1"
    /// 一条地址验过 12 小时内算数，过期重验（作者那边每天会换源）
    static let ttl: Double = 12 * 3600

    static var all: [String: LiveTVVerifyRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: LiveTVVerifyRecord].self, from: data)
        else { return [:] }
        return map
    }

    static func save(_ map: [String: LiveTVVerifyRecord]) {
        // 顺手把一周前的清掉，别让这个字典越滚越大
        let now = Date().timeIntervalSince1970
        var trimmed = map.filter { now - $0.value.at < 7 * 24 * 3600 }
        if trimmed.count > 6000 { trimmed = [String: LiveTVVerifyRecord]() }
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func cached(_ url: String) -> Bool? {
        guard let record = all[url] else { return nil }
        if Date().timeIntervalSince1970 - record.at > ttl { return nil }
        return record.ok
    }

    static func put(_ url: String, ok: Bool) {
        var map = all
        map[url] = LiveTVVerifyRecord(ok: ok, at: Date().timeIntervalSince1970)
        save(map)
    }

    /// 一次写一批：验完一整轮再落盘，省得四百多条各写一遍
    static func write(_ batch: [String: Bool]) {
        guard !batch.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        var map = all
        for (url, ok) in batch {
            map[url] = LiveTVVerifyRecord(ok: ok, at: now)
        }
        save(map)
    }
}

enum LiveTVSubscriptionStore {
    private static let key = "beans.live.subscriptions.v1"

    static var all: [LiveTVSubscription] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([LiveTVSubscription].self, from: data)
        else { return [] }
        return list
    }

    static func save(_ list: [LiveTVSubscription]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func put(_ item: LiveTVSubscription) {
        var list = all
        if let index = list.firstIndex(where: { $0.id == item.id }) {
            list[index] = item
        } else {
            list.append(item)
        }
        save(list)
    }

    static func remove(id: String) {
        save(all.filter { $0.id != id })
    }
}

/// 收藏的台：只存归一后的台名，远程怎么改表都不影响收藏还在不在
enum LiveFavoriteStore {
    private static let key = "beans.live.favorites.v1"

    static var all: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: key) }
    }

    static func isFavorite(_ name: String) -> Bool {
        all.contains(LiveTVStore.channelKey(name))
    }

    @discardableResult
    static func toggle(_ name: String) -> Bool {
        let k = LiveTVStore.channelKey(name)
        var set = all
        if set.contains(k) { set.remove(k) } else { set.insert(k) }
        all = set
        return set.contains(k)
    }
}

/// 每个台记住上次手动选的线路。下次进来还是这条，只有它起不来才回落到别的
enum LiveSourceMemoryStore {
    private static let key = "beans.live.pickedSource.v1"

    private static var dict: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func stream(for name: String) -> String? {
        dict[LiveTVStore.channelKey(name)]
    }

    static func remember(_ stream: String, for name: String) {
        var d = dict
        d[LiveTVStore.channelKey(name)] = stream
        dict = d
    }
}

/// 用户自己填的台和订阅源都存在本地，不动远程配置。远程改地址不会把它冲掉。
enum LiveTVUserStore {
    private static let key = "beans.live.userChannels.v1"

    /// 订阅源多久没同步就自动同步一次（秒）
    static let staleAfter: Double = 6 * 3600

    static var channels: [TVChannel] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([TVChannel].self, from: data)
        else { return [] }
        return list
    }

    static func save(_ list: [TVChannel]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: 单条流

    static func addSingle(name: String, url: String) -> Int {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, trimmedURL.lowercased().hasPrefix("http") else { return 0 }
        var list = channels
        let name = trimmedName.isEmpty ? defaultName(for: trimmedURL) : trimmedName
        // 已经有这个台就只往它的兜底线路里塞，别在列表里冒出第二个同名台
        if let idx = list.firstIndex(where: { LiveTVStore.channelKey($0.name) == LiveTVStore.channelKey(name) }) {
            var item = list[idx]
            if item.stream == trimmedURL { return 0 }
            var backups = item.backup ?? []
            if backups.contains(where: { $0.stream == trimmedURL }) { return 0 }
            backups.append(LiveSource(stream: trimmedURL, referer: nil, userAgent: nil))
            item.backup = backups
            list[idx] = item
            save(list)
            return 1
        }
        list.append(TVChannel(
            id: "user-\(UUID().uuidString.prefix(8))",
            name: name,
            group: "自定义",
            stream: trimmedURL,
            logo: nil,
            note: nil,
            code: nil,
            referer: nil,
            userAgent: nil,
            subId: nil
        ))
        save(list)
        return 1
    }

    // MARK: 贴地址进来

    enum SourceKind { case single, playlist, failed }

    /// 贴进来的可能是一条流，也可能是一个 .m3u 播放列表。
    /// 是列表就存成订阅源，台现拉现解——作者更新了这边刷新就跟上，不用重新贴。
    static func addSource(name: String, url: String) async -> (kind: SourceKind, count: Int, skipped: Int) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, trimmedURL.lowercased().hasPrefix("http") else {
            return (.failed, 0, 0)
        }

        guard let text = await fetchText(trimmedURL) else {
            // 拉不下来，先当一条流试着加，总比什么都不做强
            let added = addSingle(name: trimmedName, url: trimmedURL)
            return (added > 0 ? .single : .failed, added, 0)
        }

        guard text.contains("#EXTINF") else {
            let added = addSingle(name: trimmedName, url: trimmedURL)
            return (added > 0 ? .single : .failed, added, 0)
        }

        let parsed = parsePlaylist(text)
        guard !parsed.rows.isEmpty else { return (.failed, 0, parsed.skipped) }

        // 同一个地址已经订阅过就别再建一个，直接刷新它
        if let existing = LiveTVSubscriptionStore.all.first(where: { $0.url == trimmedURL }) {
            let result = await syncSubscription(id: existing.id)
            return (.playlist, max(0, result.count), result.skipped)
        }

        let sub = LiveTVSubscription(
            id: "sub-\(UUID().uuidString.prefix(8))",
            name: trimmedName.isEmpty ? defaultName(for: trimmedURL) : trimmedName,
            url: trimmedURL,
            count: 0,
            lastAt: nil
        )
        LiveTVSubscriptionStore.put(sub)
        let applied = apply(parsed: parsed, to: sub)
        return (.playlist, applied, parsed.skipped)
    }

    // MARK: 同步

    /// 重新拉一个订阅源、重解析、把它名下的台整体换掉。
    /// count 返回 -1 表示这次没拉到（网络或地址挂了），上次的台原样保留。
    @discardableResult
    static func syncSubscription(id: String) async -> (count: Int, skipped: Int) {
        guard let sub = LiveTVSubscriptionStore.all.first(where: { $0.id == id }) else { return (0, 0) }
        guard let text = await fetchText(sub.url), text.contains("#EXTINF") else {
            return (-1, 0)
        }
        let parsed = parsePlaylist(text)

        // 远程配置里给了 keepGroups 就只留这几个分组：国际、儿童、港澳台这些
        // 实测基本起不来，别再让它们进列表占地方，也别白等一轮验源。
        let allowed = LiveTVStore.keepGroups
        var kept = parsed
        if !allowed.isEmpty {
            let dropped = parsed.rows.filter { !allowed.contains($0.group) }
            kept = (rows: parsed.rows.filter { allowed.contains($0.group) },
                    skipped: parsed.skipped + dropped.count)
        }

        // 先验再收：主清单拉不起来的地址不写进台表，列表里就不会一堆点了报错的台。
        // 验过的地址缓存 12 小时，反复进页面不会重复等。
        var skipped = kept.skipped
        let checks = await probeAll(kept.rows.map { $0.stream })
        var rows: [ParsedChannel] = []
        for row in kept.rows {
            if checks[row.stream] == true {
                rows.append(row)
            } else {
                skipped += 1
            }
        }
        // 一条都没剩下来，多半是这次网络抽了，别把上一批好台清空；
        // 但把这次时间记下来，免得每次进直播页都从头再验几百条
        guard !rows.isEmpty else {
            var touched = sub
            touched.lastAt = Date().timeIntervalSince1970
            LiveTVSubscriptionStore.put(touched)
            return (-1, skipped)
        }

        let applied = apply(parsed: (rows: rows, skipped: skipped), to: sub)
        return (applied, skipped)
    }

    /// 把解析结果整体写进去：先删这个源名下的旧台，再加新的
    private static func apply(
        parsed: (rows: [ParsedChannel], skipped: Int),
        to sub: LiveTVSubscription
    ) -> Int {
        var list = channels
        let prefix = "sub-\(sub.id)-"
        list.removeAll { $0.id.hasPrefix(prefix) }

        // 带时效签名的地址迟早会过期，统一挪到后面当备用，别让它占住主源的位置
        var rows = parsed.rows.filter { !hasExpiringSignature($0.stream) }
        rows.append(contentsOf: parsed.rows.filter { hasExpiringSignature($0.stream) })
        // 和手加的单台、内置台重名同址的跳过，别弄出两行一样的
        var existing = Set(list.map { $0.name + "|" + $0.stream })
        var added = 0
        for (index, item) in rows.enumerated() {
            let sig = item.name + "|" + item.stream
            if existing.contains(sig) { continue }
            existing.insert(sig)
            list.append(TVChannel(
                id: "\(prefix)\(index)-\(shortHash(item.stream))",
                name: item.name,
                group: item.group,
                stream: item.stream,
                logo: item.logo,
                note: nil,
                code: nil,
                referer: item.referer,
                userAgent: item.userAgent,
                subId: sub.id
            ))
            added += 1
        }
        save(list)

        var updated = sub
        updated.count = parsed.rows.count
        updated.lastAt = Date().timeIntervalSince1970
        LiveTVSubscriptionStore.put(updated)
        return added
    }

    /// 远程配置里带的常驻订阅源：第一次见到就装进订阅列表，之后跟着作者那边每天变。
    /// 用户删过的源不会再装回来，免得删了又冒出来惹人烦。
    static func installBuiltinSubscriptions() {
        for item in LiveTVStore.config.subscriptions ?? [] {
            let key = "bi-\(item.id)"
            guard !LiveTVBuiltinSubStore.removed.contains(item.id) else { continue }
            guard !LiveTVBuiltinSubStore.installed.contains(item.id) else { continue }
            if LiveTVSubscriptionStore.all.contains(where: { $0.id == key }) {
                LiveTVBuiltinSubStore.markInstalled(item.id)
                continue
            }
            LiveTVSubscriptionStore.put(LiveTVSubscription(id: key, name: item.name, url: item.url, count: 0, lastAt: nil))
            LiveTVBuiltinSubStore.markInstalled(item.id)
        }
    }

    /// 进直播页时调一下：每个订阅源超过 6 小时没同步就自动同步一遍。
    /// force 给下拉刷新用，不管多久都重拉一遍。
    static func syncStaleSubscriptions(force: Bool = false) async {
        let now = Date().timeIntervalSince1970
        for sub in LiveTVSubscriptionStore.all {
            let age = now - (sub.lastAt ?? 0)
            if !force && age < staleAfter { continue }
            _ = await syncSubscription(id: sub.id)
        }
    }

    // MARK: 删

    static func remove(id: String) {
        save(channels.filter { $0.id != id })
    }

    static func removeSubscription(id: String) {
        let prefix = "sub-\(id)-"
        save(channels.filter { !$0.id.hasPrefix(prefix) })
        LiveTVSubscriptionStore.remove(id: id)
        // 删掉的是远程下发的常驻源，记一笔，下次拉配置别再给我塞回来
        if id.hasPrefix("bi-") {
            LiveTVBuiltinSubStore.markRemoved(String(id.dropFirst(3)))
        }
    }

    static func removeAll() {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: "beans.live.subscriptions.v1")
    }

    // MARK: 工具

    /// 不填名字时按地址末段起名，实在认不出来就叫「自定义台」
    static func defaultName(for url: String) -> String {
        guard let last = URL(string: url)?.lastPathComponent.split(separator: ".").first,
              !last.isEmpty, last.count <= 24
        else { return "自定义台" }
        return String(last)
    }

    static func fetchText(_ url: String) async -> String? {
        guard let link = URL(string: url) else { return nil }
        var request = URLRequest(url: link)
        request.timeoutInterval = 25
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    // MARK: 验源

    /// 这条地址的主清单能不能拉下来、像不像 HLS。
    /// 只查主清单，不碰分片——分片那一层太重，手机上跑不动还容易把源站惹毛，
    /// 真起播之后还有播放时的自动换源兜底。
    static func probePlaylist(_ url: String) async -> Bool {
        if let cached = LiveTVVerifyCache.cached(url) { return cached }
        guard let link = URL(string: url) else { return false }
        var request = URLRequest(url: link)
        request.timeoutInterval = 9
        request.setValue("AptvPlayer-UA", forHTTPHeaderField: "User-Agent")
        request.setValue("bytes=0-8191", forHTTPHeaderField: "Range")
        var ok = false
        if let (data, response) = try? await URLSession.shared.data(for: request) {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                let head = String(data: data.prefix(8192), encoding: .utf8) ?? ""
                // 主清单里必有 #EXTM3U；要是吐出来一坨二进制（裸 TS），那 AVPlayer 同样放不了
                ok = head.contains("#EXTM3U") || head.contains("#EXTINF")
            }
        }
        return ok
    }

    /// 并发验一批地址，一批 6 路，别把网络和源站一起打满。
    /// 验完统一写一次缓存，不是每条都去动一遍 UserDefaults。
    static func probeAll(_ urls: [String]) async -> [String: Bool] {
        var result: [String: Bool] = [:]
        let batch = 6
        var start = 0
        while start < urls.count {
            let chunk = Array(urls[start..<min(start + batch, urls.count)])
            let pairs = await withTaskGroup(of: (String, Bool).self) { group -> [(String, Bool)] in
                for url in chunk {
                    group.addTask {
                        let ok = await probePlaylist(url)
                        return (url, ok)
                    }
                }
                var out: [(String, Bool)] = []
                for await pair in group { out.append(pair) }
                return out
            }
            for (url, ok) in pairs { result[url] = ok }
            start += batch
        }
        LiveTVVerifyCache.write(result)
        return result
    }

    /// 解出来的一条台，连它要求的 UA / Referer 一起带上
    struct ParsedChannel {
        let name: String
        let group: String
        let stream: String
        let logo: String?
        let userAgent: String?
        let referer: String?
    }

    /// 解标准 m3u / m3u8 播放列表：`#EXTINF` 描述下一行那条地址。
    /// 注意 `http-user-agent="..."` 这种属性不能丢——有些源（APTV 那种）不带这个 UA 就回 404。
    private static func parsePlaylist(_ text: String) -> (rows: [ParsedChannel], skipped: Int) {
        var rows: [ParsedChannel] = []
        var skipped = 0
        var pendingTitle: String?
        var pendingGroup = "自定义"
        var pendingLogo: String?
        var pendingUA: String?
        var pendingReferer: String?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("#EXTINF") {
                // 名字在最后一个逗号后面，前面是 tvg-xxx="..." 那一串
                let afterColon = line.components(separatedBy: ":").dropFirst().joined(separator: ":")
                if let comma = afterColon.range(of: ",", options: .backwards) {
                    let title = afterColon[comma.upperBound...].trimmingCharacters(in: .whitespaces)
                    pendingTitle = title.isEmpty ? nil : title
                } else {
                    pendingTitle = nil
                }
                pendingGroup = attribute("group-title", in: line) ?? "自定义"
                pendingLogo = attribute("tvg-logo", in: line)
                pendingUA = attribute("http-user-agent", in: line)
                    ?? attribute("user-agent", in: line)
                pendingReferer = attribute("http-referrer", in: line)
                    ?? attribute("http-referer", in: line)
                    ?? attribute("referrer", in: line)
                continue
            }

            if line.hasPrefix("#") { continue }
            guard line.lowercased().hasPrefix("http") else {
                // rtp:// udp:// 这类组播地址，手机上播不了，记一笔跳过的数量
                skipped += 1
                pendingTitle = nil
                pendingLogo = nil
                pendingUA = nil
                pendingReferer = nil
                continue
            }

            // AVPlayer 只吃 HLS 和 MP4。udpxy 那种裸 TS（地址里带 /rtp/…）、
            // 直接甩个 .ts 文件、还有 /udp/ 这些，加进来也是点了报「源连不上」，
            // 与其让人一个个踩坑，不如现在就跳过
            let lower = line.lowercased()
            var path = lower
            if let mark = path.firstIndex(of: "?") { path = String(path[..<mark]) }
            if path.contains("/rtp/") || path.contains("/udp/") || path.hasSuffix(".ts") {
                skipped += 1
                pendingTitle = nil
                pendingLogo = nil
                pendingUA = nil
                pendingReferer = nil
                continue
            }

            rows.append(ParsedChannel(
                name: pendingTitle ?? defaultName(for: line),
                group: normalizeGroup(pendingGroup),
                stream: line,
                logo: pendingLogo,
                userAgent: pendingUA,
                referer: pendingReferer
            ))
            pendingTitle = nil
            pendingLogo = nil
            pendingUA = nil
            pendingReferer = nil
        }
        return (rows, skipped)
    }

    /// 各家清单的分组名五花八门，还带 emoji（🇨🇳 央视频道 / 📺 卫视频道…），
    /// 统一收成界面上的几个组，不然筛选栏会被撑成一长串。
    private static func normalizeGroup(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == "自定义" { return "自定义" }
        let text = trimmed.uppercased()
        if text.contains("央视") || text.contains("中央") || text.contains("CCTV") { return "中央台" }
        if text.contains("卫视") { return "卫视" }
        if text.contains("港澳") || text.contains("香港") || text.contains("澳門") || text.contains("澳门")
            || text.contains("台湾") || text.contains("台灣") { return "港澳台" }
        if text.contains("儿童") || text.contains("児童") || text.contains("少儿") || text.contains("动画") { return "儿童" }
        if text.contains("教育") { return "教育" }
        if text.contains("国际") { return "国际" }
        return "其他"
    }

    /// 这地址带了时效签名吗？带了的话过些天就失效，当备用线路，别抢在主源前面。
    static func hasExpiringSignature(_ url: String) -> Bool {
        let lower = url.lowercased()
        for key in ["txsecret", "txtime", "auth_key", "authkey", "wssecret", "playauth", "expires=", "expire="] where lower.contains(key) {
            return true
        }
        return false
    }

    private static func attribute(_ key: String, in line: String) -> String? {
        guard let range = line.range(of: key + "=\"") else { return nil }
        let rest = line[range.upperBound...]
        guard let close = rest.firstIndex(of: "\"") else { return nil }
        let value = rest[..<close].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// 稳定的小 hash：Swift 自带的 hashValue 每次启动都不一样，台的 id 靠这个才不会乱跳
    private static func shortHash(_ text: String) -> String {
        var value: UInt32 = 5381
        for scalar in text.unicodeScalars {
            value = (value &* 33) &+ UInt32(scalar.value & 0xFFFF)
        }
        return String(format: "%08x", value)
    }
}

// MARK: - 读取

enum LiveTVStore {
    /// 优先用远程配置，没有就用内置那 18 个
    static var config: LiveTVConfig {
        RadioCatalogStore.liveTVConfig ?? LiveTVConfig(
            version: nil,
            updatedAt: nil,
            channels: nil,
            epg: LiveTVBuiltin.epgTemplate,
            timezone: nil,
            epgRefresh: nil
        )
    }

    /// 订阅源只收这几个分组；远程没配就全收
    static var keepGroups: Set<String> {
        Set(config.keepGroups ?? [])
    }

    static var channels: [TVChannel] {
        let list = config.channels ?? []
        let remote = list.isEmpty ? LiveTVBuiltin.channels : list
        // 自己填的台接在后面，远程怎么改都动不到它；合并一遍，同一个台只留一条
        let all = merged(remote + LiveTVUserStore.channels)
        let allowed = keepGroups
        guard !allowed.isEmpty else { return all }
        // 白名单在这里统一兜一遍：内置配置、自己加的台、订阅源同步下来的台，
        // 只要不在 keepGroups 里就不进列表。只在同步那一步拦是不够的——
        // 之前同步过的台还躺在本地缓存里，光改远程配置它们在列表里照样在。
        return all.filter { allowed.contains($0.group ?? "其他") }
    }

    /// 同一个台只留一条：按台名归一后归并，多出来的地址收进 backup 当兜底。
    /// 远程里同一个频道写好几条（央视官方一条、别的源一条）也不会在列表里显示两行。
    static func merged(_ all: [TVChannel]) -> [TVChannel] {
        var order: [String] = []
        var buckets: [String: [TVChannel]] = [:]
        for channel in all {
            let key = channelKey(channel.name)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(channel)
        }
        return order.compactMap { key -> TVChannel? in
            guard let group = buckets[key], var master = group.first else { return nil }
            var backups = master.backup ?? []
            for other in group.dropFirst() where !other.stream.isEmpty {
                if other.stream == master.stream { continue }
                let source = LiveSource(stream: other.stream,
                                        referer: other.referer,
                                        userAgent: other.userAgent)
                if !backups.contains(where: { $0.stream == source.stream }) {
                    backups.append(source)
                }
            }
            master.backup = backups.isEmpty ? nil : backups
            return master
        }
    }

    /// 台名归一：CCTV1 / CCTV-1 综合 / CCTV-5+ 体育赛事 都要认成同一个
    static func channelKey(_ name: String) -> String {
        var text = name.uppercased()
        text = text.replacingOccurrences(of: " ", with: "")
        text = text.replacingOccurrences(of: "-", with: "")
        text = text.replacingOccurrences(of: "·", with: "")
        if text.contains("CCTV") {
            let digits = text.compactMap { $0.isNumber ? $0 : nil }
            if !digits.isEmpty {
                let plus = text.contains("+") || text.contains("PLUS")
                return "CCTV" + String(digits) + (plus ? "PLUS" : "")
            }
        }
        return text
    }

    /// 按分组排好序，列表里照这个顺序摆
    static var groupedChannels: [(group: String, channels: [TVChannel])] {
        let order = ["中央台", "卫视", "地方台", "自定义"]
        let map = Dictionary(grouping: channels) { $0.group ?? "其他" }
        return map.keys
            .sorted { a, b in
                let ia = order.firstIndex(of: a) ?? order.count
                let ib = order.firstIndex(of: b) ?? order.count
                if ia != ib { return ia < ib }
                return a < b
            }
            .map { ($0, map[$0] ?? []) }
    }

    static var refreshInterval: Int { config.epgRefresh ?? 60 }

    /// 节目单接口，{code} / {date} 两个占位
    static var epgTemplate: String { config.epg ?? LiveTVBuiltin.epgTemplate }

    // MARK: 节目单

    /// 拉某个台某天的节目单。date 传当天就是「今天」，传前一天就是「昨天」。
    static func programs(code: String, date: Date = Date()) async -> [TVProgramSlot] {
        guard !code.isEmpty else { return [] }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: config.timezone ?? "Asia/Shanghai")
            ?? TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyyMMdd"
        let day = formatter.string(from: date)

        var text = epgTemplate
            .replacingOccurrences(of: "{code}", with: code)
            .replacingOccurrences(of: "{date}", with: day)
        if !text.contains("serviceId=") {
            text += text.contains("?") ? "&serviceId=tvcctv&t=json" : "?serviceId=tvcctv&t=json"
        }
        guard let url = URL(string: text) else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("https://tv.cctv.com/", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let channelNode = payload[code] as? [String: Any],
              let rows = channelNode["list"] as? [[String: Any]]
        else { return [] }

        let clockFormatter = DateFormatter()
        clockFormatter.locale = Locale(identifier: "zh_CN")
        clockFormatter.timeZone = formatter.timeZone
        clockFormatter.dateFormat = "HH:mm"

        let now = Date()
        return rows.compactMap { row in
            guard let title = row["title"] as? String, !title.isEmpty else { return nil }
            let start = (row["startTime"] as? Double).map { Date(timeIntervalSince1970: $0) }
                ?? (row["startTime"] as? Int).map { Date(timeIntervalSince1970: Double($0)) }
            let end = (row["endTime"] as? Double).map { Date(timeIntervalSince1970: $0) }
                ?? (row["endTime"] as? Int).map { Date(timeIntervalSince1970: Double($0)) }
            let onAir = (start != nil && end != nil) ? (now >= start! && now < end!) : false
            return TVProgramSlot(
                id: "\(code)-\(row["startTime"] ?? title)",
                title: title,
                startTime: start,
                endTime: end,
                startText: start.map { clockFormatter.string(from: $0) } ?? (row["showTime"] as? String ?? ""),
                endText: end.map { clockFormatter.string(from: $0) } ?? "",
                isOnAir: onAir
            )
        }
    }

    /// 只取「现在正在播」的那条标题，列表卡片用
    static func nowPlaying(code: String) async -> String? {
        let list = await programs(code: code)
        if let current = list.first(where: { $0.isOnAir }) { return current.title }
        return nil
    }

    /// 播放页用：央视走 CNTV 接口更准，没有 code 的（卫视、地方台）退回第三方整份 XMLTV
    static func programsFor(name: String, code: String) async -> [TVProgramSlot] {
        if !code.isEmpty {
            let list = await programs(code: code)
            if !list.isEmpty { return list }
        }
        return await LiveTVXMLTV.slots(name: name)
    }
}
