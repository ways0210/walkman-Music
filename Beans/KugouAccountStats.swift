import Foundation
import Security

/// 酷狗账号的「等级 / 听歌时长」查询与上报。
///
/// 两个数字都来自同一个接口 `userinfo.user.kugou.com/v2/get_grade_info`：
/// - `d_sec`：服务端记的听歌累计秒数
/// - `p_grade`：账号等级（界面上那个 Lv.N）
///
/// 麻烦的地方是请求体要 RSA「无填充」加密后再大写 hex 塞进 `p`，
/// 并且这个请求不吃网关默认参数、也不签名，只能自己拼。
/// 主号和概念版共用同一套参数族（appid 3116 / clientver 10597），
/// 区别只在用谁的 token/userid/dfid。
enum KugouAccountStats {
    private static let gradeBase = "http://userinfo.user.kugou.com"
    private static let androidSalt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
    private static let publicKeyBase64 = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDECi0Np2UR87scwrvTr72L6oO01rBbbBPriSDFPxr3Z5syug0O24QyQO8bg27+0+4kBzTBTBOZ/WWU0WryL1JSXRTXLgFVxtzIY41Pe7lPOgsfTCn5kZcvKhYKJesKnnJDNr5/abvTGf+rHG3YRwsCHcQ08/q6ifSioBszvb3QiwIDAQAB"

    struct GradeInfo {
        var dSec: Int?
        var level: Int?
        /// 会员等级（VIP6 那个 6），接口不一定给，给了才显示
        var vipLevel: Int?
        /// 会员类型，有就顺手补进账号里，免得详情页一直显示「无」
        var vipType: Int?
        /// 会员到期时间（秒时间戳），接口给才显示
        var vipEnd: Int?
    }

    /// 只查询，不上报。
    static func query(concept: Bool) async -> GradeInfo? {
        guard let credential = credential(concept: concept), credential.isLoggedIn else { return nil }
        guard let res = await post(diffSec: nil, baseline: 0, concept: concept) else { return nil }
        return GradeInfo(
            dSec: findInt(res, keys: ["d_sec", "dSec"]),
            level: findInt(res, keys: ["p_grade", "level", "grade"]),
            vipLevel: findInt(res, keys: ["vip_level", "vipLevel", "vip_grade", "vipGrade"]),
            vipType: findInt(res, keys: ["vip_type", "vipType", "user_vip_type"]),
            vipEnd: findInt(res, keys: ["vip_end_time", "vipEndTime", "vip_expire_time"])
        )
    }

    /// 上报真实播放增量：先取服务端基线，再带 d_sec/diff_sec 报一次。
    static func report(diffSec: Int, concept: Bool) async -> GradeInfo? {
        guard diffSec > 0, let credential = credential(concept: concept), credential.isLoggedIn else { return nil }
        guard let base = await query(concept: concept) else { return nil }
        let baseline = base.dSec ?? 0
        guard let res = await post(diffSec: diffSec, baseline: baseline, concept: concept) else { return base }
        return GradeInfo(
            dSec: findInt(res, keys: ["d_sec", "dSec"]) ?? baseline + diffSec,
            level: findInt(res, keys: ["p_grade", "level", "grade"]) ?? base.level,
            vipLevel: findInt(res, keys: ["vip_level", "vipLevel", "vip_grade", "vipGrade"]) ?? base.vipLevel,
            vipType: findInt(res, keys: ["vip_type", "vipType", "user_vip_type"]) ?? base.vipType,
            vipEnd: findInt(res, keys: ["vip_end_time", "vipEndTime", "vip_expire_time"]) ?? base.vipEnd
        )
    }

    private struct Credential {
        var token: String
        var userid: String
        var mid: String
        var dfid: String
        var isLoggedIn: Bool
    }

    private static func credential(concept: Bool) -> Credential? {
        if concept {
            let auth = KugouConceptAuth.shared
            return Credential(token: auth.token, userid: auth.userId, mid: auth.mid,
                              dfid: auth.dfid, isLoggedIn: auth.isLoggedIn)
        }
        let auth = KugouMusicAuth.shared
        return Credential(token: auth.token, userid: auth.userId, mid: auth.mid,
                          dfid: auth.dfid, isLoggedIn: auth.isLoggedIn)
    }

