import Foundation
import Combine

// MARK: - 网络电台（配置驱动）

/// 网络电台：不是真实 FM，是网络直播流（HLS 或 Icecast 直连）。
/// 地址全部来自远程配置，改配置就换地址，不用发版。
struct NetworkStation: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    /// 分组：河南网络台 / AsiaFM / 国外电台 …… 用来在首页分区显示
    let group: String
    let url: String
    let cover: String?
    let note: String?

    /// 转成通用电台模型，这样播放、收藏、历史、迷你条全都能直接复用
    var station: RadioStation {
        RadioStation(
            resId: id,
            name: name,
            province: group,
            city: "",
            frequency: "",
            cover: cover ?? "",
            directURL: url
        )
    }

    var subtitleText: String { note?.isEmpty == false ? (note ?? "") : group }
}

// MARK: - 播客推荐

/// 播客/有声书推荐位。feed 就是 RSS 地址，喜马拉雅专辑也走这个格式。
/// 网易云、蜻蜓这类没有 RSS 的源，feed 留空，靠 source + refId 定位。
struct PodcastPick: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let feed: String
    let cover: String?
    /// 副标题：配置里给的是个占位，真正显示以拉取到的集数/更新时间为准
    var note: String?
    /// 来源：netease / qingting / rss（空视作 rss）
    var source: String? = nil
    /// 源内 id：网易云的电台 id、蜻蜓的频道 id
    var refId: String? = nil
    /// 这个单子里有多少个节目，拿不到就是 nil
    var episodeCount: Int? = nil

    /// 界面上标的小来源文字
    var sourceLabel: String {
        switch source ?? "rss" {
        case "netease": return "网易云"
        case "qingting": return "蜻蜓"
        case "kugou": return "酷狗听书"
        case "cctv": return "央视"
        default:
            if feed.contains("ximalaya.com") { return "喜马拉雅" }
            return "播客"
        }
    }

    var isRSS: Bool { (source ?? "rss") == "rss" }
}

/// 播客源的一组地址。全部来自远程配置，官方换地址/换密钥改配置就行，不用重新出包。
struct PodcastSourceConfig: Codable, Hashable {
    var enabled: Bool? = nil
    /// 搜索地址，关键词直接拼在最后
    var search: String? = nil
    /// 节目列表模板，支持 {id} {offset} {version} 占位
    var programs: String? = nil
    /// 音频模板，支持 {id} {song} {sign} 占位
    var audio: String? = nil
    /// 频道详情模板（蜻蜓需要先拿 version）
    var channel: String? = nil
    /// 签名密钥（蜻蜓点播地址要算 HMAC）
    var signKey: String? = nil
}

struct PodcastSourceConfigs: Codable, Hashable {
    var netease: PodcastSourceConfig? = nil
    var qingting: PodcastSourceConfig? = nil
    var apple: PodcastSourceConfig? = nil
    /// 酷狗听书：有声书 / 评书，音频地址按 hash 现取
    var kugou: PodcastSourceConfig? = nil
    /// 央视听音：评书 / 相声 / 历史 / 戏曲，集数按专辑取，播放地址按每集 guid 现取
    var cctv: PodcastSourceConfig? = nil
    /// Apple 播客榜单，{cc} 换国家代码、{limit} 换条数
    var appleTop: String? = nil

    static let builtin = PodcastSourceConfigs(
        netease: PodcastSourceConfig(
            enabled: true,
            search: "https://music.163.com/api/search/get/web?type=1009&limit=30&s=",
            programs: "https://music.163.com/api/dj/program/byradio?limit=100&offset={offset}&radioId={id}",
            audio: "https://music.163.com/song/media/outer/url?id={song}.mp3"
        ),
        qingting: PodcastSourceConfig(
            enabled: true,
            search: "https://webapi.qtfm.cn/api/mobile/search/keyword/",
            programs: "https://webapi.qtfm.cn/api/mobile/channels/{id}/programs?version={version}",
            audio: "https://webapi.qtfm.cn/media/audio/{id}/{program}/{sign}",
            channel: "https://webapi.qtfm.cn/api/mobile/channels/{id}",
            signKey: "z4ja1a8&@9^2"
        ),
        apple: PodcastSourceConfig(
            enabled: true,
            search: "https://itunes.apple.com/search"
        ),
        kugou: PodcastSourceConfig(
            enabled: true,
            search: "https://mobiles.kugou.com/api/v3/search/album",
            programs: "https://mobiles.kugou.com/api/v3/album/song",
            audio: "https://m.kugou.com/app/i/getSongInfo.php"
        ),
        cctv: PodcastSourceConfig(
            enabled: true,
            programs: "https://api.cntv.cn/NewVideo/getVideoListByAlbumIdNew?id={id}&serviceId=tvcctv&n={limit}&p={page}&sort=asc&mode=0",
            audio: "https://vdn.apps.cntv.cn/api/getHttpVideoInfo.do?pid={id}"
        ),
        appleTop: "https://rss.marketingtools.apple.com/api/v2/{cc}/podcasts/top/{limit}/podcasts.json"
    )
}

