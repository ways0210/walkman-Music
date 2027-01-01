import Foundation

// MARK: - 汽水音乐（官方 luna 开放接口）
//
// 汽水 App / 网页都要 a_bogus 签名（抖音闭源），但汽水给车机开放端留了一套 luna 接口：
// 先拿一次 client_token，之后所有读接口只带 access-token 头，不需要签名。
// 搜索就走这条路（2026-01-01 实测：client_token 与 /search/ 均正常返回）。
//
// 播放地址不在这里取：搜索结果里的歌带 qishuiID，交给第三方音源（qs 平台）解析，
// 或者后面再接 player_info 的 vod 签名。

enum QishuiAPIError: LocalizedError {
    case invalidURL
    case badResponse
    case noToken
    case expired
    case server(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "汽水接口地址无效"
        case .badResponse: return "汽水返回了无法识别的数据"
        case .noToken: return "汽水没拿到访问令牌"
        case .expired: return "汽水令牌已失效，稍后重试"
        case .server(let text): return text
        }
    }
}

final class QishuiAPI {
    static let shared = QishuiAPI()

    private static let ua = "LunaOpenSDK/1.0.10"
    private static let tokenBase = "https://open.qishui.com/api/luna/v1/platform"
    private static let platformBase = "https://open.douyin.com/api/luna/v1/platform"

    /// 车机开放端固定参数，少一个都会被拒
    private static let common: [(String, String)] = [
        ("aid", "765213"), ("app_id", "765213"), ("app_name", "byte_autoservice_lite"),
        ("version_code", "100010"), ("version_name", "1.0.10"), ("channel", "bydSong"),
        ("sdk_aid", "753999"), ("caller_name", "luna_open_sdk"), ("sdk_version_code", "100000100"),
        ("sdk_version_name", "0.0.1"), ("sdk_channel", "Test"), ("vehicle_type", "BYD"),
        ("device_brand", "BYD"), ("device_type", "BYD"), ("device_platform", "android"),
        ("resolution", "1920x1080"), ("os_version", "13"), ("ac", "wifi")
    ]

    private let session: URLSession
    private var cachedToken: String?
    private var tokenAt: Date?
    private let deviceIDKey = "beans.qishui.deviceID"

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    private var deviceID: String {
        if let saved = UserDefaults.standard.string(forKey: deviceIDKey), !saved.isEmpty { return saved }
        let fresh = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(fresh, forKey: deviceIDKey)
        return fresh
    }

    private func queryString() -> String {
        var pairs = Self.common
        let device = deviceID
        pairs.append(contentsOf: [
            ("device_id", device), ("did", device), ("iid", device),
            ("vehicle_id", "qishui-\(device)"),
            ("_timestamp", String(Int(Date().timeIntervalSince1970))),
            ("_nonce", String(Int.random(in: 0...65535)))
        ])
        return pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    // MARK: - 令牌

    private func clientToken() async throws -> String {
        if let token = cachedToken, let at = tokenAt, Date().timeIntervalSince(at) < 60 * 60 {
            return token
        }
        guard let url = URL(string: "\(Self.tokenBase)/client/token/get/?\(queryString())&trigger_type=cold_start") else {
            throw QishuiAPIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue(Self.ua, forHTTPHeaderField: "user-agent")
        let (data, _) = try await session.data(for: request)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QishuiAPIError.badResponse
        }
        let token = (object["client_token"] as? String)
            ?? ((object["data"] as? [String: Any])?["client_token"] as? String)
            ?? ""
        guard !token.isEmpty else { throw QishuiAPIError.noToken }
        cachedToken = token
        tokenAt = Date()
        return token
    }

    // MARK: - 搜索

    func searchSongs(keyword: String, limit: Int = 30) async throws -> [Song] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let target = min(max(limit, 1), 100)
        let token = try await clientToken()

        var songs: [Song] = []
        var seen = Set<String>()
        var cursor = 0

        for _ in 0..<5 {
            if songs.count >= target { break }
            let searchID = UUID().uuidString
            let body: [String: Any] = [
                "q": trimmed,
                "cursor": String(cursor),
                "search_id": searchID,
                "from_search_id": searchID,
                "search_method": "input",
                "search_type": "track",
                "search_scene": "normal",
                "scene_name": "search",
                "ab_param": "",
                "last_viewed_media": [:] as [String: Any],
                "common_params": [:] as [String: Any]
            ]
            let json = try await platform(path: "/search/", body: body, token: token)
            let groups = Self.resultGroups(from: json)
            guard let group = groups.first(where: { ($0["id"] as? String) == "tracks" }) ?? groups.first,
                  let rows = group["data"] as? [[String: Any]], !rows.isEmpty else { break }
            var added = 0
            for row in rows {
                guard let song = Self.makeSong(from: row) else { continue }
                let key = song.qishuiID ?? song.name
                guard seen.insert(key).inserted else { continue }
                songs.append(song)
                added += 1
                if songs.count >= target { break }
            }
            if added == 0 { break }
            cursor += rows.count
        }
        return songs
    }