    private static func post(diffSec: Int?, baseline: Int, concept: Bool) async -> [String: Any]? {
        guard let credential = credential(concept: concept), credential.isLoggedIn else { return nil }
        // dfid 没注册时等级接口会被拒，先确保设备号已注册
        if credential.dfid.isEmpty || credential.dfid == "-" {
            if concept {
                KugouConceptAuth.shared.prepareDevice()
            } else {
                KugouMusicAuth.shared.prepareDevice()
            }
        }
        let clienttime = Int(Date().timeIntervalSince1970)
        let userid = Int(credential.userid) ?? 0
        let plain: String
        if let diffSec {
            let md5 = ("\(baseline)\(diffSec)00").kgMD5Hex
            plain = "{\"token\":\"\(credential.token)\",\"md5\":\"\(md5)\"}"
        } else {
            plain = "{\"clienttime\":\(clienttime),\"userid\":\(userid)}"
        }
        guard let p = rsaRawRightPaddedHex(plain) else {
            BeansLogger.shared.log("账号等级：RSA 加密失败，跳过", level: .debug)
            return nil
        }
        var body: [String: Any] = [
            "mid": credential.mid,
            "type": 1,
            "uuid": "-",
            "userid": userid,
            "p": p,
            "appid": "3116",
            "clientver": "10597",
            "clienttime": clienttime,
            "key": ("3116" + androidSalt + "10597" + "\(clienttime)").kgMD5Hex,
        ]
        if let diffSec {
            body["d_sec"] = baseline
            body["diff_sec"] = diffSec
            body["y_type"] = 0
            body["m_type"] = 0
        }
        guard let url = URL(string: gradeBase + "/v2/get_grade_info?dfid=\(credential.dfid)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        request.setValue("text/plain;charset=ISO-8859-1", forHTTPHeaderField: "Content-Type")
        request.setValue("Android15-1070-10597-201-0-get_user_grade_info-wifi", forHTTPHeaderField: "User-Agent")
        request.setValue(String(format: "%07x", Int.random(in: 0...0x0FFFFFFF)), forHTTPHeaderField: "KG-THash")
        request.setValue("1", forHTTPHeaderField: "KG-Rec")
        request.setValue("1", forHTTPHeaderField: "KG-RC")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            BeansLogger.shared.log("账号等级：请求失败 概念版=\(concept ? "是" : "否")", level: .debug)
            return nil
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let err = (json["error_code"] as? Int) ?? 0
        if err != 0 {
            BeansLogger.shared.log("账号等级：error_code=\(err) 概念版=\(concept ? "是" : "否")", level: .debug)
        }
        return json
    }

    /// RSA 无填充：明文右补 0 到 128 字节，再用 `.rsaEncryptionRaw` 加密，输出大写 hex。
    private static func rsaRawRightPaddedHex(_ text: String) -> String? {
        guard let key = publicKey(),
              var plain = text.data(using: .utf8),
              plain.count <= 128 else { return nil }
        plain.append(Data(count: 128 - plain.count))
        guard let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, plain as CFData, nil) else { return nil }
        return (cipher as Data).map { String(format: "%02X", $0) }.joined()
    }

    private static func publicKey() -> SecKey? {
        guard let der = Data(base64Encoded: publicKeyBase64) else { return nil }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: 1024,
        ]
        var error: Unmanaged<CFError>?
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error)
    }

    /// 回包字段可能藏在 data 里，递归找一次。
    private static func findInt(_ object: Any?, keys: [String]) -> Int? {
        if let dict = object as? [String: Any] {
            for key in keys {
                guard let value = dict[key] else { continue }
                if let number = value as? Int { return number }
                if let text = value as? String, let number = Int(text) { return number }
                if let number = value as? NSNumber { return number.intValue }
            }
            for value in dict.values {
                if let found = findInt(value, keys: keys) { return found }
            }
        } else if let array = object as? [Any] {
            for value in array {
                if let found = findInt(value, keys: keys) { return found }
            }
        }
        return nil
    }
}
