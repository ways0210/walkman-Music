import Foundation

// MARK: - 音乐侧远程参数
//
// 音频接口的超时、分页大小、搜索条数这类"改一次就要重新发版"的数值，
// 统一放远程的 music.json。地址写死在 RadioCatalogStore，前台不留入口，
// 冷启动拉一次；拉不到就用这里的兜底值，不影响使用。

struct MusicTimeouts: Codable, Hashable {
    var kugou: Double? = nil
    var qq: Double? = nil
    var netease: Double? = nil
    var kuwo: Double? = nil

    func value(for key: String, fallback: Double) -> Double {
        let raw: Double?
        switch key {
        case "kugou": raw = kugou
        case "qq": raw = qq
        case "netease": raw = netease
        case "kuwo": raw = kuwo
        default: raw = nil
        }
        guard let raw, raw > 0 else { return fallback }
        return raw
    }
}

struct MusicPageSizes: Codable, Hashable {
    var kugou: Int? = nil
    var qq: Int? = nil
    var netease: Int? = nil

    func value(for key: String, fallback: Int) -> Int {
        let raw: Int?
        switch key {
        case "kugou": raw = kugou
        case "qq": raw = qq
        case "netease": raw = netease
        default: raw = nil
        }
        guard let raw, raw > 0 else { return fallback }
        return raw
    }
}

/// 下载入口开关：改远程配置就能控制各处下载按钮出不出现，缺项一律当「开」
struct DownloadEntrances: Codable, Hashable {
    var cloudDisk: Bool? = nil
    var musicPlayer: Bool? = nil
    var playlist: Bool? = nil
    var radio: Bool? = nil
    var podcast: Bool? = nil

    func value(for key: DownloadEntranceKey) -> Bool? {
        switch key {
        case .cloudDisk: return cloudDisk
        case .musicPlayer: return musicPlayer
        case .playlist: return playlist
        case .radio: return radio
        case .podcast: return podcast
        }
    }
}

enum DownloadEntranceKey: String {
    case cloudDisk
    case musicPlayer
    case playlist
    case radio
    case podcast
}

/// 各处下载按钮的统一闸门
enum DownloadEntranceGate {
    /// 云盘页的下载
    static var cloudDisk: Bool { enabled(.cloudDisk) }
    /// 播放页的下载
    static var musicPlayer: Bool { enabled(.musicPlayer) }
    /// 歌单/主页那一排下载
    static var playlist: Bool { enabled(.playlist) }
    /// 电台回听与节目单下载
    static var radio: Bool { enabled(.radio) }
    /// 播客下载
    static var podcast: Bool { enabled(.podcast) }

    static func enabled(_ key: DownloadEntranceKey) -> Bool {
        guard let value = MusicRuntimeConfig.current?.downloads?.value(for: key) else { return true }
        return value
    }
}

struct MusicRemoteConfig: Codable {
    var version: Int?
    var updatedAt: String?
    var note: String?
    var timeouts: MusicTimeouts?
    var pageSizes: MusicPageSizes?
    var searchLimit: Int?
    /// 各开关的默认值：只在用户没动过这个开关时生效
    var defaults: [String: RemoteValue]?
    /// 下载入口开关（云盘 / 播放页 / 歌单 / 电台 / 播客）
    var downloads: DownloadEntrances?
}

/// 读远程音乐参数的唯一入口，缺项一律走调用方给的兜底值
enum MusicRuntimeConfig {
    static var current: MusicRemoteConfig? { RadioCatalogStore.music }

    static func timeout(_ source: String, fallback: Double) -> Double {
        current?.timeouts?.value(for: source, fallback: fallback) ?? fallback
    }

    static func pageSize(_ source: String, fallback: Int) -> Int {
        current?.pageSizes?.value(for: source, fallback: fallback) ?? fallback
    }

    /// 搜索每源返回多少条
    static func searchLimit(fallback: Int = 30) -> Int {
        guard let raw = current?.searchLimit, raw > 0 else { return fallback }
        return raw
    }
}
