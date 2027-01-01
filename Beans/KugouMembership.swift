import Foundation

/// 酷狗会员信息（是不是会员、几级、什么时候到期）
///
/// 接口：`kugouvip.kugou.com/v1/get_union_vip`（appid 3116 / clientver 11440），
/// 参数按 android 网关那套盐签名。dfid 没注册时这个接口会直接拒，所以查之前先补一步设备注册。
/// 回包里 `vip_type` 是会员档位（6 = 超级VIP），`vip_end_time` / `svip_end_time` 是到期时间。
struct KugouMembershipInfo: Equatable {
    /// 会员名，能给中文就用中文，给不出就按档位叫 VIP
    var label: String
    /// 会员等级（vip_type 或 svip_level），没有就是 nil
    var level: Int?
    /// 到期日，只到天
    var expiry: String?
}

enum KugouMembershipService {
    private static let salt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
    private static let endpoint = "https://kugouvip.kugou.com/v1/get_union_vip"

    static func query(concept: Bool) async -> KugouMembershipInfo? {
        var token = ""
        var mid = ""
        var dfid = ""
        var userid = ""
        if concept {
            let auth = KugouConceptAuth.shared
            token = auth.token
            mid = auth.mid
            dfid = auth.dfid
            userid = auth.userId
            if dfid.isEmpty || dfid == "-" { auth.prepareDevice(); dfid = auth.dfid }
        } else {
            let auth = KugouMusicAuth.shared
            token = auth.token
            mid = auth.mid
            dfid = auth.dfid
            userid = auth.userId
            if dfid.isEmpty || dfid == "-" { auth.prepareDevice(); dfid = auth.dfid }
        }
        guard !token.isEmpty, !userid.isEmpty else { return nil }
        guard let json = await request(token: token, mid: mid, dfid: dfid, userid: userid) else { return nil }
        let data = (json["data"] as? [String: Any]) ?? [:]
        guard !data.isEmpty else { return nil }
        return parse(data)
    }

    private static func request(token: String, mid: String, dfid: String, userid: String) async -> [String: Any]? {
        let clienttime = String(Int(Date().timeIntervalSince1970))
        var params: [String: String] = [
            "dfid": dfid,
            "mid": mid,
            "uuid": "-",
            "appid": "3116",
            "clientver": "11440",
            "clienttime": clienttime,
            "token": token,
            "userid": userid,
            "busi_type": "concept",
            "product_type": "svip",
            "opt_product_types": "dvip,qvip",
        ]
        let sorted = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        params["signature"] = (salt + sorted + salt).kgMD5Hex

        var comps = URLComponents(string: endpoint)
        comps?.queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        // 这个接口不吃整罐网页 Cookie，带了反而被拒认凭证，只给设备头
        request.setValue(dfid, forHTTPHeaderField: "dfid")
        request.setValue(clienttime, forHTTPHeaderField: "clienttime")
        request.setValue(mid, forHTTPHeaderField: "mid")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        request.setValue("1", forHTTPHeaderField: "kg-rec")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue("Android15-1070-11083-46-0-DiscoveryDRADprotocol-wifi", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = int(json["error_code"]), err != 0 {
            BeansLogger.shared.log("酷狗会员：接口 error_code=\(err)", level: .debug)
            return nil
        }
        if let status = int(json["status"]), status == 0 { return nil }
        return json
    }

    private static func parse(_ data: [String: Any]) -> KugouMembershipInfo? {
        let isVip = int(data["is_vip"]) ?? 0
        let vipType = int(data["vip_type"]) ?? 0
        let svipLevel = int(data["svip_level"]) ?? 0
        let name = (data["vip_name"] as? String) ?? ""

        // 档位只认实测过的值，不认识的档位不编名字
        let label: String
        if !name.isEmpty {
            label = name
        } else if vipType == 6 {
            // 2027-01-01 真机实测：vip_type=6 / svip_level=6，官方 App 显示的是「豪华VIP」。
            // colder 那边写的是 6=超级VIP、11=豪华VIP，与实测相反，这里按实测走。
            label = "豪华VIP"
        } else {
            // 超级VIP 的档位号还没实测到，不猜名字，宁可只显示「VIP」
            label = "VIP"
        }
        guard isVip > 0 || vipType > 0 || svipLevel > 0 else { return nil }

        let level = vipType > 0 ? vipType : (svipLevel > 0 ? svipLevel : nil)
        // 到期优先看 VIP 本体，再看超级VIP、年度包、音乐包
        let rawExpiry = str(data["vip_end_time"])
            ?? str(data["svip_end_time"])
            ?? str(data["vip_y_endtime"])
            ?? str(data["m_end_time"])
        return KugouMembershipInfo(label: label, level: level, expiry: dayString(rawExpiry))
    }

    /// "2027-01-10 16:13:22" → "2027-01-10"
    private static func dayString(_ text: String?) -> String? {
        guard let text, text.count >= 10 else { return nil }
        let day = String(text.prefix(10))
        return day.contains("-") ? day : nil
    }

    private static func int(_ value: Any?) -> Int? {
        if let v = value as? Int { return v }
        if let v = value as? Double { return Int(v) }
        if let v = value as? String { return Int(v) }
        if let v = value as? NSNumber { return v.intValue }
        return nil
    }

    private static func str(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }
}
