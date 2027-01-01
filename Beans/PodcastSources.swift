import Foundation
import CryptoKit

// MARK: - 多源播客
//
// 三个来源：
// 1. 网易云播客（djradio）——搜索、节目列表、音频都是公开接口，不用登录、不用签名；
// 2. 蜻蜓FM——搜索和音频要算签名，密钥放在远程配置里，官方改了改配置就行；
// 3. 苹果播客 / 喜马拉雅 RSS——沿用 PodcastService 那套解析。
//
// 所有地址都从 RadioCatalogStore 的远程配置读，内置只作兜底，避免"改一次地址就要重构"。

enum PodcastSources {

    // MARK: 配置

    /// 远程配置优先，缺字段用内置补，两边都没有就不启用
    static var configs: PodcastSourceConfigs {
        let remote = RadioCatalogStore.current.podcastSources
        var merged = PodcastSourceConfigs.builtin
        merged.netease = merge(PodcastSourceConfigs.builtin.netease, remote?.netease)
        merged.qingting = merge(PodcastSourceConfigs.builtin.qingting, remote?.qingting)
        merged.apple = merge(PodcastSourceConfigs.builtin.apple, remote?.apple)
        merged.kugou = merge(PodcastSourceConfigs.builtin.kugou, remote?.kugou)
        merged.cctv = merge(PodcastSourceConfigs.builtin.cctv, remote?.cctv)
        if let top = remote?.appleTop, !top.isEmpty {
            merged.appleTop = top
        }
        return merged
    }

    private static func merge(_ base: PodcastSourceConfig?, _ remote: PodcastSourceConfig?) -> PodcastSourceConfig? {
        guard let remote else { return base }
        guard let base else { return remote }
        return PodcastSourceConfig(
            enabled: remote.enabled ?? base.enabled,
            search: (remote.search?.isEmpty == false) ? remote.search : base.search,
            programs: (remote.programs?.isEmpty == false) ? remote.programs : base.programs,
            audio: (remote.audio?.isEmpty == false) ? remote.audio : base.audio,
            channel: (remote.channel?.isEmpty == false) ? remote.channel : base.channel,
            signKey: (remote.signKey?.isEmpty == false) ? remote.signKey : base.signKey
        )
    }

    /// 播客抓取参数（翻页上限、空页阈值、每页条数），远程改
    static var limits: PodcastLimits { RadioCatalogStore.current.podcastLimits ?? PodcastLimits() }

    /// 央视听音的固定节目单，全在远程配置里，改配置就能换节目，不用发版
    static var cctvShows: [PodcastPick] { RadioCatalogStore.current.podcastCTVShows ?? [] }

    /// 实测被源站整体挡掉的域名（远程配置可改，不用发版）。
    /// 现在已知的：feed.xyzfm.space（小宇宙托管）——对客户端一律 302 到一个 403 网页，
    /// 74 次请求 0 次拿到节目单，所以干脆不展示，省得点进去空。
    static var blockedHosts: [String] {
        let builtin = ["feed.xyzfm.space"]
        guard let remote = RadioCatalogStore.current.podcastBlockedHosts else { return builtin }
        return remote.isEmpty ? builtin : remote
    }

    /// 这个地址是不是在被挡域名里
    static func isBlocked(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        return blockedHosts.contains { item in
            let rule = item.lowercased()
            return host == rule || host.hasSuffix("." + rule)
        }
    }

    private static var isNeteaseOn: Bool { configs.netease?.enabled ?? true }
    private static var isQingtingOn: Bool { configs.qingting?.enabled ?? false }
    private static var isAppleOn: Bool { configs.apple?.enabled ?? true }
    private static var isKugouOn: Bool { configs.kugou?.enabled ?? true }

    /// 普通浏览器 UA，网易云和蜻蜓都吃这套
    private static let browserUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    // MARK: 搜索（三源并发，结果混排）

    static func search(_ keyword: String, limit: Int = 30) async -> [PodcastPick] {
        let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return [] }

        // 只有网易云爱抽风，抽了就歇三小时；蜻蜓和酷狗一直挺稳，照常搜
        let neteaseOK = isNeteaseOn && !PodcastSourceBreaker.isDown("netease")
        let qingtingOK = isQingtingOn
        let kugouOK = isKugouOn
        let parts = await withTaskGroup(of: [PodcastPick].self) { group -> [PodcastPick] in
            if neteaseOK {
                group.addTask { await neteaseSearch(word, limit: limit) }
            }
            if qingtingOK {
                group.addTask { await qingtingSearch(word, limit: limit) }
            }
            if isAppleOn {
                group.addTask { await PodcastService.search(word, limit: limit) }
            }
            if kugouOK {
                group.addTask { await kugouSearch(word, limit: limit) }
            }
            var all: [PodcastPick] = []
            for await part in group { all.append(contentsOf: part) }
            return all
        }