/// 远程配置里直接写死的一档播客（RSS）。有清单的格子不再去搜，
/// 免得平台接口一抽风整格都空。
struct PodcastFeedEntry: Codable, Hashable {
    var name: String
    /// RSS 源地址；酷狗那种按专辑 id 取的就填专辑页地址，只作展示
    var feed: String
    var cover: String? = nil
    var note: String? = nil
    /// 取内容的源：留空 = rss；也支持 kugou（酷狗听书专辑，id 走 refId）
    var source: String? = nil
    /// 平台侧的 id（酷狗是专辑 id）
    var refId: String? = nil
}

/// 播客分类：一个格子 = 几个搜索词，点进去现搜，内容不写死
struct PodcastCategory: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var queries: [String]
    /// 这一格怎么出内容：search（按 queries 现搜，默认）/ appleTop（Apple 热榜）/ cctv（央视听音固定节目单）
    var kind: String? = nil
    /// SF Symbols 名，留空用默认
    var icon: String? = nil
    /// 体检过的固定源。写了就直出这一批，不再现搜；留空才走 queries。
    var feeds: [PodcastFeedEntry]? = nil
}

// MARK: - 配置整体

struct RadioCatalog: Codable {
    var version: Int
    var updatedAt: String
    var networks: [NetworkStation]
    var podcasts: [PodcastPick]
    /// 播客推荐不放具体节目，只放搜索词，由 App 去公开目录里现搜，
    /// 这样推荐内容不是写死的，配置里换个词推荐就换了
    var podcastQueries: [String]? = nil
    /// 三家播客源的地址与密钥，同样走远程配置
    var podcastSources: PodcastSourceConfigs? = nil
    /// 播客分类格子，一个格子对应几个搜索词
    var podcastCategories: [PodcastCategory]? = nil
    /// 播客抓取参数（翻页上限、空页阈值等）
    var podcastLimits: PodcastLimits? = nil
    /// 这些域名下的源直接跳过（实测一律返回网页/403，拿不到节目单的）
    var podcastBlockedHosts: [String]? = nil
    var podcastCTVShows: [PodcastPick]? = nil

    static let builtin = RadioCatalog(
        version: 0,
        updatedAt: "",
        networks: [],
        podcasts: [],
        podcastQueries: ["相声", "传统相声", "有声书", "有声小说", "历史故事"],
        podcastSources: .builtin,
        podcastCategories: [
            PodcastCategory(id: "crosstalk", title: "相声评书", queries: ["相声", "评书"], icon: "mic"),
            PodcastCategory(id: "comedy", title: "脱口秀", queries: ["脱口秀", "单口喜剧"], icon: "theatermasks"),
            PodcastCategory(id: "audiobook", title: "有声书", queries: ["有声书"], icon: "book"),
            PodcastCategory(id: "novel", title: "有声小说", queries: ["有声小说", "小说"], icon: "text.book.closed"),
            PodcastCategory(id: "history", title: "历史", queries: ["历史", "历史故事"], icon: "clock.arrow.circlepath"),
            PodcastCategory(id: "culture", title: "文化", queries: ["文化", "人文"], icon: "building.columns"),
            PodcastCategory(id: "music", title: "音乐", queries: ["音乐", "音乐故事"], icon: "music.note"),
            PodcastCategory(id: "news", title: "头条新闻", queries: ["新闻", "头条"], icon: "newspaper"),
            PodcastCategory(id: "emotion", title: "情感电台", queries: ["情感", "晚安"], icon: "heart"),
            PodcastCategory(id: "opera", title: "戏曲曲艺", queries: ["戏曲", "曲艺"], icon: "theatermasks"),
            PodcastCategory(id: "kids", title: "儿童故事", queries: ["儿童故事", "睡前故事"], icon: "teddybear"),
            PodcastCategory(id: "sleep", title: "助眠放松", queries: ["助眠", "白噪音"], icon: "moon")
        ]
    )
}

