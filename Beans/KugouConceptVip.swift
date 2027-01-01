import Foundation
import Combine

/// 酷狗概念版「听歌领会员」。
///
/// 规则：用概念版账号每天听够一段时间（公开口径 3 分钟，实际以官方回包为准），
/// 就能领 1 天会员。所以这个模块干三件事：记本地真实播放时长、上报打卡、
/// 调领取接口。
///
/// 账本按概念版 userid 分开记：今日已领、自动领取冷却、本地听歌秒数各算各的。
/// 换号时不能沿用上一个号的「今天领过了」，否则新号永远领不到。
///
/// 所有请求都走概念版自己的凭证和设备号（dfid 没注册会回 20017），
/// 所以登录完要先把设备注册掉。
final class KugouConceptVipStore: ObservableObject {
    static let shared = KugouConceptVipStore()

    /// 达标参考秒数：公开口径 3 分钟，实际门槛以官方回包为准。
    static let targetSeconds = 180
    private static let autoCooldown: TimeInterval = 30 * 60

    @Published private(set) var todaySeconds: Double = 0
    @Published private(set) var claimedToday = false
    @Published private(set) var monthClaimedDays: Int?
    @Published private(set) var busy = false
    @Published private(set) var message = ""

    /// 自动领取开关（默认开）
    @Published var autoClaimEnabled: Bool {
        didSet {
            defaults.set(autoClaimEnabled, forKey: Self.autoKey)
            if autoClaimEnabled { maybeAutoClaim(reason: "打开自动领取") }
        }
    }

    private static let autoKey = "beans.kugou.concept.autoClaim"
    private static let ledgerKey = "beans.kugou.concept.ledger.v1"

    private let defaults = UserDefaults.standard
    private var ledger: [String: [String: Any]] = [:]
    private var lastMixsongid: Int = 0
    private var lastPersistAt: TimeInterval = 0

    private init() {
        autoClaimEnabled = (defaults.object(forKey: Self.autoKey) as? Bool) ?? true
        if let saved = defaults.dictionary(forKey: Self.ledgerKey) as? [String: [String: Any]] {
            ledger = saved
        }
        reloadAccount()
    }

    // MARK: - 对外状态

    var isLoggedIn: Bool { KugouConceptAuth.shared.isLoggedIn }
    var reachedTarget: Bool { todaySeconds >= Double(Self.targetSeconds) }
    var targetText: String { "\(Self.targetSeconds / 60) 分钟" }
    var progressText: String {
        let used = Int(todaySeconds)
        let minutes = used / 60
        let seconds = used % 60
        return "今日听歌 \(minutes) 分 \(seconds) 秒 / \(Self.targetSeconds / 60) 分钟"
    }

    // MARK: - 播放计时

    /// 播放器每 0.2 秒会调一次：这里只做内存累加，15 秒才落盘一次，
    /// 不跟着播放进度疯狂写 UserDefaults。
    func noteListening(_ seconds: Double, mixsongid: Int? = nil) {
        guard seconds > 0, isLoggedIn else { return }
        rollDayIfNeeded()
        todaySeconds += seconds
        if let mixsongid, mixsongid > 0 { lastMixsongid = mixsongid }
        let now = Date().timeIntervalSince1970
        if now - lastPersistAt >= 15 {
            lastPersistAt = now
            saveAccount()
            publish()
        }
        if todaySeconds >= Double(Self.targetSeconds) {
            maybeAutoClaim(reason: "听歌达标")
        }
    }

    // MARK: - 换号 / 登录

    func loginFinished() {
        lastMixsongid = 0
        reloadAccount()
        message = "已登录概念版，听够 \(targetText)就能领会员"
        Task { await refreshFromServer() }
    }

    func accountDidChange() {
        lastMixsongid = 0
        reloadAccount()
        message = ""
    }

    // MARK: - 领取

    func claim() {
        guard isLoggedIn else {
            message = "先扫码登录酷狗概念版，再听歌领会员"
            return
        }
        guard !busy else { return }
        busy = true
        message = "正在领取…"
        Task {
            let result = await performClaim()
            await MainActor.run {
                self.busy = false
                self.message = result
                if result.contains("领到") || result.contains("已经领过") {
                    self.claimedToday = true
                    self.saveAccount()
                }
                self.publish()
            }
            await self.refreshFromServer()
        }
    }

