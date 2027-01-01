import Foundation

/// 网盘里的一条目录或文件（目前只有迅雷一家，结构按通用字段设计，后面加微云不用改界面）
struct NetdiskFile: Identifiable, Hashable {
    let id: String
    let name: String
    let isFolder: Bool
    let size: Int64
    let modified: Date?
    /// 列表接口偶尔顺带把可用直链给回来，取不到就单独再请求一次
    var directURL: URL? = nil

    var ext: String { (name as NSString).pathExtension.lowercased() }
    var isAudio: Bool { NetdiskFormat.audio.contains(ext) }
    var isVideo: Bool { NetdiskFormat.video.contains(ext) }
    /// 苹果自带的播放器能直接播的
    var isPlayable: Bool { isAudio || isVideo }
    /// 是音视频，但机内解不了（mkv / ape 之类）
    var isUnplayableMedia: Bool { NetdiskFormat.unplayable.contains(ext) }
    var isMedia: Bool { isPlayable || isUnplayableMedia }

    var sizeText: String {
        guard size > 0 else { return "" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        return formatter.string(fromByteCount: size)
    }

    var iconName: String {
        if isFolder { return "folder.fill" }
        if isAudio { return "music.note" }
        if isVideo { return "film" }
        return "doc"
    }
}

enum NetdiskFormat {
    /// 苹果设备可直接播放的音频：只收 AVFoundation 自己就能解的容器，不挂第三方解码器。
    /// 除经典几种外，补上了 m4r（铃声，本质 AAC）、mp2/mp1、ac3/eac3 这些苹果本来就读得动的。
    static let audio: Set<String> = [
        "mp3", "mp2", "mp1", "m4a", "m4b", "m4r", "aac", "adts", "mp4a",
        "wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "alac", "ac3", "eac3",
    ]
    /// 苹果设备可直接播放的视频
    static let video: Set<String> = ["mp4", "m4v", "mov", "3gp", "3g2", "ts", "m3u8"]
    /// 常见但机内解不了的，默认藏起来，打开「显示全部」才出现
    static let unplayable: Set<String> = [
        "mkv", "avi", "wmv", "flv", "rmvb", "rm", "mpg", "mpeg", "webm", "vob",
        "ape", "wma", "ogg", "oga", "opus", "dsf", "dff", "iso", "m2ts", "mts"
    ]
}

/// 顶部那排筛选标签
enum NetdiskFilter: String, CaseIterable, Identifiable {
    case all
    case music
    case mv
    case short
    case long
    case series

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .music: return "音乐"
        case .mv: return "MV"
        case .short: return "短视频"
        case .long: return "长视频"
        case .series: return "剧集"
        }
    }

    private static let mvWords = ["mv", "官方", "歌词", "现场", "演唱会", "live", "舞台", "音乐视频", "高清"]
    private static let seriesPattern = "第[0-9零一二三四五六七八九十百]+[集期话回]|(?i)\\bEP?[0-9]{1,3}\\b|(?i)S[0-9]{1,2}E[0-9]{1,3}"

    /// 短视频 / 长视频用一个体积门槛粗分：小于 120MB 的视频算短视频
    private static let shortVideoLimit: Int64 = 120 * 1024 * 1024

    func matches(_ file: NetdiskFile) -> Bool {
        guard self != .all else { return true }
        if self == .music { return file.isAudio }
        guard file.isVideo else { return false }
        let lower = file.name.lowercased()
        switch self {
        case .mv:
            return Self.mvWords.contains { lower.contains($0) }
        case .series:
            return file.name.range(of: Self.seriesPattern, options: .regularExpression) != nil
        case .short:
            let isMV = Self.mvWords.contains { lower.contains($0) }
            let isSeries = file.name.range(of: Self.seriesPattern, options: .regularExpression) != nil
            return !isMV && !isSeries && file.size < Self.shortVideoLimit
        case .long:
            let isMV = Self.mvWords.contains { lower.contains($0) }
            let isSeries = file.name.range(of: Self.seriesPattern, options: .regularExpression) != nil
            return !isMV && !isSeries && file.size >= Self.shortVideoLimit
        default:
            return true
        }
    }
}

enum NetdiskError: LocalizedError {
    case notAuthorized
    case http(Int, String)
    case pending
    case declined
    case expired
    case empty
    case badURL

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            return "还没有授权网盘"
        case .http(let code, let body):
            if code == 401 || code == 403 {
                return "授权已失效或没有权限（HTTP \(code)），重新授权一次试试"
            }
            let extra = body.isEmpty ? "" : "：\(String(body.prefix(90)))"
            return "网盘请求失败（HTTP \(code)）\(extra)"
        case .pending:
            return "还在等你授权"
        case .declined:
            return "授权被拒绝了"
        case .expired:
            return "授权码过期了，重新点一次"
        case .empty:
            return "网盘返回的内容读不懂"
        case .badURL:
            return "地址不对"
        }
    }
}