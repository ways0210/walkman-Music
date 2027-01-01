import Foundation

/// 某个台当前正在播的那档节目
struct RadioLiveInfo: Hashable {
    let showTitle: String
    let timeText: String
}

/// 从蜻蜓的「省内全部频道」接口里，一次性拿这个省每个台正在播什么。
///
/// 接口 `categories/{省id}/channels?page=1&pagesize=200` 的每条数据自带 `nowplaying`，
/// 所以进一个省只要两个请求（省 id + 省内频道），不需要一台一台查节目单。
@MainActor
enum RadioNowPlayingService {

    /// 央广当天编排：台 resId → 当天全部节目（含还没播到的）。
    /// 蜻蜓的「省内频道」接口里没有央广这 19 个台，只能按台问央广自己的接口，
    /// 所以这里单独缓存一份，键是天数：跨天自动重拉。
    private static var centralCache: [String: [RadioProgramItem]] = [:]
    private static var centralDay: String?

    private static var provinceIds: [String: Int]?
    private static var cache: [String: [String: RadioLiveInfo]] = [:]
    private static var fetchedAt: [String: Date] = [:]
    private static let ttl: TimeInterval = 120

    /// 拿某省全部台的正在播节目，key 见 `liveInfo(for:in:)`
    static func fetch(province: String) async -> [String: RadioLiveInfo] {
        if let stamp = fetchedAt[province],
           Date().timeIntervalSince(stamp) < ttl,
           let cached = cache[province] {
            return cached
        }

        guard let regionId = await regionId(for: province),
              let url = URL(string: "https://rapi.qingting.fm/categories/\(regionId)/channels?page=1&pagesize=200")
        else { return [:] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let decoded = try JSONDecoder().decode(ChannelResponse.self, from: data)
            var map: [String: RadioLiveInfo] = [:]

            for item in decoded.Data {
                guard let playing = item.nowplaying else { continue }
                let showTitle = (playing.title ?? "").isEmpty
                    ? (playing.name ?? "")
                    : (playing.title ?? "")
                guard !showTitle.isEmpty else { continue }

                let start = short(playing.start_time)
                let end = short(playing.end_time)
                let info = RadioLiveInfo(
                    showTitle: showTitle,
                    timeText: start.isEmpty ? "" : "\(start)-\(end)"
                )

                let file = fileKey(cover: item.cover ?? "")
                if !file.isEmpty { map["cover:\(file)"] = info }
                map["name:\(item.title)"] = info
            }

            cache[province] = map
            fetchedAt[province] = Date()
            return map
        } catch {
            return [:]
        }
    }

    /// 央广 19 个台各自在播什么。
    ///
    /// 蜻蜓那边一条接口就能带出整省，央广没这个待遇，得一台一个请求。
    /// 所以：① 按「台 + 日期」缓存整天编排，当天再进列表不再请求；
    /// ② 一次只并发 4 个，19 个台分五批跑，别把接口顶崩；
    /// ③ 拉空的台不记缓存，下次进列表再试。
    static func fetchCentral() async -> [String: RadioLiveInfo] {
        let today = RadioProgramGuide.dayKey()
        if centralDay != today {
            centralDay = today
            centralCache.removeAll()
        }

        let stations = CentralRadio.stations
        // 只把「resId + contentId」两个字符串带进并发里，别把整个 RadioStation 捕获过去
        let missing: [(resId: String, cid: String)] = stations.compactMap { station in
            guard centralCache[station.resId] == nil,
                  let cid = CentralRadio.contentId(from: station.resId) else { return nil }
            return (station.resId, cid)
        }
        var index = 0
        while index < missing.count {
            let chunk = Array(missing[index..<min(index + 4, missing.count)])
            index += 4
            let results = await withTaskGroup(of: (String, [RadioProgramItem]).self) { group in
                for entry in chunk {
                    group.addTask {
                        let items = await RadioMetaService.centralPrograms(contentId: entry.cid, date: today)
                        return (entry.resId, items)
                    }
                }
                var collected: [(String, [RadioProgramItem])] = []
                for await result in group { collected.append(result) }
                return collected
            }
            for (resId, items) in results where !items.isEmpty {
                centralCache[resId] = items
            }
        }

        var map: [String: RadioLiveInfo] = [:]
        let now = Date()
        for station in stations {
            guard let items = centralCache[station.resId] else { continue }
            // 节目单要整天都算，哪怕这一档还没录音地址——列表只要名字和时间
            let slots = RadioProgramGuide.slots(from: items)
            guard let slot = RadioProgramGuide.current(in: slots, at: now)
                ?? RadioProgramGuide.next(in: slots, after: now) else { continue }
            map["name:\(station.name)"] = RadioLiveInfo(
                showTitle: slot.title,
                timeText: RadioProgramGuide.rangeText(slot)
            )
        }
        return map
    }

    /// 从表里找这个台在播什么：先按台标文件名匹配，再退回台名匹配
    static func liveInfo(for station: RadioStation, in map: [String: RadioLiveInfo]) -> RadioLiveInfo? {
        let file = fileKey(cover: station.cover)
        if !file.isEmpty, let hit = map["cover:\(file)"] {
            return hit
        }
        return map["name:\(station.name)"]
    }

    // MARK: - 内部

    private static func regionId(for province: String) async -> Int? {
        if provinceIds == nil {
            guard let url = URL(string: "https://rapi.qingting.fm/regions"),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let decoded = try? JSONDecoder().decode(RegionResponse.self, from: data)
            else { return nil }

            var map: [String: Int] = [:]
            for region in decoded.Data {
                map[region.title] = region.id
            }
            provinceIds = map
        }
        return provinceIds?[province]
    }

    /// "http://pic.qtfm.cn/sso/48/xxx.jpeg" → "xxx.jpeg"
    private static func fileKey(cover: String) -> String {
        guard !cover.isEmpty else { return "" }
        return cover.split(separator: "/").last.map(String.init) ?? ""
    }

    /// "00:00:00" → "00:00"
    private static func short(_ time: String?) -> String {
        guard let time else { return "" }
        let parts = time.split(separator: ":")
        guard parts.count >= 2 else { return time }
        return "\(parts[0]):\(parts[1])"
    }

    private struct RegionResponse: Decodable {
        let Data: [Region]
    }

    private struct Region: Decodable {
        let id: Int
        let title: String
    }

    private struct ChannelResponse: Decodable {
        let Data: [Channel]
    }

    private struct Channel: Decodable {
        let title: String
        let cover: String?
        let nowplaying: NowPlaying?
    }

    private struct NowPlaying: Decodable {
        let title: String?
        let name: String?
        let start_time: String?
        let end_time: String?
    }
}
