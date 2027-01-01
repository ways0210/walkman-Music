import Foundation

/// 电台（直播源来自蜻蜓 FM）。
///
/// 直播地址由 resId 直接拼出，地址本身永久有效、没有防盗链，
/// 所以整张全国台表可以内置在 App 里：选台、搜索、按省市浏览全走本地，
/// 只有真正按下播放那一下才联网。
struct RadioStation: Identifiable, Hashable, Codable {
    /// 蜻蜓的 res_id，拼直播地址用
    let resId: String
    let name: String
    let province: String
    let city: String
    /// 调频频率，例如 "FM100.7"，拿不到时为空
    let frequency: String
    /// 台标完整地址，可能为空
    let cover: String
    /// 直连地址：网络电台（配置里的 HLS / Icecast）用它，普通蜻蜓台为空
    var directURL: String? = nil

    var id: String { resId }

    /// 直播流地址。
    /// 实测：不带任何请求头、不带 Referer 也能直接拉，且 resId 固定不变，
    /// 所以这个地址可以长期使用，不需要像 MV 那样每次重新取址。
    var streamURL: URL? {
        // 网络电台是配置里写死的直连地址
        if let directURL, !directURL.isEmpty { return URL(string: directURL) }
        // 央广台走官方云听，地址是实时取的，不能在这里直接拼
        if resId.hasPrefix("cnr-") { return nil }
        return URL(string: "https://ls.qingting.fm/live/\(resId).m3u8")
    }

    /// 是不是网络电台（配置驱动，不走蜻蜓）
    var isNetwork: Bool { directURL?.isEmpty == false }

    /// 是不是央广（官方云听）的台
    var isCentral: Bool { resId.hasPrefix("cnr-") }

    var coverURL: URL? {
        cover.isEmpty ? nil : URL(string: cover)
    }

    /// 列表右侧的副标题：有频率显示频率，没有就用城市
    var subtitle: String {
        if !frequency.isEmpty { return frequency }
        if !city.isEmpty { return city }
        return province
    }

    /// 搜索用的小写索引串（台名 + 城市 + 省份 + 频率 + resId）
    var searchKey: String {
        "\(name) \(city) \(province) \(frequency) \(resId)".lowercased()
    }
}

/// 收藏的电台节目（目前仅央广回听支持，节目录音是永久 m4a）
struct RadioProgram: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let stationName: String
    let broadcastId: String
    /// 播出日期 yyyy-MM-dd
    let date: String
    /// 录音地址（央广的 m4a 永久有效）
    let audioURL: String
    /// 时长（秒），未知为 0
    let duration: Int
    let cover: String
    /// 内容类型："podcast" 表示播客/有声书，空表示电台回听
    var kind: String? = nil
    /// 请求音频时用的 UA（喜马拉雅 CDN 只认播客客户端，浏览器 UA 会 403）
    var userAgent: String? = nil

    var isPodcast: Bool { kind == "podcast" }

    var streamURL: URL? { URL(string: audioURL) }

    var timeRangeText: String {
        guard duration > 0 else { return date }
        let minutes = duration / 60
        return minutes >= 60 ? "\(date) · \(minutes / 60) 小时" : "\(date) · \(minutes) 分钟"
    }
}
