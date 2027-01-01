import Foundation

/// 迅雷云盘的授权凭据
struct XunleiToken: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date

    var isValid: Bool { expiresAt.timeIntervalSinceNow > 120 }
}

/// 扫码 / 浏览器授权用的一次性码
struct XunleiDeviceCode {
    let deviceCode: String
    let userCode: String
    let verificationURL: URL?
    let shortURL: URL?
    let expiresAt: Date
    let interval: TimeInterval
}

/// 迅雷云盘接口：授权（设备码）、列目录、取播放直链
final class XunleiClient {
    static let shared = XunleiClient()

    private let clientID = "Xp6vsxz_7IYVw2BB"
    private let clientSecret = "Xp6vsy4tN9toTVdMSpomVdXpRmES"
    private let userBase = "https://xluser-ssl.xunlei.com/v1"
    private let apiBase = "https://api-pan.xunlei.com/drive/v1"

    /// 迅雷 CDN 认这个 UA，换别的容易被挡
    static let downloadUserAgent = "Dalvik/2.1.0 (Linux; U; Android 12; M2004J7AC Build/SP1A.210812.016)"
    static let tokenKey = "beans.netdisk.xunlei.token"
    static let accountKey = "beans.netdisk.xunlei.account"
    static let headersKey = "beans.netdisk.xunlei.headers"
    static let headersAtKey = "beans.netdisk.xunlei.headersAt"

    private(set) var token: XunleiToken?
    /// 从迅雷网页里抄下来的请求头
    private(set) var capturedHeaders: [String: String] = [:]

    init() {
        if let saved = UserDefaults.standard.dictionary(forKey: XunleiClient.headersKey) as? [String: String] {
            capturedHeaders = saved
        }
        if let data = UserDefaults.standard.data(forKey: XunleiClient.tokenKey),
           let saved = try? JSONDecoder().decode(XunleiToken.self, from: data) {
            token = saved
        }
    }

    var isAuthorized: Bool { token != nil || !capturedHeaders.isEmpty }

    var accountName: String? {
        get { UserDefaults.standard.string(forKey: XunleiClient.accountKey) }
        set { UserDefaults.standard.set(newValue, forKey: XunleiClient.accountKey) }
    }

    func signOut() {
        token = nil
        capturedHeaders = [:]
        UserDefaults.standard.removeObject(forKey: XunleiClient.headersKey)
        UserDefaults.standard.removeObject(forKey: XunleiClient.tokenKey)
        UserDefaults.standard.removeObject(forKey: XunleiClient.accountKey)
    }

    // MARK: - 授权

