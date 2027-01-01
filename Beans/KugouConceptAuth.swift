import Foundation
import UIKit

/// 酷狗概念版的账号，和「酷狗音乐」主号各自独立。
///
/// 为什么单独一份：概念版的 token、userid、dfid 跟主号不通用，
/// 风控也是按设备号绑的，混着用会一直回 20017/20028。所以这里
/// 凭证、设备身份（GUID/MID/dfid）全都另存一套，互不串号。
///
/// 扫码登录走的是同一套接口（取码 appid=1001、轮询 appid=3116），
/// 区别只在扫的是哪个 App 的码——所以登录面板上要提示用概念版扫码。
final class KugouConceptAuth: ObservableObject {
    static let shared = KugouConceptAuth()

    @Published private(set) var isLoggedIn = false
    @Published private(set) var userId = ""
    @Published private(set) var nickname = ""
    @Published private(set) var avatarURL: URL?
    @Published private(set) var vipBadge: String?

    private let defaults = UserDefaults.standard
    private let key = "beans.kugou.concept.v2"
    private var auth: [String: String] = [:]

    private let loginBase = "https://login-user.kugou.com"
    private let webSignKey = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"
    private let qrAppid = "1001"
    private let liteAppid = "3116"
    private let liteClientver = "11440"
    private let srcAppid = "2919"
    private let loginUA = "Android15-1070-11440-46-0-DiscoveryDRADProtocol-wifi"

    private init() {
        if let saved = defaults.dictionary(forKey: key) as? [String: String] {
            auth = saved
            apply(saved)
        }
    }

    // MARK: - 凭证

    var token: String { auth["token"] ?? "" }
    var mid: String { auth["KUGOU_API_MID"] ?? "" }
    var dfid: String { auth["dfid"] ?? auth["DFID"] ?? "-" }
    var guid: String { auth["KUGOU_API_GUID"] ?? "" }
    var vipType: Int { Int(auth["vipType"] ?? auth["vip_type"] ?? "0") ?? 0 }
    var hasMembership: Bool { vipType > 0 }

