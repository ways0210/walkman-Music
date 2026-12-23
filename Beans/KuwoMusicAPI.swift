import Foundation

/// 酷我官方取歌通道。
///
/// 酷狗、QQ、网易云都有自己的原生直链接口，酷我这边以前全靠第三方脚本，
/// 结果就是部分歌只能拿到带「酷我音乐已开启…」口播的试听片段。
/// 这里补上官方接口：先试带登录态的网页接口，再试移动端转换接口，最后试老的 anti 接口。
/// 全部失败返回 nil，交给原来的第三方音源，不影响已有行为。
final class KuwoMusicAPI {
    static let shared = KuwoMusicAPI()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    /// 主入口：拿酷我官方直链，失败返回 nil
    func songURL(rid: Int, quality: BeansAudioQuality) async -> String? {
        guard rid > 0 else { return nil }
        if let url = await webPlayURL(rid: rid) { return url }
        if let url = await mobileConvertURL(rid: rid, quality: quality) { return url }
        if let url = await antiServerURL(rid: rid, quality: quality) { return url }
        return nil
    }

    // MARK: - 1. 网页版取歌（带登录态，会员账号能拿高音质）

    private func webPlayURL(rid: Int) async -> String? {
        guard let url = URL(string: "https://www.kuwo.cn/api/v1/www/music/playUrl?mid=\(rid)&type=music&httpsStatus=1") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
        let cookie = KuwoAuth.shared.cookieHeader
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            if let token = KuwoAuth.parseCookieHeader(cookie)["kw_token"], !token.isEmpty {
                request.setValue(token, forHTTPHeaderField: "csrf")
            }
        }
        guard let root = await fetchJSON(request) else {
            PlaybackDiag.shared.log("酷我官方：网页取歌无响应")
            return nil
        }
        let data = (root["data"] as? [String: Any]) ?? root
        let text = (data["url"] as? String) ?? (root["url"] as? String)
        if let text, text.hasPrefix("http") {
            PlaybackDiag.shared.log("酷我官方：网页取歌成功")
            return normalize(text)
        }
        PlaybackDiag.shared.log("酷我官方：网页取歌无地址（code \(root["code"] ?? "-")）")
        return nil
    }

    // MARK: - 2. 移动端转换接口（不需要登录，音质可控）

    private func mobileConvertURL(rid: Int, quality: BeansAudioQuality) async -> String? {
        var components = URLComponents(string: "https://mobi.kuwo.cn/mobi.s")!
        components.queryItems = [
            URLQueryItem(name: "f", value: "web"),
            URLQueryItem(name: "source", value: "kwplayer_ar_9.3.0.0_B_jiakong_vh.apk"),
            URLQueryItem(name: "type", value: "convert_url_with_sign"),
            URLQueryItem(name: "br", value: brParameter(for: quality)),
            URLQueryItem(name: "rid", value: String(rid)),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        guard let root = await fetchJSON(request) else { return nil }
        let data = (root["data"] as? [String: Any]) ?? root
        if let text = data["url"] as? String, text.hasPrefix("http") {
            PlaybackDiag.shared.log("酷我官方：移动接口取歌成功")
            return normalize(text)
        }
        return nil
    }

    // MARK: - 3. 老 anti 接口（纯文本返回，兜底）

    private func antiServerURL(rid: Int, quality: BeansAudioQuality) async -> String? {
        var components = URLComponents(string: "https://antiserver.kuwo.cn/anti.s")!
        components.queryItems = [
            URLQueryItem(name: "type", value: "convert_url"),
            URLQueryItem(name: "format", value: quality == .lossless || quality == .hires || quality == .master ? "flac" : "mp3"),
            URLQueryItem(name: "response", value: "url"),
            URLQueryItem(name: "rid", value: "MUSIC_\(rid)"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  text.hasPrefix("http") else { return nil }
            PlaybackDiag.shared.log("酷我官方：anti 接口取歌成功")
            return normalize(text)
        } catch {
            return nil
        }
    }

    // MARK: - 工具

    private func fetchJSON(_ request: URLRequest) async -> [String: Any]? {
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            return nil
        }
    }

    private func normalize(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "\n", with: "").trimmingCharacters(in: .whitespaces)
        return text.replacingOccurrences(of: "http://", with: "https://")
    }

    private func brParameter(for quality: BeansAudioQuality) -> String {
        switch quality {
        case .standard: return "128kmp3"
        case .higher, .exhigh: return "320kmp3"
        case .lossless, .hires, .master: return "flac"
        }
    }
}