    /// 自动领取：启动、进会员页、听歌达标时调；今日已领、冷却中直接跳过。
    func maybeAutoClaim(reason: String) {
        guard autoClaimEnabled, isLoggedIn, reachedTarget, !claimedToday, !busy else { return }
        let lastAttempt = (account()["lastAuto"] as? Double) ?? 0
        if lastAttempt > 0, Date().timeIntervalSince1970 - lastAttempt < Self.autoCooldown { return }
        busy = true
        Task {
            let result = await performClaim()
            await MainActor.run {
                self.busy = false
                self.message = result
                if result.contains("领到") || result.contains("已经领过") {
                    self.claimedToday = true
                } else {
                    self.setAccountValue(Date().timeIntervalSince1970, key: "lastAuto")
                }
                self.saveAccount()
                self.publish()
            }
            BeansLogger.shared.log("概念版会员：自动领取（\(reason)）结果=\(result)", level: .info)
        }
    }

    /// 从服务端拉当月已领记录，顺便校正「今天是否已领」。
    func refreshFromServer() async {
        guard isLoggedIn else { return }
        guard let result = await send(
            path: "/youth/v1/activity/get_month_vip_record",
            query: ["latest_limit": "100"],
            method: "GET"
        ) else { return }
        let record = Self.monthDays(result.json)
        await MainActor.run {
            if let record {
                self.monthClaimedDays = record.days
                if record.claimedToday, !self.claimedToday {
                    self.claimedToday = true
                    self.saveAccount()
                }
            }
            self.publish()
        }
    }

    private func performClaim() async -> String {
        guard KugouConceptAuth.shared.isLoggedIn else { return "概念版没登录" }
        // 先打卡：让服务端知道今天确实在听歌
        if lastMixsongid > 0 {
            _ = await send(
                path: "/youth/v2/report/listen_song",
                query: ["clientver": "10566"],
                method: "POST",
                body: ["mixsongid": lastMixsongid]
            )
        }
        let receive = await send(
            path: "/youth/v1/recharge/receive_vip_listen_song",
            query: ["source_id": "90139", "receive_day": Self.todayKey()],
            method: "POST",
            form: true
        )
        guard let receive else { return "领取请求没通，稍后再试" }
        // err 131001 就是「今天已经领过」，不管外层 status 怎么写都按已领处理
        if receive.err == 131001 { return "今天已经领过啦，明天再来" }
        if !receive.ok {
            return "领取没成功（err=\(receive.err)\(receive.msg.isEmpty ? "" : "：\(receive.msg)")），详情看日志「概念版会员」"
        }
        // 领到一天之后再试着升级成畅听；这一步失败不推翻已经领到的
        _ = await send(
            path: "/youth/v1/listen_song/upgrade_vip_reward",
            query: ["kugouid": KugouConceptAuth.shared.userId, "ad_type": "1"],
            method: "POST",
            form: true
        )
        return receive.err == 131001 ? "今天已经领过啦，明天再来" : "领到 1 天会员了"
    }

    // MARK: - 网关（概念版 lite 族）

    struct ConceptResult {
        var json: [String: Any]
        var status: Int
        var err: Int
        var msg: String
        var ok: Bool
    }

    private static let gateway = "https://gateway.kugou.com"
    private static let androidSalt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
    private static let ua = "Android15-1070-11083-46-0-DiscoveryDRADprotocol-wifi"

    private func send(
        path: String,
        query: [String: String],
        method: String,
        body: [String: Any]? = nil,
        form: Bool = false
    ) async -> ConceptResult? {
        let auth = KugouConceptAuth.shared
        auth.prepareDevice()
        let clienttime = String(Int(Date().timeIntervalSince1970))
        var params: [String: String] = [
            "dfid": auth.dfid,
            "mid": auth.mid,
            "uuid": "-",
            "appid": "3116",
            "clientver": "11440",
            "clienttime": clienttime,
            "token": auth.token,
            "userid": auth.userId,
        ]
        for (k, v) in query { params[k] = v }
        let bodyData = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        var signed = Data(Self.androidSalt.utf8)
        signed.append(Data(params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined().utf8))
        signed.append(bodyData ?? Data())
        signed.append(Data(Self.androidSalt.utf8))
        params["signature"] = signed.md5Hex()

        var components = URLComponents(string: Self.gateway + path)
        components?.queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 12
        request.httpBody = bodyData
        request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        request.setValue(auth.dfid, forHTTPHeaderField: "dfid")
        request.setValue(clienttime, forHTTPHeaderField: "clienttime")
        request.setValue(auth.mid, forHTTPHeaderField: "mid")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        request.setValue("1", forHTTPHeaderField: "kg-rec")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue(auth.cookieHeader, forHTTPHeaderField: "Cookie")
        if form {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else if bodyData != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            BeansLogger.shared.log("概念版会员：\(path) 请求失败", level: .debug)
            return nil
        }
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        let status = (json["status"] as? Int) ?? 0
        var err = (json["error_code"] as? Int) ?? (json["errcode"] as? Int) ?? 0
        var msg = (json["error_msg"] as? String) ?? (json["msg"] as? String) ?? ""
        if let inner = json["data"] as? [String: Any] {
            if err == 0 { err = (inner["error_code"] as? Int) ?? 0 }
            if msg.isEmpty { msg = (inner["error_msg"] as? String) ?? (inner["msg"] as? String) ?? "" }
        }
        // err 131001 = 今日已领，算成功态
        let ok = http == 200 && status == 1 && (err == 0 || err == 131001)
        BeansLogger.shared.log(
            "概念版会员：\(path) http=\(http) status=\(status) err=\(err) 成功=\(ok ? "是" : "否")\(msg.isEmpty ? "" : " msg=\(msg)")",
            level: .info
        )
        return ConceptResult(json: json, status: status, err: err, msg: msg, ok: ok)
    }

