import Foundation

/// 网盘播放的几个「旋钮」，全部放远程配置里：
/// 播放方式（直连 / 转发 / 自动）、伪装的头、认哪些地址算视频流。
/// 以后调这些参数只改远程那个 json，不用重新出包。
struct NetdiskPlaybackConfig: Decodable {
    var mode: String?
    var userAgent: String?
    var referer: String?
    var extraHeaders: [String: String]?
    var streamHosts: [String]?
    var streamPaths: [String]?

    // 同步（扫目录）的旋钮，改了不用重新出包
    struct Sync: Decodable {
        var requestInterval: Double?   // 两次请求之间最少隔多少秒
        var retryCount: Int?           // 一次请求最多试几次（含第一次）
        var retryDelay: Double?        // 失败后等多久再试（秒，按次数递增）
        var pageSize: Int?             // 一页要多少条
        var maxDepth: Int?             // 最多往下几层
        var maxFolders: Int?           // 一次最多读多少个文件夹
        var maxFiles: Int?             // 一次最多收多少个文件
    }

    struct Cache: Decodable {
        var addressHours: Double?      // 播放地址记多久（小时）
    }

    struct List: Decodable {
        var defaultSort: String?       // name / artist / date
        var dropBadNames: Bool?        // 名字是乱码的直接不要
    }

    /// 网盘当音源：官方和第三方都拿不到地址时，用网盘里的同名歌兜底
    struct Audio: Decodable {
        var showSwitch: Bool?          // 设置页要不要显示「网盘兜底」这个开关（开关本身由前台控制）
        var beforeThirdParty: Bool?    // true = 网盘排在第三方前面试
        var matchLimit: Int?           // 一次最多挑几个候选
    }

    struct Search: Decodable {
        var limit: Int?                // 主搜索里「网盘」那组最多显示几条
    }

    var sync: Sync?
    var cache: Cache?
    var list: List?
    var audio: Audio?
    var search: Search?

    static let `default` = NetdiskPlaybackConfig()

    // 各项的默认值，远程没写就用这些
    var syncInterval: Double { max(0, sync?.requestInterval ?? 0.25) }
    var syncRetryCount: Int { max(1, sync?.retryCount ?? 3) }
    var syncRetryDelay: Double { max(0.2, sync?.retryDelay ?? 1.5) }
    var syncPageSize: Int { min(500, max(10, sync?.pageSize ?? 100)) }
    var syncMaxDepth: Int { max(1, sync?.maxDepth ?? 8) }
    var syncMaxFolders: Int { max(10, sync?.maxFolders ?? 400) }
    var syncMaxFiles: Int { max(100, sync?.maxFiles ?? 6000) }
    var addressTTL: TimeInterval { max(60, (cache?.addressHours ?? 6) * 3600) }
    var defaultSort: String {
        let raw = (list?.defaultSort ?? "name").lowercased()
        return ["name", "artist", "date"].contains(raw) ? raw : "name"
    }
    var dropBadNames: Bool { list?.dropBadNames ?? true }

    /// 只决定设置页显示不显示这个开关，开关的开与关一律以 App 前台设置为准
    var audioShowSwitch: Bool { audio?.showSwitch ?? true }
    var audioNetdiskFirst: Bool { audio?.beforeThirdParty ?? false }
    var audioMatchLimit: Int { max(1, min(20, audio?.matchLimit ?? 6)) }
    var searchLimit: Int { max(1, min(30, search?.limit ?? 6)) }

    var playMode: String {
        let raw = (mode ?? "auto").lowercased()
        return ["auto", "direct", "proxy"].contains(raw) ? raw : "auto"
    }

    /// 发给网盘 / 播放器的请求头
    func headers(defaultUA: String) -> [String: String] {
        var result: [String: String] = [
            "User-Agent": (userAgent?.isEmpty == false ? userAgent! : defaultUA),
            "Accept": "*/*",
            "Accept-Encoding": "identity",
            "Referer": (referer?.isEmpty == false ? referer! : "https://pan.xunlei.com/")
        ]
        if let extra = extraHeaders {
            for (key, value) in extra where !key.isEmpty && !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    /// 这个地址是不是真能取到媒体数据（排除「用 App 打开」那种网页链接）
    func looksLikeStream(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let hosts = (streamHosts?.isEmpty == false) ? streamHosts! : ["xunlei.com", "xunleicdn.com"]
        guard hosts.contains(where: { host.contains($0.lowercased()) }) else { return false }
        let blocked = ["pan.", "api-pan.", "xluser"]
        if blocked.contains(where: { host.hasPrefix($0) }) { return false }
        let path = url.path.lowercased()
        let hints = (streamPaths?.isEmpty == false)
            ? streamPaths!
            : ["/download", ".mp4", ".m4v", ".mov", ".m3u8", ".ts", ".3gp", ".3g2",
               ".mp3", ".mp2", ".m4a", ".m4b", ".m4r", ".flac", ".alac", ".aac", ".wav", ".caf", ".aiff"]
        if hints.contains(where: { path.contains($0.lowercased()) }) { return true }
        return url.query?.contains("fid=") == true && url.query?.contains("at=") == true
    }
}

/// 拉取并缓存上面那份配置；拉不到就用默认值，绝不因为配置缺失而播不了
final class NetdiskConfigStore {
    static let shared = NetdiskConfigStore()

    private var cached: NetdiskPlaybackConfig?
    private var fetchedAt: Date?

    /// 同步取当前配置（没拉到过就是默认值），给不能 await 的地方用
    var snapshot: NetdiskPlaybackConfig { cached ?? .default }
    /// 临时调试用：配置放在网盘分支自己的目录里，验收时再决定要不要留着
    private let mirrors = [
        "https://raw.githubusercontent.com/ways0210/walkman-Music/beandev/opt/netdisk-config/playback.json",
        "https://cdn.jsdelivr.net/gh/ways0210/walkman-Music@beandev/opt/netdisk-config/playback.json",
        "https://ghfast.top/https://raw.githubusercontent.com/ways0210/walkman-Music/beandev/opt/netdisk-config/playback.json"
    ]

    /// 调试期 30 秒内复用：改完配置重启 App 就生效
    func current() async -> NetdiskPlaybackConfig {
        if let cached, let at = fetchedAt, Date().timeIntervalSince(at) < 30 {
            return cached
        }
        for text in mirrors {
            guard let url = URL(string: text) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request) else { continue }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { continue }
            if let parsed = try? JSONDecoder().decode(NetdiskPlaybackConfig.self, from: data) {
                cached = parsed
                fetchedAt = Date()
                BeansLogger.shared.log("网盘：远程播放配置已更新（\\(parsed.playMode)）", level: .info)
                return parsed
            }
        }
        let fallback = cached ?? .default
        cached = fallback
        fetchedAt = Date()
        return fallback
    }
}