import Foundation

/// 酷我音乐登录态。
/// 不登录的时候，酷我经常只给「带口播的试听片段」（就是那句“酷我音乐已开启…”），
/// 所以这里把网页登录拿到的 cookie 存下来，解析时带给酷我接口。
final class KuwoAuth: ObservableObject {
    static let shared = KuwoAuth()

    @Published private(set) var isLoggedIn = false
    @Published private(set) var nickname = ""

    /// 拼进 Cookie 请求头的整串 cookie
    private(set) var cookieHeader = ""

    private let cookieKey = "beans.kuwo.cookie"
    private let nickKey = "beans.kuwo.nickname"

    private init() {
        reload()
    }

    /// 从备份恢复后重新读
    func reload() {
        let cookie = UserDefaults.standard.string(forKey: cookieKey) ?? ""
        cookieHeader = cookie
        nickname = UserDefaults.standard.string(forKey: nickKey) ?? ""
        isLoggedIn = Self.hasLoginCookie(cookie)
    }

    /// 判断是不是「真的登上了」。
    /// 注意 kw_token 是酷我的 csrf 令牌，没登录也有，不能当登录凭证；
    /// 登录后才会出现 userid / user / Hm_Iuvt（用户 token，名字带随机后缀）。
    static func hasLoginCookie(_ cookie: String) -> Bool {
        guard !cookie.isEmpty else { return false }
        let dict = parseCookieHeader(cookie)
        // Hm_Iuvt_* 是酷我的匿名访客 token，没登录也会下发，绝不能当登录凭证，
        // 否则会显示「已登录」但其实一句都没登上。
        if let uid = dict["userid"], !uid.isEmpty, uid != "0" { return true }
        if let user = dict["user"], !user.isEmpty { return true }
        if let token = dict["token"], !token.isEmpty { return true }
        return false
    }

    func save(cookie: String, nickname: String?) {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.hasLoginCookie(trimmed) else { return }
        UserDefaults.standard.set(trimmed, forKey: cookieKey)
        if let nickname, !nickname.isEmpty {
            UserDefaults.standard.set(nickname, forKey: nickKey)
        }
        reload()
    }

    func logout() {
        UserDefaults.standard.removeObject(forKey: cookieKey)
        UserDefaults.standard.removeObject(forKey: nickKey)
        reload()
    }

    /// "a=1; b=2" → 字典
    static func parseCookieHeader(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        for piece in raw.split(separator: ";") {
            let part = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range = part.firstIndex(of: "=") else { continue }
            let name = String(part[part.startIndex..<range]).trimmingCharacters(in: .whitespaces)
            let value = String(part[part.index(after: range)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { result[name] = value }
        }
        return result
    }

    /// 字典 → "a=1; b=2"
    static func cookieHeader(from dict: [String: String]) -> String {
        dict.keys.sorted().map { "\($0)=\(dict[$0] ?? "")" }.joined(separator: "; ")
    }
}