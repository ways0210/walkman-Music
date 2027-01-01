import Foundation

/// 电台线路配置。
///
/// 线路不写死在代码里：进电台时从仓库拉一份最新的配置，
/// 拉到就用新的，拉不到就用内置兜底。
/// 以后哪个域名失效了，只改仓库里的 radio-config/sources.json，不用重新发版。
struct RadioSourceConfig: Codable {
    var version: Int
    var updatedAt: String
    /// 蜻蜓线路模板，{resId} 会被替换成电台编号
    var qingting: [String]
    /// 央广官方接口
    var centralEndpoint: String
    var centralKey: String
    /// 录音用的直播流模板，{channelId} 会被替换掉；可空，空就用内置那两条
    var recordStreams: [String]?

    static let builtin = RadioSourceConfig(
        version: 1,
        updatedAt: "2026-12-26",
        qingting: [
            "https://ls.qingting.fm/live/{resId}.m3u8",
            "https://ls-hw-ot.qtfm.cn/live/{resId}.m3u8"
        ],
        centralEndpoint: "https://ytmsout.radio.cn/web/appBroadcast/list",
        centralKey: "f0fc4c668392f9f9a447e48584c214ee",
        recordStreams: [
            "https://lhttp.qtfm.cn/live/{channelId}/64k.mp3"
        ]
    )
}

enum RadioSources {
    /// 默认配置来源：仓库里的公开文件，改完 push 即生效
    static let defaultRemoteString =
        "https://raw.githubusercontent.com/ways0210/walkman-Music/beandev/opt/radio-config/sources.json"

    static let defaultRemoteURL = URL(string: defaultRemoteString)!

    // MARK: - 设置项

    /// 用户自己填的配置地址；空字符串表示用默认的
    private static let customURLKey = "beans.radio.configURL"
    /// 拉取策略：launch 每次打开电台 / 3h / 6h / 12h / 24h
    private static let refreshModeKey = "beans.radio.configRefreshMode"
    /// 上次成功拉取的时间戳
    static let lastFetchKey = "beans.radio.configLastFetch"
    private static let cacheKey = "beans.radio.sourceConfig.v1"

    static var customURLString: String {
        get { UserDefaults.standard.string(forKey: customURLKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: customURLKey) }
    }

    /// 当前生效的配置地址：填了就用填的，没填就用默认的
    static var activeURLString: String {
        let custom = customURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? defaultRemoteString : custom
    }

    static var isUsingCustomURL: Bool {
        !customURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static var refreshMode: String {
        get { UserDefaults.standard.string(forKey: refreshModeKey) ?? "launch" }
        set { UserDefaults.standard.set(newValue, forKey: refreshModeKey) }
    }

    /// 上一次成功拉取的时间
    static var lastFetchDate: Date? {
        let stamp = UserDefaults.standard.double(forKey: lastFetchKey)
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    // MARK: - 当前配置

    /// 当前生效的配置：优先用上次拉到并缓存的，没有就用内置的
    private(set) static var current: RadioSourceConfig = {
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let saved = try? JSONDecoder().decode(RadioSourceConfig.self, from: data),
           !saved.qingting.isEmpty {
            return saved
        }
        return .builtin
    }()

    /// 录音线路：配置里给了就用配置的，没给用内置
    static var recordStreamTemplates: [String] {
        if let list = current.recordStreams, !list.isEmpty { return list }
        return RadioSourceConfig.builtin.recordStreams ?? []
    }

    // MARK: - 拉取

    /// 按设置里的策略决定要不要拉：每次打开 / 每 N 小时
    static func refreshIfNeeded() {
        guard shouldRefresh else { return }
        Task { await refresh() }
    }

    private static var shouldRefresh: Bool {
        let mode = refreshMode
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

    /// 拉取最新配置。失败就静默保持原样，绝不因为配置拉不到而影响播放。
    static func refresh() async {
        guard let remote = await fetchConfig() else { return }
        current = remote
        if let encoded = try? JSONEncoder().encode(remote) {
            UserDefaults.standard.set(encoded, forKey: cacheKey)
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastFetchKey)
    }

    /// 给设置页用：当场验一次这个地址能不能用，能用就顺手存起来
    static func validate(_ urlString: String) async -> (ok: Bool, message: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (true, "空着就用默认地址")
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else {
            return (false, "地址格式不对，要以 http:// 或 https:// 开头")
        }
        guard let config = await fetchConfig(from: [url], timeout: 12) else {
            return (false, "这个地址拿不到可用的配置")
        }
        return (true, "可用 · 配置版本 \(config.version)")
    }

    /// 真正取配置：自定义地址只走它自己；默认地址走三条通道（CDN + 镜像 + 直连）
    private static func fetchConfig() async -> RadioSourceConfig? {
        await fetchConfig(from: candidateURLs(), timeout: 10)
    }

    private static func fetchConfig(from urls: [URL], timeout: TimeInterval) async -> RadioSourceConfig? {
        for url in urls {
            if let config = await load(url, timeout: timeout) { return config }
        }
        return nil
    }

    private static func load(_ url: URL, timeout: TimeInterval) async -> RadioSourceConfig? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        guard let remote = try? JSONDecoder().decode(RadioSourceConfig.self, from: data),
              !remote.qingting.isEmpty,
              !remote.centralEndpoint.isEmpty
        else { return nil }
        return remote
    }

    /// 默认地址在国内直连 raw.githubusercontent.com 经常不通，所以补两条通道；
    /// 用户自己填了地址就只信他自己那一条，不掺镜像。
    private static func candidateURLs() -> [URL] {
        let custom = customURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return URL(string: custom).map { [$0] } ?? [defaultRemoteURL]
        }
        var list: [URL] = []
        // jsDelivr 走国内 CDN，一般最快
        if let cdn = URL(string: "https://cdn.jsdelivr.net/gh/ways0210/walkman-Music@beandev/opt/radio-config/sources.json") {
            list.append(cdn)
        }
        // 加速镜像
        if let mirror = URL(string: "https://ghfast.top/" + defaultRemoteString) {
            list.append(mirror)
        }
        list.append(defaultRemoteURL)
        return list
    }
}