// MARK: - 配置拆分：一个入口 + 三个子文件

/// 订阅入口（catalog.json）。App 只认这一个地址，里面只写三个子文件在哪。
/// 日常维护只改三个子文件，这个入口基本不用动。
struct RadioConfigIndex: Codable {
    var version: Int?
    var updatedAt: String?
    var parts: RadioConfigParts?
}

struct RadioConfigParts: Codable {
    /// 国内：地方台表 + 国内网络台
    var cn: String?
    /// 海外电台
    var overseas: String?
    /// 播客 / 有声书
    var podcast: String?
    /// 音乐侧参数（超时、分页、搜索条数）
    var music: String?
    /// 电视频道直播
    var live: String?
}

/// 国内部分（radio-cn.json）
struct RadioCnConfig: Codable {
    var version: Int?
    var updatedAt: String?
    var stations: [StationRecord]?
    var networks: [NetworkStation]?
}

/// 远程台表的一条。字段名直白，改配置时一眼看得懂。
struct StationRecord: Codable {
    var province: String
    var city: String?
    var name: String
    var resId: String
    var frequency: String?
    var cover: String?

    var station: RadioStation {
        RadioStation(
            resId: resId,
            name: name,
            province: province,
            city: city ?? "",
            frequency: frequency ?? "",
            cover: cover ?? ""
        )
    }
}

/// 海外部分（radio-overseas.json）
struct RadioOverseasConfig: Codable {
    var version: Int?
    var updatedAt: String?
    var networks: [NetworkStation]?
}

/// 播客 / 有声书部分（podcast.json）
/// 播客抓取参数，全部可远程调，改配置不用发版
struct PodcastLimits: Codable, Hashable {
    /// 酷狗听书一本最多翻几页
    var kugouMaxPages: Int? = nil
    /// 连续几页一集免费都没有就收手
    var kugouEmptyStreakStop: Int? = nil
    /// 酷狗每页条数
    var kugouPageSize: Int? = nil
    /// 各源搜索一次返回多少条
    var searchLimit: Int? = nil

    var maxPages: Int { max(1, kugouMaxPages ?? 10) }
    var emptyStreakStop: Int { max(1, kugouEmptyStreakStop ?? 2) }
    var pageSize: Int { max(1, kugouPageSize ?? 100) }
    var searchCount: Int { max(1, searchLimit ?? 30) }
}

struct PodcastConfig: Codable {
    var version: Int?
    var updatedAt: String?
    var categories: [PodcastCategory]?
    var sources: PodcastSourceConfigs?
    var queries: [String]?
    var limits: PodcastLimits?
    /// 央视听音的固定节目单：一个节目 = 一个专辑，点进去再拉集数
    var cctvShows: [PodcastPick]?
}

/// 台表更新后用来通知界面重算。
/// 这些数据都是 static 的，SwiftUI 自己发现不了，得有个 @Published 提醒它。
final class RadioCatalogRevision: ObservableObject {
    static let shared = RadioCatalogRevision()
    @Published private(set) var value = 0
    func bump() { value += 1 }
}

// MARK: - 远程配置读取

/// 读取顺序：先拉入口 catalog.json 拿到三个子文件地址，
/// 再并行拉国内 / 海外 / 播客三份。三份各自独立缓存，
/// 哪一份拉失败就单独用上一份，互不影响。
enum RadioCatalogStore {
    static let remoteURL = URL(
        string: "https://raw.githubusercontent.com/ways0210/walkman-Music/beandev/opt/radio-config/catalog.json"
    )!

    private static let keyCn = "beans.radio.cn.v2"
    private static let keyOverseas = "beans.radio.os.v2"
    private static let keyPodcast = "beans.radio.podcast.v2"
    private static let keyMusic = "beans.radio.music.v1"
    private static let keyLiveTV = "beans.radio.livetv.v1"
    /// 老版本的整包缓存，只用来做一次搬家，不再写入
    private static let legacyKey = "beans.radio.catalog.v1"