    func requestDeviceCode() async throws -> XunleiDeviceCode {
        guard let url = URL(string: userBase + "/auth/device/code") else { throw NetdiskError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["client_id": clientID, "scope": ""])
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response, data)
        let decoded = try JSONDecoder().decode(DeviceCodeResponse.self, from: data)
        var verification: URL?
        if let full = decoded.verification_uri_complete, !full.isEmpty {
            verification = URL(string: full)
        } else if let plain = decoded.verification_url, !plain.isEmpty {
            verification = URL(string: plain)
        }
        var short: URL?
        if let raw = decoded.short_uri_complete, !raw.isEmpty {
            short = URL(string: raw)
        }
        return XunleiDeviceCode(
            deviceCode: decoded.device_code,
            userCode: decoded.user_code ?? "",
            verificationURL: verification,
            shortURL: short,
            expiresAt: Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 120)),
            interval: TimeInterval(decoded.interval ?? 2)
        )
    }

    /// 轮询一次：拿到就存起来，没授权完会抛 .pending
    func pollToken(deviceCode: String) async throws -> XunleiToken {
        guard let url = URL(string: userBase + "/auth/token") else { throw NetdiskError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "client_id": clientID,
            "client_secret": clientSecret,
            "device_code": deviceCode,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data)
            switch decoded?.error ?? "" {
            case "authorization_pending", "slow_down":
                throw NetdiskError.pending
            case "access_denied":
                throw NetdiskError.declined
            case "expired_token":
                throw NetdiskError.expired
            default:
                throw NetdiskError.http(http.statusCode, Self.text(data))
            }
        }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard let access = decoded.access_token, let refresh = decoded.refresh_token else {
            throw NetdiskError.empty
        }
        let fresh = XunleiToken(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 3600))
        )
        store(fresh)
        return fresh
    }

    private func store(_ fresh: XunleiToken) {
        token = fresh
        if let data = try? JSONEncoder().encode(fresh) {
            UserDefaults.standard.set(data, forKey: XunleiClient.tokenKey)
        }
    }

    /// 网页登录读到的凭据塞进来（直接当已登录用），顺带把网页的请求头抄下来
    func adopt(accessToken: String, refreshToken: String?, expiresIn: TimeInterval?, headers: [String: String] = [:]) {
        let fresh = XunleiToken(
            accessToken: accessToken,
            refreshToken: refreshToken ?? "",
            expiresAt: Date().addingTimeInterval(expiresIn ?? 3600)
        )
        if !accessToken.isEmpty { store(fresh) }
        updateCapturedHeaders(headers)
    }

    /// 换一套新头（网页抄来的），同时记下时间
    func updateCapturedHeaders(_ headers: [String: String]) {
        guard !headers.isEmpty else { return }
        capturedHeaders = headers
        UserDefaults.standard.set(headers, forKey: XunleiClient.headersKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: XunleiClient.headersAtKey)
        BeansLogger.shared.log("网盘：已换上一套新请求头（\(headers.keys.count) 项）", level: .info)
    }

    /// 验证码只有 5 分钟，两分半就换一次
    private var headersAreStale: Bool {
        if capturedHeaders["x-captcha-token"] == nil { return true }
        if capturedHeaders["x-device-id"] == nil { return true }
        let at = UserDefaults.standard.double(forKey: XunleiClient.headersAtKey)
        guard at > 0 else { return true }
        return Date().timeIntervalSince1970 - at > 150
    }

    /// 需要时去网页那边换一套新头
    func refreshHeadersIfNeeded(force: Bool = false) async {
        if !force && !headersAreStale { return }
        if let fresh = await XunleiHeaderVault.shared.harvest() {
            updateCapturedHeaders(fresh)
        } else {
            BeansLogger.shared.log("网盘：换请求头失败（网页没抓到）", level: .warn)
        }
    }

    private static func isCaptchaError(_ error: Error) -> Bool {
        let text = error.localizedDescription
        return text.contains("captcha") || text.contains("验证码")
    }

    /// 凭据快过期时先换一张新的
    func refreshIfNeeded() async throws {
        guard let current = token else { throw NetdiskError.notAuthorized }
        guard !current.isValid else { return }
        guard !current.refreshToken.isEmpty else {
            throw NetdiskError.http(401, "登录已过期，去网盘里重新登录一次迅雷")
        }
        guard let url = URL(string: userBase + "/auth/token") else { throw NetdiskError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "client_id": clientID,
            "client_secret": clientSecret,
            "refresh_token": current.refreshToken,
            "grant_type": "refresh_token"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response, data)
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard let access = decoded.access_token else { throw NetdiskError.empty }
        let fresh = XunleiToken(
            accessToken: access,
            refreshToken: decoded.refresh_token ?? current.refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 3600))
        )
        store(fresh)
    }

    // MARK: - 目录与直链

    /// 迅雷 App 的完整 UA
    private static let androidUA = "ANDROID-com.xunlei.downloadprovider/8.31.0.9726 netWorkType/5G appid/40 deviceName/Xiaomi_M2004j7ac deviceModel/M2004J7AC OSVersion/12 protocolVersion/301 platformVersion/10 sdkVersion/512000 Oauth2Client/0.9 (Linux 4_14_186-perf-gddfs8vbb238b) (JAVA 0)"
    /// 网页那套 UA
    static let webUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"

    private static let comboKey = "beans.netdisk.xunlei.combo"
    private static let webFilters = "{\"phase\":{\"eq\":\"PHASE_TYPE_COMPLETE\"},\"trashed\":{\"eq\":false}}"

    /// 查询方式：0 = 网页精简（parent_id/page_token/limit/filters），1 = 带 space 的全量
    /// 请求头：0 = 安卓那套，1 = 最简（只带令牌），2 = 照抄网页抓到的
    private struct Combo: Hashable, CustomStringConvertible {
        var query: Int
        var header: Int
        var description: String { "q\(query)h\(header)" }
    }

    private lazy var deviceID: String = {
        let key = "beans.netdisk.xunlei.deviceid"
        if let saved = UserDefaults.standard.string(forKey: key), saved.count == 32 { return saved }
        let fresh = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }()

    private var candidateCombos: [Combo] {
        var all: [Combo] = [
            Combo(query: 0, header: 2),
            Combo(query: 0, header: 1),
            Combo(query: 0, header: 0),
            Combo(query: 1, header: 0),
            Combo(query: 1, header: 2)
        ]
        if capturedHeaders.isEmpty {
            all.removeAll { $0.header == 2 }
        }
        if let saved = UserDefaults.standard.string(forKey: Self.comboKey), !saved.isEmpty {
            let parts = saved.split(separator: "h").map(String.init)
            if parts.count == 2, let q = Int(parts[0].replacingOccurrences(of: "q", with: "")), let h = Int(parts[1]) {
                let preferred = Combo(query: q, header: h)
                if all.contains(preferred) {
                    return [preferred] + all.filter { $0 != preferred }
                }
            }
        }
        return all
    }

    /// 列一层目录（先确保请求头新鲜，失败再换一次）
    func list(parentID: String) async throws -> [NetdiskFile] {
        await refreshHeadersIfNeeded()
        do {
            return try await listOnce(parentID: parentID)
        } catch {
            guard Self.isCaptchaError(error) else { throw error }
            await refreshHeadersIfNeeded(force: true)
            return try await listOnce(parentID: parentID)
        }
    }

    private func listOnce(parentID: String) async throws -> [NetdiskFile] {
        var lastError: Error?
        for combo in candidateCombos {
            do {
                var collected: [NetdiskFile] = []
                var pageToken = ""
                var page = 0
                repeat {
                    let data = try await fetchFiles(parentID: parentID, pageToken: pageToken, combo: combo)
                    let decoded = try JSONDecoder().decode(FileListResponse.self, from: data)
                    for raw in decoded.files ?? [] {
                        collected.append(Self.makeFile(raw))
                    }
                    pageToken = decoded.next_page_token ?? ""
                    page += 1
                } while !pageToken.isEmpty && page < 30
                UserDefaults.standard.set(combo.description, forKey: Self.comboKey)
                BeansLogger.shared.log("网盘列目录：\(combo.description) 可用", level: .info)
                return collected
            } catch {
                lastError = error
                BeansLogger.shared.log("网盘列目录 \(combo.description) 失败：\(error.localizedDescription)", level: .warn)
            }
        }
        throw lastError ?? NetdiskError.empty
    }

    private func fetchFiles(parentID: String, pageToken: String, combo: Combo) async throws -> Data {
        var items: [URLQueryItem] = []
        if combo.query == 0 {
            items = [
                URLQueryItem(name: "parent_id", value: parentID),
                URLQueryItem(name: "page_token", value: pageToken),
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "filters", value: Self.webFilters),
                URLQueryItem(name: "with_audit", value: "true"),
                URLQueryItem(name: "thumbnail_size", value: "SIZE_SMALL")
            ]
        } else {
            items = [
                URLQueryItem(name: "parent_id", value: parentID),
                URLQueryItem(name: "__type", value: "drive"),
                URLQueryItem(name: "refresh", value: "true"),
                URLQueryItem(name: "__sync", value: "true"),
                URLQueryItem(name: "with_audit", value: "true"),
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "page_token", value: pageToken),
                URLQueryItem(name: "space", value: ""),
                URLQueryItem(name: "filters", value: Self.webFilters)
            ]
        }
        return try await get("/files", query: items, combo: combo)
    }

    /// 单条文件的详情，主要为了拿播放直链
    func fileDetail(id: String) async throws -> NetdiskFile? {
        await refreshHeadersIfNeeded()
        do {
            return try await fileDetailOnce(id: id)
        } catch {
            guard Self.isCaptchaError(error) else { throw error }
            await refreshHeadersIfNeeded(force: true)
            return try await fileDetailOnce(id: id)
        }
    }

    private func fileDetailOnce(id: String) async throws -> NetdiskFile? {
        var lastError: Error?
        for combo in candidateCombos {
            do {
                let items = [
                    URLQueryItem(name: "with_audit", value: "true"),
                    URLQueryItem(name: "space", value: ""),
                    URLQueryItem(name: "__type", value: "drive"),
                    URLQueryItem(name: "__sync", value: "true"),
                    URLQueryItem(name: "refresh", value: "true")
                ]
                let data = try await get("/files/\(id)", query: items, combo: combo)
                if let parsed = Self.makeFileFromJSON(data) {
                    return parsed
                }
                BeansLogger.shared.log("网盘详情读不懂：\(String(decoding: data.prefix(160), as: UTF8.self))", level: .warn)
                throw NetdiskError.empty
            } catch {
                lastError = error
            }
        }
        BeansLogger.shared.log("网盘取直链失败：\(lastError?.localizedDescription ?? "未知")", level: .warn)
        return nil
    }

    /// 取一条可播放的直链；列表里带过就直接用
    /// 判断是不是真正能取到视频/音频数据的地址（排除"用 App 打开"那种网页链接）
    static func isStreamURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        guard host.contains("xunlei.com") || host.contains("xunleicdn.com") else { return false }
        if host.hasPrefix("pan.") || host.hasPrefix("api-pan.") || host.hasPrefix("xluser") { return false }
        let path = url.path.lowercased()
        let extOK = ["mp4", "m4v", "mov", "m3u8", "ts", "3gp", "3g2",
                     "mp3", "mp2", "m4a", "m4b", "m4r", "aac", "flac", "alac", "wav", "caf", "aiff"]
            .contains { path.hasSuffix("." + $0) }
        if path.contains("/download") || extOK { return true }
        // 有些是 .../download?fid=... 没拓展名，只要带签名参数就算
        return url.query?.contains("fid=") == true && url.query?.contains("at=") == true
    }

    /// 取当前可播的直链：每次都重新问一次，签名是新鲜的（旧链接会过期）
    func playbackURL(for file: NetdiskFile) async throws -> URL {
        let config = await NetdiskConfigStore.shared.current()
        if let fresh = try? await fileDetail(id: file.id), let direct = fresh.directURL {
            BeansLogger.shared.log(
                "网盘：拿到直链 \(direct.host ?? "?")（配置判定\(config.looksLikeStream(direct) ? "是" : "不是")视频流）",
                level: .info
            )
            return direct
        }
        if let direct = file.directURL { return direct }
        throw NetdiskError.empty
    }

    private func get(_ path: String, query: [URLQueryItem], combo: Combo) async throws -> Data {
        if combo.header != 2 {
            try await refreshIfNeeded()
        }
        guard let base = URL(string: apiBase + path) else { throw NetdiskError.badURL }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.queryItems = query
        guard let url = components?.url else { throw NetdiskError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "accept")

        switch combo.header {
        case 2:
            for (key, value) in capturedHeaders {
                let lower = key.lowercased()
                if lower == "authorization" || lower == "host" || lower == "content-length" { continue }
                request.setValue(value, forHTTPHeaderField: lower)
            }
            if let auth = capturedHeaders.first(where: { $0.key.lowercased() == "authorization" })?.value, !auth.isEmpty {
                request.setValue(auth, forHTTPHeaderField: "Authorization")
            }
        case 1:
            guard let access = token?.accessToken, !access.isEmpty else { throw NetdiskError.notAuthorized }
            request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
            request.setValue(Self.webUA, forHTTPHeaderField: "user-agent")
        default:
            guard let access = token?.accessToken, !access.isEmpty else { throw NetdiskError.notAuthorized }
            request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
            request.setValue(Self.androidUA, forHTTPHeaderField: "user-agent")
            request.setValue(deviceID, forHTTPHeaderField: "x-device-id")
            request.setValue(clientID, forHTTPHeaderField: "x-client-id")
            request.setValue("8.31.0.9726", forHTTPHeaderField: "x-client-version")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response, data)
        return data
    }

    // MARK: - 解析

    /// 详情接口的返回形状不止一种（{...} / {file:{...}} / {data:{...}}），这里做柔性解析：
    /// 递归找第一个同时带 id 和 name 的对象，按字段手工取值，避免解码失败就白屏。
    static func makeFileFromJSON(_ data: Data) -> NetdiskFile? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        guard let dict = findFileObject(object) else { return nil }
        return makeFile(from: dict)
    }

    private static func findFileObject(_ value: Any) -> [String: Any]? {
        if let dict = value as? [String: Any] {
            if dict["id"] != nil, dict["name"] != nil { return dict }
            for (_, child) in dict {
                if let found = findFileObject(child) { return found }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let found = findFileObject(child) { return found }
            }
        }
        return nil
    }

    private static func makeFile(from dict: [String: Any]) -> NetdiskFile {
        let id = (dict["id"] as? String) ?? ""
        let name = (dict["name"] as? String) ?? "未命名"
        let kind = (dict["kind"] as? String) ?? ""
        let isFolder = kind.contains("folder")

        var link: URL?
        if let medias = dict["medias"] as? [[String: Any]] {
            for media in medias {
                guard let linkDict = media["link"] as? [String: Any],
                      let urlString = linkDict["url"] as? String,
                      let url = URL(string: urlString) else { continue }
                link = url
                break
            }
        }
        if link == nil, let web = dict["web_content_link"] as? String, let url = URL(string: web), isStreamURL(url) {
            link = url
        }
        if link == nil, let links = dict["links"] as? [String: Any] {
            for (_, value) in links {
                guard let dict2 = value as? [String: Any],
                      let urlString = dict2["url"] as? String,
                      let url = URL(string: urlString), isStreamURL(url) else { continue }
                link = url
                break
            }
        }

        var size: Int64 = 0
        if let text = dict["size"] as? String, let parsed = Int64(text) {
            size = parsed
        } else if let number = dict["size"] as? NSNumber {
            size = number.int64Value
        }

        var modified: Date?
        if let text = dict["modified_time"] as? String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            modified = formatter.date(from: text)
            if modified == nil {
                let plain = ISO8601DateFormatter()
                plain.formatOptions = [.withInternetDateTime]
                modified = plain.date(from: text)
            }
        }

        return NetdiskFile(id: id, name: name, isFolder: isFolder, size: size, modified: modified, directURL: link)
    }

    private static func makeFile(_ raw: RawFile) -> NetdiskFile {
        let kind = raw.kind ?? ""
        let isFolder = kind.contains("folder")
        var link: URL?
        if let medias = raw.medias {
            for media in medias {
                if let urlString = media.link?.url, let url = URL(string: urlString) {
                    link = url
                    break
                }
            }
        }
        if link == nil, let web = raw.web_content_link, let url = URL(string: web), Self.isStreamURL(url) {
            link = url
        }
        var size: Int64 = 0
        if let rawSize = raw.size, let parsed = Int64(rawSize) {
            size = parsed
        }
        var modified: Date?
        if let text = raw.modified_time {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            modified = formatter.date(from: text)
            if modified == nil {
                let fallback = ISO8601DateFormatter()
                fallback.formatOptions = [.withInternetDateTime]
                modified = fallback.date(from: text)
            }
        }
        return NetdiskFile(
            id: raw.id,
            name: raw.name ?? "未命名",
            isFolder: isFolder,
            size: size,
            modified: modified,
            directURL: link
        )
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw NetdiskError.http(http.statusCode, text(data))
        }
    }

    private static func text(_ data: Data) -> String {
        String(data: data.prefix(300), encoding: .utf8) ?? ""
    }

    // MARK: - 响应结构

    private struct DeviceCodeResponse: Decodable {
        let device_code: String
        let user_code: String?
        let expires_in: Int?
        let interval: Int?
        let verification_url: String?
        let verification_uri_complete: String?
        let short_uri_complete: String?
    }

    private struct TokenResponse: Decodable {
        let access_token: String?
        let refresh_token: String?
        let expires_in: Int?
        let error: String?
    }

    private struct FileListResponse: Decodable {
        let files: [RawFile]?
        let next_page_token: String?
    }

    private struct RawMedia: Decodable {
        let link: RawLink?

        struct RawLink: Decodable {
            let url: String?
        }
    }

    private struct RawFile: Decodable {
        let id: String
        let name: String?
        let kind: String?
        let size: String?
        let modified_time: String?
        let web_content_link: String?
        let medias: [RawMedia]?
    }
}