    // MARK: - 账本

    private var accountId: String {
        let id = KugouConceptAuth.shared.userId
        return id.isEmpty ? "anonymous" : id
    }

    private func account() -> [String: Any] { ledger[accountId] ?? [:] }

    private func setAccountValue(_ value: Any, key: String) {
        var item = ledger[accountId] ?? [:]
        item[key] = value
        ledger[accountId] = item
    }

    private func reloadAccount() {
        rollDayIfNeeded()
        let item = account()
        if let number = item["seconds"] as? Double {
            todaySeconds = number
        } else {
            todaySeconds = Double(item["seconds"] as? Int ?? 0)
        }
        claimedToday = (item["claimed"] as? Bool) ?? false
        monthClaimedDays = item["month"] as? Int
        publish()
    }

    private func rollDayIfNeeded() {
        guard isLoggedIn else { return }
        let today = Self.todayKey()
        if (account()["day"] as? String) != today {
            var item = ledger[accountId] ?? [:]
            item["day"] = today
            item["seconds"] = 0
            item["claimed"] = false
            item["lastAuto"] = 0
            ledger[accountId] = item
            save()
        }
    }

    private func saveAccount() {
        setAccountValue(todaySeconds, key: "seconds")
        setAccountValue(claimedToday, key: "claimed")
        if let days = monthClaimedDays { setAccountValue(days, key: "month") }
        save()
    }

    private func save() { defaults.set(ledger, forKey: Self.ledgerKey) }

    private func publish() {
        if Thread.isMainThread {
            objectWillChange.send()
        } else {
            DispatchQueue.main.async { self.objectWillChange.send() }
        }
    }

    private static func todayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// 从当月记录回包里数本月有几天、今天是否已在里面。
    private static func monthDays(_ json: [String: Any]) -> (days: Int, claimedToday: Bool)? {
        let calendar = Calendar(identifier: .gregorian)
        let monthFormatter = DateFormatter()
        monthFormatter.calendar = calendar
        monthFormatter.locale = Locale(identifier: "en_US_POSIX")
        monthFormatter.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        monthFormatter.dateFormat = "yyyy-MM"
        let month = monthFormatter.string(from: Date())

        let dayFormatter = DateFormatter()
        dayFormatter.calendar = calendar
        dayFormatter.locale = monthFormatter.locale
        dayFormatter.timeZone = monthFormatter.timeZone
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let today = dayFormatter.string(from: Date())

        var found = Set<String>()
        var sawRecord = false
        func walk(_ object: Any?) {
            if let dict = object as? [String: Any] {
                for key in ["date", "day", "receive_day", "record_date", "create_time",
                            "createtime", "time", "timestamp", "receive_time"] {
                    guard let value = dict[key] else { continue }
                    if let text = value as? String, text.count >= 10 {
                        let day = String(text.prefix(10))
                        if day.hasPrefix(month) {
                            found.insert(day)
                            sawRecord = true
                        }
                    } else if let number = value as? NSNumber, number.doubleValue > 1_000_000_000 {
                        var stamp = number.doubleValue
                        if stamp > 10_000_000_000 { stamp /= 1000 }
                        let day = dayFormatter.string(from: Date(timeIntervalSince1970: stamp))
                        if day.hasPrefix(month) {
                            found.insert(day)
                            sawRecord = true
                        }
                    }
                }
                for value in dict.values { walk(value) }
            } else if let array = object as? [Any] {
                for value in array { walk(value) }
            }
        }
        walk(json)
        if sawRecord { return (found.count, found.contains(today)) }
        for key in ["days", "day_count", "receive_days"] {
            if let value = json[key] as? Int { return (value, false) }
        }
        return nil
    }
}
