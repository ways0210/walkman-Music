import Foundation

// MARK: - 网易云音乐云盘（自己上传的歌）
//
// 只走老 /api 接口：直接 GET + Cookie，不解密不加密（weapi 那条路这接口没有）。
// 云盘歌的 id 就是普通网易云歌曲 id，播放复用现有解析链，不用另做取链。

struct NeteaseCloudSong: Identifiable, Hashable {
    let songId: Int
    let name: String
    let artists: String
    let album: String
    let coverURL: URL?
    let duration: Double
    let fileName: String
    let fileSize: Int64

    var id: Int { songId }
    var title: String { name.isEmpty ? fileName : name }

    var durationText: String {
        guard duration > 0 else { return "--:--" }
        let total = Int(duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var sizeText: String {
        guard fileSize > 0 else { return "" }
        let mb = Double(fileSize) / 1024 / 1024
        return mb >= 1 ? String(format: "%.1f MB", mb) : String(format: "%.0f KB", Double(fileSize) / 1024)
    }

    /// 交给播放器用：当成普通网易云歌曲，播放链路不用改
    func asSong() -> Song? {
        var albumDict: [String: Any] = ["name": album]
        if let pic = coverURL?.absoluteString, !pic.isEmpty { albumDict["picUrl"] = pic }
        var json: [String: Any] = [
            "id": songId,
            "name": title,
            "artists": [["name": artists]],
            "album": albumDict,
            "dt": Int(duration * 1000),
        ]
        if artists.isEmpty { json["artists"] = [] }
        return Song(json: json)
    }
}

enum NeteaseCloudDiskError: LocalizedError {
    case notLoggedIn
    case upstream(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "还没登录网易云，回上一页登录后再进来。"
        case .upstream(let text): return text
        }
    }
}

enum NeteaseCloudDiskService {
    /// 老接口一页最多给多少没有明确上限，按 100 拉，翻页靠滚动
    static let maxPageSize = 100

    static func page(_ page: Int, pageSize: Int = NeteaseCloudDiskService.maxPageSize) async throws -> [NeteaseCloudSong] {
        guard NetEaseAPI.shared.hasCloudDiskLogin else { throw NeteaseCloudDiskError.notLoggedIn }
        let offset = max(0, (page - 1) * pageSize)
        let json = try await NetEaseAPI.shared.rawGet(
            "/api/v1/cloud/get",
            query: [
                URLQueryItem(name: "limit", value: "\(pageSize)"),
                URLQueryItem(name: "offset", value: "\(offset)"),
            ]
        )
        let code = (json["code"] as? Int) ?? 200
        guard code == 200 else {
            if code == 301 || code == -462 {
                throw NeteaseCloudDiskError.notLoggedIn
            }
            let message = (json["message"] as? String) ?? (json["msg"] as? String) ?? "接口返回 \(code)"
            throw NeteaseCloudDiskError.upstream("云盘没读出来：\(message)")
        }
        let rows = (json["data"] as? [[String: Any]]) ?? (json["songs"] as? [[String: Any]]) ?? []
        return rows.compactMap(parse)
    }

    private static func parse(_ item: [String: Any]) -> NeteaseCloudSong? {
        // simpleSong 是标准歌曲对象，优先用它拿封面/时长/歌手
        let simple = item["simpleSong"] as? [String: Any] ?? [:]
        let id = int(item["songId"]) ?? int(item["songid"]) ?? int(simple["id"]) ?? int(item["id"])
        guard let songId = id, songId > 0 else { return nil }

        let name = (item["songName"] as? String)
            ?? (simple["name"] as? String)
            ?? (item["name"] as? String)
            ?? ""

        var artists = (item["artist"] as? String) ?? ""
        if artists.isEmpty {
            let array = (simple["ar"] as? [[String: Any]]) ?? (simple["artists"] as? [[String: Any]]) ?? []
            artists = array.compactMap { $0["name"] as? String }.joined(separator: " / ")
        } else {
            // 老接口用 "/" 分隔，统一成 " / " 好看点
            artists = artists
                .split(whereSeparator: { $0 == "/" || $0 == "、" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " / ")
        }

        var album = (item["album"] as? String) ?? ""
        var cover: URL?
        if let al = simple["al"] as? [String: Any] {
            if album.isEmpty { album = al["name"] as? String ?? "" }
            if let pic = al["picUrl"] as? String, !pic.isEmpty { cover = URL(string: pic) }
        }
        if cover == nil {
            let pic = (item["albumPic"] as? String)
                ?? (item["cover"] as? String)
                ?? (item["picUrl"] as? String)
                ?? ""
            if !pic.isEmpty {
                var fixed = pic
                if fixed.hasPrefix("http://") { fixed = "https://" + fixed.dropFirst(7) }
                cover = URL(string: fixed)
            }
        }

        let duration = double(simple["dt"]).map { $0 / 1000 } ?? double(item["duration"]).map { $0 / 1000 } ?? 0
        let size = Int64(int(item["fileSize"]) ?? int(item["filesize"]) ?? 0)

        return NeteaseCloudSong(
            songId: songId,
            name: name,
            artists: artists,
            album: album,
            coverURL: cover,
            duration: duration,
            fileName: (item["fileName"] as? String) ?? "",
            fileSize: size
        )
    }

    private static func int(_ value: Any?) -> Int? {
        if let v = value as? Int { return v }
        if let v = value as? Double { return Int(v) }
        if let v = value as? String { return Int(v) }
        if let v = value as? NSNumber { return v.intValue }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let v = value as? Double { return v }
        if let v = value as? Int { return Double(v) }
        if let v = value as? String { return Double(v) }
        if let v = value as? NSNumber { return v.doubleValue }
        return nil
    }
}
