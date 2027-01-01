import Foundation

/// 酷狗概念版的取链通道。
///
/// 和主号走的是同一个 `/v5/url`，区别只在「用哪个账号的凭证」：
/// 概念版的 token/userid/dfid 跟主号不通用，参数族也不一样
/// （pid 411、clientver 11430、lite 签名盐）。主号拿不到地址时
/// 用它再试一次，等于多一个能过会员权益判定的账号。
enum KugouConceptResolver {
    private static let gateway = "https://gateway.kugou.com"
    private static let appid = "3116"
    private static let clientver = "11430"
    private static let pid = "411"
    private static let androidSalt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
    private static let signSalt = "185672dd44712f60bb1736df5a377e82"
    private static let ua = "Android15-1070-11083-46-0-DiscoveryDRADprotocol-wifi"

    static var isReady: Bool {
        let auth = KugouConceptAuth.shared
        return auth.isLoggedIn && !auth.token.isEmpty && !auth.mid.isEmpty
    }

    static func streamURL(
        hash: String,
        albumId: String?,
        albumAudioId: String?,
        quality: BeansAudioQuality
    ) async -> String? {
        let auth = KugouConceptAuth.shared
        guard auth.isLoggedIn, !auth.token.isEmpty, !auth.mid.isEmpty else { return nil }
        let fileHash = hash.lowercased()
        let tier = qualityTier(quality)
        let clienttime = String(Int(Date().timeIntervalSince1970))
        let userid = auth.userId.isEmpty ? "0" : auth.userId

        var params: [String: String] = [
            "dfid": auth.dfid,
            "mid": auth.mid,
            "uuid": "-",
            "appid": appid,
            "clientver": clientver,
            "clienttime": clienttime,
            "token": auth.token,
            "userid": userid,
            "album_id": albumId ?? "0",
            "area_code": "1",
            "hash": fileHash,
            "ssa_flag": "is_fromtrack",
            "version": clientver,
            "page_id": "967177915",
            "quality": tier,
            "behavior": "play",
            "pid": pid,
            "cmd": "26",
            "pidversion": "3001",
            "IsFreePart": "0",
            "ppage_id": "356753938,823673182,967485191",
            "cdnBackup": "1",
            "module": "",
        ]
        if let albumAudioId, !albumAudioId.isEmpty {
            params["album_audio_id"] = albumAudioId
        }
        params["key"] = (fileHash + signSalt + appid + auth.mid + userid).kgMD5Hex
        // 签名 = MD5(盐 + 按 key 排序的 k=v 串 + 盐)
        let sorted = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        params["signature"] = (androidSalt + sorted + androidSalt).kgMD5Hex

        var components = URLComponents(string: gateway + "/v5/url")
        components?.queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        request.setValue("trackercdn.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue(auth.dfid, forHTTPHeaderField: "dfid")
        request.setValue(clienttime, forHTTPHeaderField: "clienttime")
        request.setValue(auth.mid, forHTTPHeaderField: "mid")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        request.setValue("1", forHTTPHeaderField: "kg-rec")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue(auth.cookieHeader, forHTTPHeaderField: "Cookie")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            BeansLogger.shared.log("概念版取链：请求失败", level: .debug)
            return nil
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let payload: [String: Any]
        if let arr = json["data"] as? [[String: Any]], let first = arr.first {
            payload = first
        } else if let dict = json["data"] as? [String: Any] {
            payload = dict
        } else {
            payload = json
        }
        // 试听标记：拿到了但只是试听片段，不如不放
        let trialKeys = ["trial", "is_trial", "free_part", "is_free_part"]
        for key in trialKeys {
            if let value = payload[key] as? Int, value > 0 {
                BeansLogger.shared.log("概念版取链：《…》只给试听链，不接受", level: .debug)
                return nil
            }
            if let text = payload[key] as? String, let value = Int(text), value > 0 {
                return nil
            }
        }
        for key in ["play_url", "playUrl", "url", "backup_url"] {
            if let text = payload[key] as? String, !text.isEmpty {
                let first = text.components(separatedBy: ",")[0].trimmingCharacters(in: .whitespaces)
                if first.hasPrefix("http") { return first }
            }
        }
        let status = (json["status"] as? Int) ?? 0
        let code = (json["error_code"] as? Int) ?? 0
        BeansLogger.shared.log("概念版取链：没拿到地址 status=\(status) error_code=\(code)", level: .debug)
        return nil
    }

    private static func qualityTier(_ quality: BeansAudioQuality) -> String {
        switch quality {
        case .standard: return "128k"
        case .higher, .exhigh: return "320k"
        case .lossless, .hires, .master: return "flac"
        }
    }
}