    var cookieHeader: String {
        var items = [
            ("userid", userId),
            ("token", token),
            ("KUGOU_API_MID", mid),
            ("dfid", dfid),
        ]
        if vipType > 0 {
            items.append(("vipType", "\(vipType)"))
            items.append(("viptype", "\(vipType)"))
        }
        return items
            .filter { !$0.1.isEmpty }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "; ")
    }

    func reloadFromDefaults() {
        if let saved = defaults.dictionary(forKey: key) as? [String: String] {
            auth = saved
            apply(saved)
        } else {
            auth = [:]
            updatePublishedState {
                self.isLoggedIn = false
                self.userId = ""
                self.nickname = ""
                self.avatarURL = nil
                self.vipBadge = nil
            }
        }
    }

    func prepareDevice() {
        var next = auth
        _ = Self.ensureDevice(&next)
        guard next != auth else { return }
        save(next)
    }

    func saveLogin(userId: String, token: String, nickname: String, avatar: String, vipType: Int) {
        var next = auth
        _ = Self.ensureDevice(&next)
        next["userid"] = userId
        next["token"] = token
        next["nickname"] = nickname
        next["avatar"] = avatar
        next["vipType"] = "\(vipType)"
        save(next)
    }

    func saveDeviceDFID(_ dfid: String) {
        guard !dfid.isEmpty, dfid != "-" else { return }
        guard auth["dfid"] != dfid else { return }
        var next = auth
        next["dfid"] = dfid
        save(next)
    }

    func updateVIPType(_ vipType: Int) {
        guard vipType > self.vipType else { return }
        var next = auth
        next["vipType"] = "\(vipType)"
        save(next)
    }

    func logout() {
        auth = [:]
        defaults.removeObject(forKey: key)
        updatePublishedState {
            self.isLoggedIn = false
            self.userId = ""
            self.nickname = ""
            self.avatarURL = nil
            self.vipBadge = nil
        }
        KugouConceptVipStore.shared.accountDidChange()
    }

    private func save(_ value: [String: String]) {
        auth = value
        defaults.set(value, forKey: key)
        apply(value)
    }

    private func apply(_ value: [String: String]) {
        let nextUserId = (value["userid"] ?? value["user_id"] ?? "").filter(\.isNumber)
        let token = value["token"] ?? ""
        let nextIsLoggedIn = !nextUserId.isEmpty && !token.isEmpty
        let nextNickname = value["nickname"]?.removingPercentEncoding ?? value["nickname"] ?? ""
        let nextAvatarURL = URL(string: value["avatar"] ?? "")
        let vip = Int(value["vipType"] ?? value["vip_type"] ?? "0") ?? 0
        updatePublishedState {
            if self.userId != nextUserId { self.userId = nextUserId }
            if self.isLoggedIn != nextIsLoggedIn { self.isLoggedIn = nextIsLoggedIn }
            if self.nickname != nextNickname { self.nickname = nextNickname }
            if self.avatarURL != nextAvatarURL { self.avatarURL = nextAvatarURL }
            let nextBadge = vip > 0 ? "VIP" : nil
            if self.vipBadge != nextBadge { self.vipBadge = nextBadge }
        }
    }

    private func updatePublishedState(_ update: @escaping () -> Void) {
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.sync(execute: update)
        }
    }

    // MARK: - 扫码登录

    struct QRLogin: Equatable {
        let key: String
        let url: String
    }

    func fetchQR() async throws -> QRLogin {
        prepareDevice()
        let qrcodeText = "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=\(liteAppid)&"
        let json = try await loginRequest(
            path: "/v2/qrcode",
            params: [
                "appid": qrAppid,
                "type": "1",
                "plat": "4",
                "qrcode_txt": qrcodeText,
                "srcappid": srcAppid,
            ]
        )
        // 酷狗把二维码放在 data 里（顶层只有 data/status/error_code），
        // 只查顶层会永远显示「接口没回 qrcode」。
        let payload = (json["data"] as? [String: Any]) ?? json
        let key = Self.deepString(payload, names: ["qrcode", "qrkey", "key"])
        guard !key.isEmpty else {
            let code = Self.deepInt(json, names: ["error_code", "errcode"])
            throw KugouConceptError.message(code != 0 ? "取二维码失败（error_code \(code)）" : "取二维码失败：接口没回 qrcode")
        }
        return QRLogin(key: key, url: "https://h5.kugou.com/apps/loginQRCode/html/index.html?qrcode=\(key)")
    }

    /// 轮询扫码结果。成功时直接保存凭证（同主号那套字段），并注册设备拿 dfid。
    func pollQR(key: String) async throws -> KugouMusicAPI.QRState {
        let json = try await loginRequest(
            path: "/v2/get_userinfo_qrcode",
            params: [
                "plat": "4",
                "appid": liteAppid,
                "srcappid": srcAppid,
                "qrcode": key,
            ]
        )
        // 状态在 data.status：0 过期 / 1 等待 / 2·3 已扫 / 4 成功
        let data = (json["data"] as? [String: Any]) ?? [:]
        let status = Self.deepInt(data, names: ["status", "code"])
        let token = Self.deepString(data, names: ["token"])
        let userId = Self.deepString(data, names: ["userid", "user_id", "uid"]).filter(\.isNumber)
        if !token.isEmpty, !userId.isEmpty {
            let nick = Self.deepString(data, names: ["nickname", "nick_name", "username"])
            let avatar = Self.deepString(data, names: ["pic", "avatar", "user_pic", "sizable_avatar"])
            let vip = Self.deepInt(data, names: ["vip_type", "vipType"])
            let dfid = Self.deepString(data, names: ["dfid"])
            saveLogin(userId: userId, token: token, nickname: nick, avatar: avatar, vipType: vip)
            if !dfid.isEmpty, dfid != "-" { saveDeviceDFID(dfid) }
            let name = nick.isEmpty ? "酷狗概念版用户 \(userId)" : nick
            KugouConceptVipStore.shared.loginFinished()
            return .success(name)
        }
        switch status {
        case 0:
            return .expired
        case 1:
            return .waiting
        case 2, 3:
            return .scanned
        default:
            let code = Self.deepInt(json, names: ["error_code", "errcode"])
            if code != 0 { return .error("概念版扫码失败（error_code \(code)）") }
            return .waiting
        }
    }

    /// 登录/轮询共用的网关请求：默认参数 + web 签名（MD5(盐+排序串+盐)）。
    private func loginRequest(path: String, params: [String: String]) async throws -> [String: Any] {
        prepareDevice()
        let clienttime = String(Int(Date().timeIntervalSince1970))
        var all: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": liteAppid,
            "clientver": liteClientver,
            "clienttime": clienttime,
        ]
        for (k, v) in params { all[k] = v }
        let sorted = all.keys.sorted().map { "\($0)=\(all[$0] ?? "")" }.joined()
        all["signature"] = (webSignKey + sorted + webSignKey).kgMD5Hex

        var components = URLComponents(string: loginBase + path)
        components?.queryItems = all.keys.sorted().map { URLQueryItem(name: $0, value: all[$0]) }
        guard let url = components?.url else {
            throw KugouConceptError.message("概念版请求地址构造失败")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(dfid, forHTTPHeaderField: "dfid")
        request.setValue(clienttime, forHTTPHeaderField: "clienttime")
        request.setValue(mid, forHTTPHeaderField: "mid")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        request.setValue("1", forHTTPHeaderField: "kg-rec")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue(loginUA, forHTTPHeaderField: "User-Agent")
        request.setValue("login-user.kugou.com", forHTTPHeaderField: "x-router")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw KugouConceptError.message("概念版登录接口连不上")
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    // MARK: - 设备身份（只给概念版用）

    @discardableResult
    static func ensureDevice(_ obj: inout [String: String]) -> [String: String] {
        let guid = obj["KUGOU_API_GUID"] ?? UUID().uuidString
        obj["KUGOU_API_GUID"] = guid
        // mid 口径：MD5(guid) 前 15 位 hex 转十进制（约 18 位）。
        // 旧写法完整 MD5 转十进制有 39 位，超长会被上游判成失效。
        obj["KUGOU_API_MID"] = obj["KUGOU_API_MID"] ?? calculateMid(seed: guid)
        obj["KUGOU_API_MAC"] = obj["KUGOU_API_MAC"] ?? randomString(12)
        obj["KUGOU_API_DEV"] = obj["KUGOU_API_DEV"] ?? randomString(16)
        return obj
    }

    private static func calculateMid(seed: String) -> String {
        let hex = Data(seed.utf8).md5Hex()
        let prefix = String(hex.prefix(15))
        if let value = UInt64(prefix, radix: 16) { return "\(value)" }
        return hex
    }

    private static func randomString(_ length: Int) -> String {
        let chars = Array("1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    /// 递归找字段。酷狗大多数接口把结果包在 data 里，
    /// 只在顶层找会一直「接口没回 xxx」，所以这里按主号那套递归口径取。
    static func deepValue(_ obj: Any, names: [String]) -> Any? {
        let wanted = Set(names.map { $0.lowercased() })
        func walk(_ value: Any) -> Any? {
            if let dict = value as? [String: Any] {
                for (key, child) in dict where wanted.contains(key.lowercased()) { return child }
                for child in dict.values {
                    if let found = walk(child) { return found }
                }
            } else if let array = value as? [Any] {
                for child in array {
                    if let found = walk(child) { return found }
                }
            }
            return nil
        }
        return walk(obj)
    }

    static func deepString(_ json: [String: Any], names: [String]) -> String {
        guard let value = deepValue(json, names: names) else { return "" }
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    static func deepInt(_ json: [String: Any], names: [String]) -> Int {
        guard let value = deepValue(json, names: names) else { return 0 }
        if let intValue = value as? Int { return intValue }
        if let doubleValue = value as? Double { return Int(doubleValue) }
        if let text = value as? String { return Int(text) ?? 0 }
        if let number = value as? NSNumber { return number.intValue }
        return 0
    }
}

enum KugouConceptError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}