    private static var cnConfig: RadioCnConfig? = loadFromDisk(RadioCnConfig.self, keyCn)
    private static var overseasConfig: RadioOverseasConfig? = loadFromDisk(RadioOverseasConfig.self, keyOverseas)
    private static var podcastConfig: PodcastConfig? = loadFromDisk(PodcastConfig.self, keyPodcast)
    private static var musicConfig: MusicRemoteConfig? = loadFromDisk(MusicRemoteConfig.self, keyMusic)
    private static var liveTVConfigCache: LiveTVConfig? = loadFromDisk(LiveTVConfig.self, keyLiveTV)
    private static var didBootstrap = false

    /// 一次启动只拉一次配置，省流量也不拖慢进页面
    private static var didRefresh = false

    // MARK: 启动装配

    /// 第一次用到电台时调一次：先搬老缓存，再让内置台表让位给远程台表。
    static func bootstrapIfNeeded() {
        guard !didBootstrap else { return }
        didBootstrap = true
        migrateLegacyIfNeeded()
        if let list = cnConfig?.stations, !list.isEmpty {
            RadioStationCatalog.applyRemote(list.map(\.station))
        }
    }

    /// 老版本的整包配置搬到新键上，升级后第一次启动不会突然变空
    private static func migrateLegacyIfNeeded() {
        guard cnConfig == nil, overseasConfig == nil, podcastConfig == nil else { return }
        guard let data = UserDefaults.standard.data(forKey: legacyKey),
              let old = try? JSONDecoder().decode(RadioCatalog.self, from: data)
        else { return }

        let cnNets = old.networks.filter { $0.group != "国外电台" }
        let osNets = old.networks.filter { $0.group == "国外电台" }
        if !cnNets.isEmpty {
            cnConfig = RadioCnConfig(version: 0, updatedAt: "", stations: nil, networks: cnNets)
        }
        if !osNets.isEmpty {
            overseasConfig = RadioOverseasConfig(version: 0, updatedAt: "", networks: osNets)
        }
        if let categories = old.podcastCategories, !categories.isEmpty {
            podcastConfig = PodcastConfig(
                version: 0,
                updatedAt: "",
                categories: categories,
                sources: old.podcastSources,
                queries: old.podcastQueries
            )
        }
    }

    // MARK: 对外只读的合并结果

    /// 三部分拼成一份，界面代码不用改，照旧读 current
    static var current: RadioCatalog {
        RadioCatalog(
            version: 5,
            updatedAt: "",
            networks: (cnConfig?.networks ?? []) + (overseasConfig?.networks ?? []),
            podcasts: [],
            podcastQueries: podcastConfig?.queries ?? RadioCatalog.builtin.podcastQueries,
            podcastSources: podcastConfig?.sources ?? .builtin,
            podcastCategories: podcastConfig?.categories ?? RadioCatalog.builtin.podcastCategories,
            podcastLimits: podcastConfig?.limits,
            podcastCTVShows: podcastConfig?.cctvShows
        )
    }

    /// 音乐侧参数（超时、分页、搜索条数）
    static var music: MusicRemoteConfig? { musicConfig }

    /// 按分组拆好的网络电台，保持配置里的顺序
    static var groupedNetworks: [(String, [NetworkStation])] {
        var order: [String] = []
        var bucket: [String: [NetworkStation]] = [:]
        for item in current.networks {
            if bucket[item.group] == nil {
                order.append(item.group)
                bucket[item.group] = []
            }
            bucket[item.group]?.append(item)
        }
        return order.compactMap { key in
            guard let list = bucket[key] else { return nil }
            return (key, list)
        }
    }

    static var allNetworkStations: [RadioStation] {
        current.networks.map(\.station)
    }