    // MARK: - 请求

    private func platform(path: String, body: [String: Any], token: String) async throws -> [String: Any] {
        guard let url = URL(string: "\(Self.platformBase)\(path)?\(queryString())") else {
            throw QishuiAPIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Self.ua, forHTTPHeaderField: "user-agent")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(token, forHTTPHeaderField: "access-token")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            cachedToken = nil
            throw QishuiAPIError.expired
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QishuiAPIError.badResponse
        }
        let code = (object["err_no"] as? NSNumber)?.intValue
            ?? (object["status_code"] as? NSNumber)?.intValue
            ?? 0
        guard code == 0 else {
            let message = (object["err_msg"] as? String) ?? ""
            throw QishuiAPIError.server(message.isEmpty ? "汽水返回 \(code)" : "\(message)（\(code)）")
        }
        return object
    }

    // MARK: - 解析

    private static func resultGroups(from json: [String: Any]) -> [[String: Any]] {
        if let groups = json["result_groups"] as? [[String: Any]] { return groups }
        if let data = json["data"] as? [String: Any],
           let groups = data["result_groups"] as? [[String: Any]] { return groups }
        return []
    }

    private static func makeSong(from row: [String: Any]) -> Song? {
        let entity = row["entity"] as? [String: Any] ?? [:]
        let track = (entity["track"] as? [String: Any])
            ?? ((entity["track_wrapper"] as? [String: Any])?["track"] as? [String: Any])
            ?? (row["track_entity"] as? [String: Any])
            ?? row
        let base = track["base_info"] as? [String: Any] ?? [:]
        let idText = (base["id"] as? String) ?? (entity["id"] as? String) ?? (track["id"] as? String) ?? ""
        guard !idText.isEmpty else { return nil }
        let name = (base["name"] as? String) ?? ""
        guard !name.isEmpty else { return nil }

        let related = track["related_info"] as? [String: Any] ?? [:]
        let artists = (related["artist_links"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        let album = ((related["album_link"] as? [String: Any])?["name"] as? String) ?? ""
        let display = track["display_info"] as? [String: Any] ?? [:]
        let coverRaw = (display["cover_url"] as? [String: Any])
            ?? (display["cover"] as? [String: Any])
            ?? [:]
        let cover = pickCover(coverRaw)
        let ms = (base["duration_ms"] as? NSNumber)?.doubleValue ?? 0

        return Song(
            id: Int(idText) ?? 0,
            name: name,
            artists: artists.isEmpty ? "汽水音乐" : artists.joined(separator: " / "),
            album: album,
            coverURL: cover.isEmpty ? nil : URL(string: cover),
            duration: ms / 1000.0,
            source: .qishui,
            qishuiID: idText
        )
    }

    /// 封面要拼模板：裸拼 urls[0]+uri 回 400，加 `~前缀-resize:480:480.image` 才是图
    private static func pickCover(_ raw: [String: Any]) -> String {
        guard let uri = raw["uri"] as? String, !uri.isEmpty,
              let urls = raw["urls"] as? [String], let host = urls.first, !host.isEmpty else { return "" }
        let prefix = (raw["template_prefix"] as? String) ?? ""
        let template = (raw["template"] as? String) ?? ""
        let suffix = template.isEmpty ? "resize:480:480.image" : template
        return prefix.isEmpty ? "\(host)\(uri)" : "\(host)\(uri)~\(prefix)-\(suffix)"
    }
}
