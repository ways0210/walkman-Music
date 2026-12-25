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

    static let builtin = RadioSourceConfig(
        version: 1,
        updatedAt: "2026-12-26",
        qingting: [
            "https://ls.qingting.fm/live/{resId}.m3u8",
            "https://ls-hw-ot.qtfm.cn/live/{resId}.m3u8"
        ],
        centralEndpoint: "https://ytmsout.radio.cn/web/appBroadcast/list",
        centralKey: "f0fc4c668392f9f9a447e48584c214ee"
    )
}

enum RadioSources {
    /// 配置来源：仓库里的公开文件，改完 push 即生效
    static let remoteURL = URL(
        string: "https://raw.githubusercontent.com/ways0210/walkman-Music/beandev/opt/radio-config/sources.json"
    )!

    private static let cacheKey = "beans.radio.sourceConfig.v1"

    /// 当前生效的配置：优先用上次拉到并缓存的，没有就用内置的
    private(set) static var current: RadioSourceConfig = {
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let saved = try? JSONDecoder().decode(RadioSourceConfig.self, from: data),
           !saved.qingting.isEmpty {
            return saved
        }
        return .builtin
    }()

    /// 拉取最新配置。失败就静默保持原样，绝不因为配置拉不到而影响播放。
    static func refresh() async {
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 10
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let remote = try? JSONDecoder().decode(RadioSourceConfig.self, from: data),
              !remote.qingting.isEmpty,
              !remote.centralEndpoint.isEmpty
        else { return }

        current = remote
        if let encoded = try? JSONEncoder().encode(remote) {
            UserDefaults.standard.set(encoded, forKey: cacheKey)
        }
    }
}