    /// 关键词命中的网络电台（台名 / 分组 / 备注都能搜）
    static func searchNetworks(_ keyword: String) -> [NetworkStation] {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return [] }
        return current.networks.filter { item in
            item.name.lowercased().contains(key)
                || item.group.lowercased().contains(key)
                || (item.note ?? "").lowercased().contains(key)
        }
    }

    // MARK: 拉取

    private static let lastFetchKey = "beans.radio.catalogLastFetch"

    /// 上一次成功拉台表的时间
    static var lastFetchDate: Date? {
        let stamp = UserDefaults.standard.double(forKey: lastFetchKey)
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    /// 跟设置里「自动拉取」共用同一个策略：每次打开 / 每 3 / 6 / 12 / 24 小时
    private static var shouldRefresh: Bool {
        let mode = RadioSources.refreshMode
        guard mode != "launch" else { return true }
        let hours: Double
        switch mode {
        case "3h": hours = 3
        case "6h": hours = 6
        case "12h": hours = 12
        case "24h": hours = 24
        default: return true
        }
        guard let last = lastFetchDate else { return true }
        return Date().timeIntervalSince(last) >= hours * 3600
    }

    /// 进电台时调：按设置决定要不要拉，一次启动最多走一遍
    static func refreshIfNeeded() async {
        guard !didRefresh else { return }
        didRefresh = true
        guard shouldRefresh else { return }
        await load()
    }

    /// 设置里点「现在拉取一次」：不看时间，直接拉
    static func refreshNow() async {
        didRefresh = true
        await load()
    }

    /// 拉最新配置。失败静默保持原样，绝不因为配置拉不到而影响使用。
    private static func load() async {
        guard let indexData = await fetch(remoteURL),
              let index = try? JSONDecoder().decode(RadioConfigIndex.self, from: indexData),
              let parts = index.parts
        else { return }

        let cnURL = parts.cn.flatMap(URL.init(string:))
        let osURL = parts.overseas.flatMap(URL.init(string:))
        let pdURL = parts.podcast.flatMap(URL.init(string:))
        let msURL = parts.music.flatMap(URL.init(string:))
        let lvURL = parts.live.flatMap(URL.init(string:))

        async let cnTask: Data? = fetchOptional(cnURL)
        async let osTask: Data? = fetchOptional(osURL)
        async let pdTask: Data? = fetchOptional(pdURL)
        async let msTask: Data? = fetchOptional(msURL)
        async let lvTask: Data? = fetchOptional(lvURL)
        let (cnData, osData, pdData) = await (cnTask, osTask, pdTask)
        let msData = await msTask
        let lvData = await lvTask

        // 国内：台表 + 国内网络台
        if let data = cnData,
           let config = try? JSONDecoder().decode(RadioCnConfig.self, from: data),
           !(config.stations ?? []).isEmpty || !(config.networks ?? []).isEmpty {
            await MainActor.run {
                cnConfig = config
                if let list = config.stations, !list.isEmpty {
                    RadioStationCatalog.applyRemote(list.map(\.station))
                }
            }
            save(config, keyCn)
        }

        // 海外电台
        if let data = osData,
           let config = try? JSONDecoder().decode(RadioOverseasConfig.self, from: data),
           !(config.networks ?? []).isEmpty {
            await MainActor.run { overseasConfig = config }
            save(config, keyOverseas)
        }

        // 播客 / 有声书
        if let data = pdData,
           let config = try? JSONDecoder().decode(PodcastConfig.self, from: data),
           !(config.categories ?? []).isEmpty || config.sources != nil {
            await MainActor.run { podcastConfig = config }
            save(config, keyPodcast)
        }

        // 音乐侧参数
        if let data = msData,
           let config = try? JSONDecoder().decode(MusicRemoteConfig.self, from: data) {
            await MainActor.run {
                musicConfig = config
                // 顺手把开关默认值铺上，用户动过的不受影响
                RemoteDefaults.apply(config.defaults)
            }
            save(config, keyMusic)
        }

        // 电视频道直播
        if let data = lvData,
           let config = try? JSONDecoder().decode(LiveTVConfig.self, from: data),
           !(config.channels ?? []).isEmpty {
            await MainActor.run { liveTVConfigCache = config }
            save(config, keyLiveTV)
        }

        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastFetchKey)
        await MainActor.run { RadioCatalogRevision.shared.bump() }
    }

    /// 电视频道直播配置，给 LiveTVStore 读
    static var liveTVConfig: LiveTVConfig? { liveTVConfigCache }

    private static func fetchOptional(_ url: URL?) async -> Data? {
        guard let url else { return nil }
        return await fetch(url)
    }

    private static func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { return nil }
        return data
    }

    private static func loadFromDisk<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