        // 去重，同一个 id 只留一个；被源站整体挡掉的域名直接不要
        var seen = Set<String>()
        var merged: [PodcastPick] = []
        for pick in parts where !seen.contains(pick.id) {
            if !pick.feed.isEmpty, isBlocked(pick.feed) { continue }
            seen.insert(pick.id)
            merged.append(pick)
        }
        // 这里不再逐个去探「能不能播」：一台一次请求，几十台并发会被源站限流，
        // 限流时返回空会被误判成「播不了」，整批节目就凭空消失了。
        // 能不能播留给点开节目单时判断（那时候拿到的 saleStatus / fee 才是准的）。
        return merged
    }

    /// 按分类的搜索词取内容：几个词各搜一批，按词序排好
    static func search(queries: [String], limit: Int = 30) async -> [PodcastPick] {
        let words = queries
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }

        let grouped = await withTaskGroup(of: (String, [PodcastPick]).self) { group -> [(String, [PodcastPick])] in
            for word in words {
                group.addTask { (word, await search(word, limit: limit)) }
            }
            var rows: [(String, [PodcastPick])] = []
            for await row in group { rows.append(row) }
            return rows
        }

        var seen = Set<String>()
        var result: [PodcastPick] = []
        for word in words {
            guard let hit = grouped.first(where: { $0.0 == word }) else { continue }
            for pick in hit.1 where !seen.contains(pick.id) {
                seen.insert(pick.id)
                result.append(pick)
            }
        }
        return result
    }

    // MARK: 会话缓存（同一次进电台里不再重复请求）

    private static let memoLock = NSLock()
    private static var categoryMemo: [String: [PodcastPick]] = [:]
    private static var showMemo: [String: PodcastShowDetail] = [:]

    /// 彻底退出电台时清掉，下次进来重新拉
    static func clearSessionCaches() {
        memoLock.lock()
        categoryMemo.removeAll()
        showMemo.removeAll()
        memoLock.unlock()
    }

    /// 分类页：同一个分类只拉一次，返回上一层再进来直接用上次的
    static func searchOnce(key: String, queries: [String], limit: Int = 30) async -> [PodcastPick] {
        memoLock.lock()
        let hit = categoryMemo[key]
        memoLock.unlock()
        if let hit, !hit.isEmpty { return hit }

        let raw = await search(queries: queries, limit: limit)
        // 已知空的源不进列表：零请求，纯本地判断
        let list = raw.filter { !PodcastSourceHealth.shared.isHidden($0) }
        if !list.isEmpty {
            memoLock.lock()
            categoryMemo[key] = list
            memoLock.unlock()
        }
        return list
    }

    /// 节目单：拿到过的就先给出去，不再进去就重新拉一遍
    static func cachedDetail(for pick: PodcastPick) -> PodcastShowDetail? {
        memoLock.lock()
        defer { memoLock.unlock() }
        return showMemo[pick.id + "#full"] ?? showMemo[pick.id + "#1"]
    }

    /// 手动刷新拉到新的一批后写回缓存，省得下回进来又空
    static func remember(_ detail: PodcastShowDetail, for pick: PodcastPick) {
        memoLock.lock()
        showMemo[pick.id + "#full"] = detail
        showMemo[pick.id + "#1"] = PodcastShowDetail(title: detail.title, cover: detail.cover,
                                                     episodes: Array(detail.episodes.prefix(100)),
                                                     complete: detail.complete)
        memoLock.unlock()
    }

    /// 用户点了节目单里的「刷新」：把这个台的缓存丢掉，下次重新问源站
    static func forget(_ pick: PodcastPick) {
        memoLock.lock()
        showMemo[pick.id + "#full"] = nil
        showMemo[pick.id + "#1"] = nil
        memoLock.unlock()
    }

    static func episodesOnce(for pick: PodcastPick, maxPages: Int = 6) async -> PodcastShowDetail? {
        let fullKey = pick.id + "#full"
        let headKey = pick.id + "#1"
        memoLock.lock()
        // 全量已经拿过：要第一页就截给它，别再多打一次源站
        if let full = showMemo[fullKey] {
            // 要第一页：直接截给它；要全部但它其实只有第一页，就继续往下拉
            if maxPages <= 1 {
                memoLock.unlock()
                return PodcastShowDetail(title: full.title, cover: full.cover,
                                         episodes: Array(full.episodes.prefix(100)),
                                         complete: full.complete)
            }
            if full.complete {
                memoLock.unlock()
                return full
            }
        }
        if maxPages <= 1, let head = showMemo[headKey] {
            memoLock.unlock()
            return head
        }
        memoLock.unlock()

        let detail = await episodes(for: pick, maxPages: maxPages)
        if let detail, !detail.episodes.isEmpty {
            memoLock.lock()
            showMemo[fullKey] = detail
            showMemo[headKey] = PodcastShowDetail(title: detail.title, cover: detail.cover,
                                                  episodes: Array(detail.episodes.prefix(100)),
                                                  complete: detail.complete)
            memoLock.unlock()
        }
        return detail
    }

    // MARK: 节目列表

    static func episodes(for pick: PodcastPick, maxPages: Int = 6, logging: Bool = true) async -> PodcastShowDetail? {
        let source = pick.source ?? "rss"
        let detail: PodcastShowDetail?
        var blocked = false
        switch source {
        case "netease":
            detail = await neteaseEpisodes(pick, maxPages: maxPages)
        case "qingting":
            detail = await qingtingEpisodes(pick)
        case "kugou":
            detail = await kugouEpisodes(pick)
        case "cctv":
            detail = await cctvEpisodes(pick)
        default:
            let result = await PodcastService.loadWithStatus(feed: pick.feed)
            detail = result.detail
            blocked = result.blocked
        }
        // 探到的结论落盘：空的 / 被源站挡住的，以后不再挂在列表里让人点进去看空白；
        // 单纯网络失败不算数（那只是这一次没连上）
        if let detail {
            PodcastSourceHealth.shared.mark(pick,
                                            state: detail.episodes.isEmpty ? .empty : .ok,
                                            episodes: detail.episodes.count)
        } else {
            PodcastSourceHealth.shared.mark(pick,
                                            state: blocked ? .unavailable : .failed,
                                            episodes: 0)
        }
        // 真的失败了才记一笔，方便用户反馈时能说清是哪一台、哪个源
        if detail == nil, logging {
            BeansDiagnostics.shared.record(
                "podcast 拉取失败 source=\(source) id=\(pick.id) name=\(pick.name) feed=\(pick.feed)",
                level: .warn
            )
        }
        return detail
    }

    // MARK: 能不能播（列表阶段就把播不了的挡掉）

    /// 只留下真能播的：网易云看是不是要 VIP，蜻蜓看是不是免费，
    /// RSS / 酷狗这类真去拉一次节目单，一集都拉不到的直接剔掉——
    /// 以前这类一律放行，列表里混着一堆空专辑，点进去才发现什么都没有。
    ///
    /// 探测就是真拉，拉到的详情会顺手进缓存，点进去直接秒开，不算白跑。
    /// 并发压在 6 路，别把源站惹毛；探不到（超时/网络错）一律保留，宁可多留也不误删。
    static func filterPlayable(_ picks: [PodcastPick]) async -> [PodcastPick] {
        guard !picks.isEmpty else { return picks }

        var keep = [Bool](repeating: true, count: picks.count)
        let batchSize = 6
        var start = 0
        while start < picks.count {
            let end = min(start + batchSize, picks.count)
            let range = Array(start..<end)
            let verdicts = await withTaskGroup(of: (Int, Bool?).self) { group -> [(Int, Bool?)] in
                for index in range {
                    let pick = picks[index]
                    group.addTask { (index, await probePlayable(pick)) }
                }
                var rows: [(Int, Bool?)] = []
                for await row in group { rows.append(row) }
                return rows
            }
            for (index, ok) in verdicts where ok == false {
                keep[index] = false
            }
            start = end
        }
        return zip(picks, keep).compactMap { $0.1 ? $0.0 : nil }
    }

    /// 一次体检的结果：能不能播 + 真拉到多少集 + 最新一期日期
    struct ProbeOutcome {
        let pick: PodcastPick
        /// true 有节目 / false 确认空 / nil 这次没探到（网络问题，不算空）
        let playable: Bool?
        let count: Int
        let latest: String?
    }

    /// 增量体检：只查「还没结论」或「结论过期」的源，一次最多十几条，并发压到 3。
    /// 返回这一轮的结果，调用方按 playable == false 把空源从列表里拿掉，
    /// 按 count/latest 把格子上的副标题换成真实拉到的数字（写死的只有源地址，内容以拉取为准）。
    static func verifyFresh(_ picks: [PodcastPick],
                            limit: Int = PodcastSourceHealth.freshCheckLimit) async -> [ProbeOutcome] {
        let todo = Array(picks.filter { PodcastSourceHealth.shared.needsCheck($0) }.prefix(limit))
        guard !todo.isEmpty else { return [] }

        var outcomes: [ProbeOutcome] = []
        let batchSize = 3
        var start = 0
        while start < todo.count {
            let end = min(start + batchSize, todo.count)
            let range = Array(start..<end)
            let rows = await withTaskGroup(of: (Int, Bool?, Int, String?).self) { group -> [(Int, Bool?, Int, String?)] in
                for index in range {
                    let pick = todo[index]
                    group.addTask { await probeDetail(pick, index: index) }
                }
                var out: [(Int, Bool?, Int, String?)] = []
                for await row in group { out.append(row) }
                return out
            }
            for (index, verdict, count, latest) in rows {
                let pick = todo[index]
                if verdict == false, !PodcastSourceHealth.shared.isUnavailable(pick) {
                    // 已经标成「源站挡了」的别再改成「空」，两种提示不一样
                    PodcastSourceHealth.shared.mark(pick, state: .empty, episodes: 0)
                }
                outcomes.append(ProbeOutcome(pick: pick, playable: verdict, count: count, latest: latest))
            }
            start = end
        }
        return outcomes
    }

    /// 探一个源：能播与否 + 第一页的集数 + 最新日期。
    /// 「有节目」还要「第一集真能取到」才算数——有的源节目单在、音频地址全 404，
    /// 点进去看着有一堆，点了每一个都放不出来。
    private static func probeDetail(_ pick: PodcastPick, index: Int) async -> (Int, Bool?, Int, String?) {
        let source = pick.source ?? "rss"
        if source == "netease" { return (index, await neteasePlayable(pick), 0, nil) }
        if source == "qingting" { return (index, await qingtingPlayable(pick), 0, nil) }

        guard let detail = await episodes(for: pick, maxPages: 1, logging: false) else {
            return (index, nil, 0, nil)
        }
        guard !detail.episodes.isEmpty else { return (index, false, 0, nil) }

        let latest = detail.episodes.compactMap { $0.dateText.isEmpty ? nil : $0.dateText }.first
        // 第一集抽查一下：音频真取不到的直接算这档不可用
        if let first = detail.episodes.first, first.audioURL.hasPrefix("http") {
            if !(await audioReachable(first.audioURL)) {
                PodcastSourceHealth.shared.mark(pick, state: .unavailable, episodes: detail.episodes.count)
                return (index, false, detail.episodes.count, latest)
            }
        }
        return (index, true, detail.episodes.count, latest)
    }

    /// 音频地址能不能取到：只要不是明确的 403/404/410 就算能（5xx、超时是源站偶发限流，别误杀）
    private static func audioReachable(_ urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return true }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("bytes=0-2048", forHTTPHeaderField: "Range")
        request.setValue(PodcastService.playerUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse
        else { return true }
        switch http.statusCode {
        case 403, 404, 410: return false
        default: return true
        }
    }

    /// true 有可播节目 / false 一集都拿不到 / nil 没探到（保留，不当成空）
    private static func probePlayable(_ pick: PodcastPick) async -> Bool? {
        switch pick.source ?? "rss" {
        case "netease":
            return await neteasePlayable(pick)
        case "qingting":
            return await qingtingPlayable(pick)
        default:
            guard let detail = await episodes(for: pick, maxPages: 1, logging: false) else { return nil }
            return !detail.episodes.isEmpty
        }
    }

    /// true 能播 / false 播不了 / nil 没探到
    private static func neteasePlayable(_ pick: PodcastPick) async -> Bool? {
        guard let tpl = configs.netease?.programs,
              let rid = pick.refId, !rid.isEmpty
        else { return nil }
        let url = tpl
            .replacingOccurrences(of: "limit=100", with: "limit=1")
            .replacingOccurrences(of: "{offset}", with: "0")
            .replacingOccurrences(of: "{id}", with: rid)
        for _ in 0..<2 {
            guard let data = await httpGet(url, referer: "https://music.163.com/"),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["programs"] as? [[String: Any]]
            else { continue }
            guard let first = rows.first else { return false }
            guard let song = first["mainSong"] as? [String: Any],
                  let sid = intValue(song["id"]), sid > 0
            else { return false }
            // 网易云 fee：0 和 8 是免费的，1 是会员，4 是付费专辑
            let fee = intValue(song["fee"]) ?? 0
            return fee == 0 || fee == 8
        }
        return nil
    }

    private static func qingtingPlayable(_ pick: PodcastPick) async -> Bool? {
        guard let cid = pick.refId, !cid.isEmpty,
              let cfg = configs.qingting,
              let channelTpl = cfg.channel,
              let programsTpl = cfg.programs
        else { return nil }
        let channelURL = channelTpl.replacingOccurrences(of: "{id}", with: cid)
        guard let channelData = await httpGet(channelURL, referer: "https://m.qtfm.cn/"),
              let channelRoot = try? JSONSerialization.jsonObject(with: channelData) as? [String: Any],
              let channel = channelRoot["channel"] as? [String: Any],
              let version = channel["v"] as? String
        else { return nil }
        let listURL = programsTpl
            .replacingOccurrences(of: "{id}", with: cid)
            .replacingOccurrences(of: "{version}", with: version)
        guard let listData = await httpGet(listURL, referer: "https://m.qtfm.cn/"),
              let listRoot = try? JSONSerialization.jsonObject(with: listData) as? [String: Any],
              let rows = listRoot["programs"] as? [[String: Any]]
        else { return nil }
        guard let first = rows.first else { return false }
        return (first["saleStatus"] as? String) == "free"
    }

    // MARK: - 网易云

    private static func neteaseSearch(_ keyword: String, limit: Int) async -> [PodcastPick] {
        guard let base = configs.netease?.search,
              let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return [] }

        // 这个接口会偶发返回空（限流），空一次就等半秒再要一遍
        var radios: [[String: Any]] = []
        for attempt in 0..<3 {
            if let data = await httpGet(base + encoded, referer: "https://music.163.com/"),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let result = root["result"] as? [String: Any],
               let rows = result["djRadios"] as? [[String: Any]], !rows.isEmpty {
                radios = rows
                break
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        if radios.isEmpty {
            PodcastSourceBreaker.markDown("netease")
        } else {
            PodcastSourceBreaker.markAlive("netease")
        }
        var picks: [PodcastPick] = []
        for row in radios {
            guard let rid = intValue(row["id"]),
                  let name = row["name"] as? String, !name.isEmpty
            else { continue }
            // radioFeeType 非 0 是付费电台，跳过
            if let fee = intValue(row["radioFeeType"]), fee != 0 { continue }
            if let off = row["underShelf"] as? Bool, off { continue }

            let count = intValue(row["programCount"]) ?? 0
            let host = (row["dj"] as? [String: Any])?["nickname"] as? String
            var note = count > 0 ? "\(count) 集" : ""
            if let host, !host.isEmpty { note += note.isEmpty ? host : " · \(host)" }

            picks.append(PodcastPick(
                id: "ne-\(rid)",
                name: name,
                feed: "",
                cover: row["picUrl"] as? String,
                note: note.isEmpty ? nil : note,
                source: "netease",
                refId: "\(rid)",
                episodeCount: count > 0 ? count : nil
            ))
            if picks.count >= limit { break }
        }
        return picks
    }

    private static func neteaseEpisodes(_ pick: PodcastPick, maxPages: Int = 6) async -> PodcastShowDetail? {
        guard let tpl = configs.netease?.programs,
              let rid = pick.refId ?? pick.id.split(separator: "-").last.map(String.init),
              !rid.isEmpty
        else { return nil }

        let audioTpl = configs.netease?.audio
            ?? "https://music.163.com/song/media/outer/url?id={song}.mp3"

        var episodes: [PodcastEpisode] = []
        var offset = 0
        var gotAnyPage = false
        var complete = false
        // 一次最多 100 条，默认最多翻 6 页（600 集），够用也不至于等太久
        for _ in 0..<maxPages {
            let url = tpl
                .replacingOccurrences(of: "{offset}", with: "\(offset)")
                .replacingOccurrences(of: "{id}", with: rid)

            // 这一页最多要三次，间隔按 2 秒、4 秒往上等。
            // 以前是 300/600 毫秒就重试，网易云那种 -462 限流根本来不及缓过来，
            // 等于白打三枪然后判死，节目单就变空。真到头时接口给的是空数组，
            // 那种情况不重试，直接把循环收掉。
            var pageRows: [[String: Any]]?
            for attempt in 0..<3 {
                guard let data = await httpGet(url, referer: "https://music.163.com/"),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (intValue(root["code"]) ?? 200) == 200
                else {
                    if attempt < 2 {
                        try? await Task.sleep(nanoseconds: UInt64(2_000_000_000) * UInt64(attempt + 1))
                    }
                    continue
                }
                pageRows = (root["programs"] as? [[String: Any]]) ?? []
                break
            }
            guard let rows = pageRows else { break }
            // 只要源站正常回过话就算拿到了；0 集是这台本身没节目，不是网络失败
            gotAnyPage = true
            if rows.isEmpty { complete = true; break }

            for row in rows {
                let songInfo = row["mainSong"] as? [String: Any]
                guard let pid = intValue(row["id"]),
                      let song = songInfo.flatMap({ intValue($0["id"]) })
                else { continue }
                // 会员和付费单集拿不到地址，直接不列出来
                let songFee = songInfo.flatMap { intValue($0["fee"]) } ?? 0
                if songFee != 0 && songFee != 8 { continue }
                let title = (row["name"] as? String) ?? "第 \(pid) 集"
                let audio = audioTpl.replacingOccurrences(of: "{song}", with: "\(song)")
                    .replacingOccurrences(of: "{id}", with: "\(pid)")
                let ms = intValue(row["duration"]) ?? 0
                let stamp = intValue(row["createTime"]) ?? 0
                episodes.append(PodcastEpisode(
                    id: "ne-\(pid)",
                    title: title,
                    audioURL: audio,
                    dateText: dateText(fromMS: stamp),
                    duration: ms / 1000,
                    cover: (row["coverUrl"] as? String) ?? (pick.cover ?? ""),
                    serial: intValue(row["serialNum"]) ?? 0
                ))
            }
            offset += rows.count
            if rows.count < 100 { complete = true; break }
            // 别把接口打太急
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        // 一页都没拿到 = 这次彻底没拿到（网络或限流），交给界面提示重试；
        // 拿到过页但一条免费集都没有 = 这台的节目全是要会员的。
        guard gotAnyPage else { return nil }
        // 外面标着总集数、实录也够数了，就当拉全了
        if let total = pick.episodeCount, episodes.count >= total { complete = true }
        return PodcastShowDetail(title: pick.name, cover: pick.cover ?? "", episodes: episodes, complete: complete)
    }

    // MARK: - 蜻蜓

    private static func qingtingSearch(_ keyword: String, limit: Int) async -> [PodcastPick] {
        guard let base = configs.qingting?.search,
              let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let data = await httpGet(base + encoded, referer: "https://m.qtfm.cn/"),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let channels = root["channels"] as? [String: Any],
              let rows = channels["data"] as? [[String: Any]]
        else { return [] }

        var picks: [PodcastPick] = []
        for row in rows {
            guard let cid = intValue(row["id"]),
                  let title = row["title"] as? String, !title.isEmpty
            else { continue }
            let count = intValue(row["program_count"]) ?? 0
            let host = row["podcaster"] as? String
            var note = count > 0 ? "\(count) 集" : ""
            if let host, !host.isEmpty { note += note.isEmpty ? host : " · \(host)" }

            picks.append(PodcastPick(
                id: "qt-\(cid)",
                name: title,
                feed: "",
                cover: row["cover"] as? String,
                note: note.isEmpty ? nil : note,
                source: "qingting",
                refId: "\(cid)",
                episodeCount: count > 0 ? count : nil
            ))
            if picks.count >= limit { break }
        }
        return picks
    }

    /// 某一集蜻蜓节目的真实音频地址：服务端现签，带时间戳，能用一段时间
    static func qingtingAudioURL(cid: String, pid: String) async -> String? {
        let url = "https://webapi.qtfm.cn/api/mobile/channels/\(cid)/programs/\(pid)"
        for _ in 0..<2 {
            guard let data = await httpGet(url, referer: "https://m.qtfm.cn/"),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let info = root["programInfo"] as? [String: Any],
                  let audio = info["audioUrl"] as? String, !audio.isEmpty
            else {
                try? await Task.sleep(nanoseconds: 200_000_000)
                continue
            }
            return audio
        }
        return nil
    }

    private static func qingtingEpisodes(_ pick: PodcastPick) async -> PodcastShowDetail? {
        guard let cid = pick.refId ?? pick.id.split(separator: "-").last.map(String.init),
              let cfg = configs.qingting,
              let channelTpl = cfg.channel,
              let programsTpl = cfg.programs
        else { return nil }

        // 先拿频道的 version，节目列表接口要带
        let channelURL = channelTpl.replacingOccurrences(of: "{id}", with: cid)
        guard let channelData = await httpGet(channelURL, referer: "https://m.qtfm.cn/"),
              let channelRoot = try? JSONSerialization.jsonObject(with: channelData) as? [String: Any],
              let channel = channelRoot["channel"] as? [String: Any],
              let version = channel["v"] as? String
        else { return nil }

        let listURL = programsTpl
            .replacingOccurrences(of: "{id}", with: cid)
            .replacingOccurrences(of: "{version}", with: version)
        guard let listData = await httpGet(listURL, referer: "https://m.qtfm.cn/"),
              let listRoot = try? JSONSerialization.jsonObject(with: listData) as? [String: Any],
              let rows = listRoot["programs"] as? [[String: Any]], !rows.isEmpty
        else { return nil }

        let cover = (channel["cover"] as? String) ?? (pick.cover ?? "")

        var episodes: [PodcastEpisode] = []
        for row in rows {
            guard let pid = intValue(row["programId"]) else { continue }
            // 付费集跳过，只收免费的
            if let status = row["saleStatus"] as? String, status != "free" { continue }
            // 蜻蜓的音频地址是服务端每次现签的（带时间戳，挂着会过期），
            // 所以这里只记一个占位，点开那一集时再去要真实地址
            let audio = "qtapi://\(cid)/\(pid)"
            episodes.append(PodcastEpisode(
                id: "qt-\(pid)",
                title: (row["title"] as? String) ?? "第 \(pid) 集",
                audioURL: audio,
                dateText: "",
                duration: intValue(row["duration"]) ?? 0,
                cover: cover,
                serial: intValue(row["sort"]) ?? (episodes.count + 1)
            ))
        }

        guard !episodes.isEmpty else { return nil }
        return PodcastShowDetail(title: pick.name, cover: cover, episodes: episodes, complete: true)
    }

    // MARK: - 酷狗听书（有声书 / 评书）

    /// 酷狗只收有声书（category 2）和免费专辑（privilege 0）
    private static func kugouSearch(_ keyword: String, limit: Int) async -> [PodcastPick] {
        guard let cfg = configs.kugou, cfg.enabled ?? true, let tpl = cfg.search else { return [] }
        guard let word = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        else { return [] }

        var urlString = tpl
        if !urlString.contains("keyword=") {
            urlString += urlString.contains("?") ? "&" : "?"
            urlString += "keyword=\(word)&page=1&pagesize=\(limit)"
        }

        guard let data = await httpGet(urlString, referer: "https://m.kugou.com/ts/"),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let rows = payload["info"] as? [[String: Any]]
        else { return [] }

        var out: [PodcastPick] = []
        for row in rows {
            // category 2 才是有声书，1 是音乐专辑
            guard intValue(row["category"]) == 2 else { continue }
            // privilege 0 免费，10 付费
            if let pv = intValue(row["privilege"]), pv != 0 { continue }
            guard let albumId = intValue(row["albumid"]) else { continue }
            let name = (row["albumname"] as? String) ?? ""
            guard !name.isEmpty else { continue }
            let singer = (row["singername"] as? String) ?? ""
            let cover = (row["imgurl"] as? String)?
                .replacingOccurrences(of: "{size}", with: "400") ?? ""
            out.append(PodcastPick(
                id: "kg-\(albumId)",
                name: name,
                feed: "https://m.kugou.com/ts/album/\(albumId)/",
                cover: cover,
                note: singer,
                source: "kugou",
                refId: "\(albumId)",
                episodeCount: intValue(row["songcount"])
            ))
        }
        return out
    }

    private static func kugouEpisodes(_ pick: PodcastPick) async -> PodcastShowDetail? {
        guard let cfg = configs.kugou, let tpl = cfg.programs else { return nil }
        let albumId = pick.refId ?? pick.id.replacingOccurrences(of: "kg-", with: "")
        let cover = pick.cover ?? ""

        var all: [PodcastEpisode] = []
        // 一本有声书动辄上百集，分页拉，最多 10 页。
        // 后面几页经常整页都是付费集，白跑一趟；连续两页一点免费都捞不到就收手。
        let lim = limits
        var emptyStreak = 0
        for page in 1...lim.maxPages {
            var urlString = tpl.replacingOccurrences(of: "{id}", with: albumId)
            if urlString.contains("{page}") || urlString.contains("pagesize=") {
                urlString = urlString
                    .replacingOccurrences(of: "{page}", with: "\(page)")
                    .replacingOccurrences(of: "{pagesize}", with: "\(lim.pageSize)")
            } else {
                urlString += urlString.contains("?") ? "&" : "?"
                urlString += "albumid=\(albumId)&page=\(page)&pagesize=\(lim.pageSize)&version=8000"
            }

            guard let data = await httpGet(urlString, referer: "https://m.kugou.com/ts/"),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = root["data"] as? [String: Any],
                  let rows = payload["info"] as? [[String: Any]], !rows.isEmpty
            else { break }

            let beforePage = all.count
            for row in rows {
                guard let hash = row["hash"] as? String, !hash.isEmpty else { continue }
                // privilege 非 0 就是付费集，跳过
                if let pv = intValue(row["privilege"]), pv != 0 { continue }
                let title = (row["filename"] as? String) ?? ""
                all.append(PodcastEpisode(
                    id: "kg-\(hash)",
                    title: title.isEmpty ? "第 \(all.count + 1) 集" : title,
                    audioURL: "kgapi://\(hash)",
                    dateText: "",
                    duration: intValue(row["duration"]) ?? 0,
                    cover: cover,
                    serial: all.count + 1
                ))
            }

            if all.count > beforePage {
                emptyStreak = 0
            } else {
                emptyStreak += 1
                if emptyStreak >= lim.emptyStreakStop { break }
            }

            let total = intValue(payload["total"]) ?? 0
            if total > 0, all.count >= total { break }
            if rows.count < lim.pageSize { break }
        }

        guard !all.isEmpty else { return nil }
        return PodcastShowDetail(title: pick.name, cover: cover, episodes: all, complete: true)
    }

    // MARK: - 央视听音（评书 / 相声 / 历史 / 戏曲）

    /// 央视的专辑就是一个节目单，refId 是专辑 id（VIDA 开头）。
    /// 每集只给 guid，真正的播放地址要按 guid 再要一次，所以这里先塞 cctv:// 占位。
    private static func cctvEpisodes(_ pick: PodcastPick) async -> PodcastShowDetail? {
        guard let cfg = configs.cctv, let tpl = cfg.programs else { return nil }
        let albumId = pick.refId ?? pick.id.replacingOccurrences(of: "cctv-", with: "")
        guard !albumId.isEmpty else { return nil }
        let cover = pick.cover ?? ""

        var all: [PodcastEpisode] = []
        var page = 1
        // 一本评书上百回，分页拉，最多 10 页兜底
        while page <= 10 {
            var urlString = tpl
                .replacingOccurrences(of: "{id}", with: albumId)
                .replacingOccurrences(of: "{limit}", with: "100")
                .replacingOccurrences(of: "{page}", with: "\(page)")
            if !urlString.contains("serviceId=") {
                urlString += urlString.contains("?") ? "&serviceId=tvcctv" : "?serviceId=tvcctv"
            }
            guard let data = await httpGet(urlString, referer: "https://tv.cctv.com/"),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = root["data"] as? [String: Any]
            else { break }

            let rows = (payload["list"] as? [[String: Any]]) ?? []
            if rows.isEmpty { break }

            for row in rows {
                guard let guid = row["guid"] as? String, !guid.isEmpty else { continue }
                let title = (row["title"] as? String) ?? ""
                all.append(PodcastEpisode(
                    id: "cctv-\(guid)",
                    title: title.isEmpty ? "第 \(all.count + 1) 集" : title,
                    audioURL: "cctv://\(guid)",
                    dateText: (row["time"] as? String) ?? "",
                    duration: parseCCTVLength(row["length"] as? String),
                    cover: cover,
                    serial: all.count + 1
                ))
            }

            let total = payload["total"] as? Int ?? (payload["total"] as? String).flatMap { Int($0) } ?? 0
            if total > 0, all.count >= total { break }
            if rows.count < 100 { break }
            page += 1
        }

        guard !all.isEmpty else { return nil }
        return PodcastShowDetail(title: pick.name, cover: cover, episodes: all, complete: true)
    }

    /// 央视的时长是 "26:59" 这种文本，转成秒
    private static func parseCCTVLength(_ text: String?) -> Int {
        guard let text, !text.isEmpty else { return 0 }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2: return parts[0] * 60 + parts[1]
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default: return 0
        }
    }

    /// 央视的播放地址按每集 guid 现取，返回 m3u8。
    /// 这是视频流，但这个 App 只出声，当音频放没问题。
    static func cctvAudioURL(guid: String) async -> String? {
        guard !guid.isEmpty else { return nil }
        let tpl = configs.cctv?.audio
            ?? "https://vdn.apps.cntv.cn/api/getHttpVideoInfo.do?pid={id}"
        let urlString = tpl.contains("{id}")
            ? tpl.replacingOccurrences(of: "{id}", with: guid)
            : tpl + (tpl.contains("?") ? "&" : "?") + "pid=\(guid)"
        guard let data = await httpGet(urlString, referer: "https://tv.cctv.com/"),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ack"] as? String) == "yes"
        else { return nil }
        if let hls = root["hls_url"] as? String, !hls.isEmpty { return hls }
        return nil
    }

    /// 酷狗的音频地址带时间戳，只能现取，存下来会过期
    static func kugouAudioURL(hash: String) async -> String? {
        guard let cfg = configs.kugou, let tpl = cfg.audio else { return nil }
        var urlString = tpl
        if !urlString.contains("hash=") {
            urlString += urlString.contains("?") ? "&" : "?"
            urlString += "cmd=playInfo&hash=\(hash)"
        }
        guard let data = await httpGet(urlString, referer: "https://m.kugou.com/"),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        // pay_type 0 才免费（2 是付费，url 会是空的）
        if let pay = intValue(root["pay_type"]), pay != 0 { return nil }
        guard let real = root["url"] as? String, !real.isEmpty else { return nil }
        return real
    }

    // MARK: - Apple 热榜

    /// 榜单只给 id 和名字，得再批量换出 feedUrl 才能当节目源用
    static func appleTop(country: String = "cn", limit: Int = 50) async -> [PodcastPick] {
        guard let tpl = configs.appleTop else { return [] }
        let urlString = tpl
            .replacingOccurrences(of: "{cc}", with: country)
            .replacingOccurrences(of: "{limit}", with: "\(limit)")

        guard let data = await httpGet(urlString),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let feed = root["feed"] as? [String: Any],
              let rows = feed["results"] as? [[String: Any]], !rows.isEmpty
        else { return [] }

        var order: [String] = []
        var meta: [String: (name: String, artist: String, cover: String)] = [:]
        for row in rows {
            guard let pid = row["id"] as? String, !pid.isEmpty else { continue }
            order.append(pid)
            meta[pid] = (
                (row["name"] as? String) ?? "",
                (row["artistName"] as? String) ?? "",
                (row["artworkUrl100"] as? String) ?? ""
            )
        }
        guard !order.isEmpty else { return [] }

        // lookup 支持一次拼多个 id，50 个一批
        var feedMap: [String: String] = [:]
        var index = 0
        while index < order.count {
            let chunk = Array(order[index..<min(index + 50, order.count)])
            index += 50
            let lookup = "https://itunes.apple.com/lookup?id=\(chunk.joined(separator: ","))&entity=podcast"
            guard let data = await httpGet(lookup),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["results"] as? [[String: Any]]
            else { continue }
            for row in rows {
                guard let trackId = intValue(row["trackId"]),
                      let feedUrl = row["feedUrl"] as? String, !feedUrl.isEmpty
                else { continue }
                feedMap["\(trackId)"] = feedUrl
            }
        }

        return order.compactMap { pid -> PodcastPick? in
            guard let feedUrl = feedMap[pid], let info = meta[pid] else { return nil }
            // 被源站整体挡掉的（小宇宙那种）不展示
            if isBlocked(feedUrl) { return nil }
            return PodcastPick(
                id: "at-\(pid)",
                name: info.name,
                feed: feedUrl,
                cover: info.cover,
                note: info.artist,
                source: "rss",
                refId: pid,
                episodeCount: nil
            )
        }
    }

    private static var appleTopMemo: (at: Date, list: [PodcastPick])?

    /// 分类页点进来用：一小时内不重复拉
    static func appleTopOnce(country: String = "cn", limit: Int = 50) async -> [PodcastPick] {
        if let memo = appleTopMemo,
           Date().timeIntervalSince(memo.at) < 3600,
           !memo.list.isEmpty {
            return memo.list
        }
        let list = await appleTop(country: country, limit: limit)
        if !list.isEmpty { appleTopMemo = (Date(), list) }
        return list
    }

    // MARK: - 小工具

    private static func httpGet(_ urlString: String, referer: String? = nil, userAgent: String? = nil) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(userAgent ?? browserUA, forHTTPHeaderField: "User-Agent")
        if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 { return nil }
        return data
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let value = any as? Int { return value }
        if let value = any as? Double { return Int(value) }
        if let value = any as? String { return Int(value) }
        return nil
    }

    private static func dateText(fromMS stamp: Int) -> String {
        guard stamp > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(stamp) / 1000)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func hmacMD5Hex(_ message: String, key: String) -> String {
        let mac = HMAC<Insecure.MD5>.authenticationCode(
            for: Data(message.utf8),
            using: SymmetricKey(data: Data(key.utf8))
        )
        return mac.map { String(format: "%02x", $0) }.joined()
    }
}

/// 蜻蜓点播签名要带一个设备号，本地生成一次就固定住
enum PodcastDeviceID {
    private static let key = "beans.podcast.msite.v1"

    static var value: String {
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            return saved
        }
        let made = UUID().uuidString.lowercased()
        UserDefaults.standard.set(made, forKey: key)
        return made
    }
}
