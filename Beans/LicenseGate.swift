import SwiftUI
import UIKit
import Foundation

/// 设备授权闸门。
///
/// 只做一件事：启动时问一句服务器「这台设备准不准」，不准就挡在门口。
/// 防的是「下载成品包改个名字再发出去」那种，不是防会改代码的人。
/// 断网不锁死：授权过的设备在宽限期内离线照样能用。
@MainActor
final class LicenseGate: ObservableObject {
    static let shared = LicenseGate()

    /// 被挡在门外的具体原因，决定屏幕上的说法
    enum Denial: Equatable {
        /// 名单里没有这台设备
        case unknown
        /// 授权到期（带上到期日）
        case expired(String?)
        /// 被停用
        case blocked
        /// 名单里的日期写错了
        case badDate
        /// 连不上服务器
        case offline
        /// 这台设备的试用已经用过了，等卡密
        case trialUsed
        /// 卡密填错了
        case codeInvalid
        /// 卡密已经被别的设备激活了
        case codeUsed
        /// 输错太多次，被服务端暂时挡了
        case tooMany
    }

    enum Phase: Equatable {
        case checking
        case granted
        /// 试用中，带着到期时刻；试用期间能试听，但下载锁着
        case trial(Date)
        case denied(Denial)
    }

    /// 作者联系方式，显示在授权页底部和到期提示里
    static let contactEmail = "ways0210@qq.com"
    static let contactGroup = "939452117"

    @Published private(set) var phase: Phase = .checking {
        didSet { LicenseDownloadFlag.shared.update(grantedSnapshot) }
    }

    /// 只有正式授权才算数，试用一律不给下载（不依赖 Date，供快照使用）
    private var grantedSnapshot: Bool {
        if case .granted = phase { return true }
        return false
    }
    /// 第一次授权成功的时间
    @Published private(set) var grantedAt: Date?
    /// 服务端返回的到期日，nil 表示永久
    @Published private(set) var expiryDate: String?
    /// 这台机现在用的是哪张卡密（明文），卡片上脱敏显示、点一下能复制
    @Published private(set) var activeCode: String?

    /// 校验服务地址（卡密 + 试用 + 老白名单转发，都在这个 Worker 里）
    /// 校验地址：不写明文，运行时按十六进制拼回来，避免直接 strings 搜到域名
    private let endpoint: String = LicenseGate.deobfuscate(
        "68747470733a2f2f77697370792d6172742d3131336273757368656e74696e672d636172646b65792e77617973303532302e776f726b6572732e6465762f636865636b"
    )

    /// 十六进制常量还原成字符串
    static func deobfuscate(_ hex: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            if let value = UInt8(hex[index..<next], radix: 16) { bytes.append(value) }
            index = next
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private let grantedAtKey = "beans.license.grantedAt"
    /// 第一次授权成功的时间，只用来显示
    private let firstGrantedAtKey = "beans.license.firstGrantedAt"
    /// 服务端给的到期日（yyyy-MM-dd），空表示永久
    private let untilKey = "beans.license.until"
    /// 试用到什么时候（ISO 时间串），断网时按它判断还能不能用
    private let trialUntilKey = "beans.license.trialUntil"
    /// 现在用的这张卡密，换设备时靠它找回
    private let activeCodeKey = "beans.license.cardCode"
    /// 试用说明只在第一次进试用时弹一次
    private let trialNoticeKey = "beans.license.trialNoticeShown"

    /// 第一次进试用时弹一次「试用能做什么、不能做什么」
    @Published var showTrialNotice = false
    /// 授权之后离线也能用多少天，避免断网把自己关在门外
    private let graceDays: Double = 3

    /// 试用到期的时刻
    @Published private(set) var trialUntil: Date?

    /// 本地还有效的授权记录（启动时用来判断要不要等网络）
    private(set) var hasLocalGrant: Bool = false

    var deviceCode: String { DeviceIdentity.userID }

    /// 地址还没填之前一律放行，避免自己把自己锁在门外
    private var isConfigured: Bool {
        !endpoint.contains("REPLACE-WITH")
    }

    var isBlocking: Bool {
        guard isConfigured else { return false }
        switch phase {
        case .granted:
            return false
        case .trial(let until):
            // 试用时间一到就自动回到门口，不用等下一次联网
            return Date() >= until
        case .checking, .denied:
            return true
        }
    }

    /// 现在是不是试用期（能听、不能下载）
    var isTrial: Bool {
        if case .trial(let until) = phase { return Date() < until }
        return false
    }

    /// 能不能下载：只有正式授权才放行，试用期一律不给
    var canDownload: Bool {
        guard isConfigured else { return true }
        if EnvGuard.looksTampered { return false }
        if case .granted = phase { return true }
        return false
    }

    /// 试用还剩多少（给界面显示）
    var trialRemainingText: String {
        guard let until = trialUntil else { return "—" }
        let seconds = until.timeIntervalSinceNow
        if seconds <= 0 { return "已结束" }
        let minutes = Int(seconds / 60)
        let hours = minutes / 60
        if hours > 0 { return "\(hours) 小时 \(minutes % 60) 分" }
        return "\(minutes) 分"
    }

    private init() {
        grantedAt = UserDefaults.standard.object(forKey: firstGrantedAtKey) as? Date
        expiryDate = UserDefaults.standard.string(forKey: untilKey)
        activeCode = UserDefaults.standard.string(forKey: activeCodeKey)
        // 授权过的老用户一开 App 就直接放行，不闪一下授权页、也不用等网络
        if let stamp = UserDefaults.standard.object(forKey: grantedAtKey) as? Date,
           Date().timeIntervalSince(stamp) < graceDays * 86400 {
            hasLocalGrant = true
            phase = .granted
            return
        }
        // 试用没过期的，断网也照样能进，只是下载锁着
        if let text = UserDefaults.standard.string(forKey: trialUntilKey),
           let date = Self.parseISO(text),
           date > Date() {
            trialUntil = date
            phase = .trial(date)
        }
        // init 里给 phase 赋值不触发 didSet，这里补一次快照，免得试用期网盘下载漏拦
        LicenseDownloadFlag.shared.update(grantedSnapshot)
    }

    func start() async {
        await refresh()
    }

    func refresh(code: String? = nil) async {
        guard isConfigured else { return }

        guard var components = URLComponents(string: endpoint) else {
            phase = .denied(.offline)
            return
        }
        var items = [
            URLQueryItem(name: "device", value: deviceCode),
            // 指纹只是兜底：重装后设备码会变（换签名证书时钥匙串读不到），凭它接着算原来的试用/授权
            URLQueryItem(name: "fp", value: DeviceIdentity.fingerprint)
        ]
        if !DeviceIdentity.modelCode.isEmpty {
            items.append(URLQueryItem(name: "model", value: DeviceIdentity.modelCode))
        }
        if let code {
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                items.append(URLQueryItem(name: "code", value: trimmed))
            }
        }
        components.queryItems = items
        guard let url = components.url else {
            phase = .denied(.offline)
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let payload = try? JSONDecoder().decode(Payload.self, from: data)
            else {
                phase = .denied(.offline)
                return
            }
            if payload.ok {
                // 试用：能进，但下载锁着；不写正式授权时间，免得把试用当正版
                if payload.trial == true, let text = payload.trialUntil, let date = Self.parseISO(text) {
                    trialUntil = date
                    UserDefaults.standard.set(text, forKey: trialUntilKey)
                    UserDefaults.standard.removeObject(forKey: grantedAtKey)
                    grantedAt = nil
                    expiryDate = nil
                    hasLocalGrant = false
                    phase = .trial(date)
                    if !UserDefaults.standard.bool(forKey: trialNoticeKey) {
                        UserDefaults.standard.set(true, forKey: trialNoticeKey)
                        showTrialNotice = true
                    }
                    return
                }
                // 记一笔时间，之后离线也能续上
                let now = Date()
                UserDefaults.standard.set(now, forKey: grantedAtKey)
                if UserDefaults.standard.object(forKey: firstGrantedAtKey) == nil {
                    UserDefaults.standard.set(now, forKey: firstGrantedAtKey)
                }
                grantedAt = UserDefaults.standard.object(forKey: firstGrantedAtKey) as? Date
                expiryDate = payload.until
                if let cardCode = payload.code, !cardCode.isEmpty {
                    activeCode = cardCode
                    UserDefaults.standard.set(cardCode, forKey: activeCodeKey)
                }
                if let until = payload.until, !until.isEmpty {
                    UserDefaults.standard.set(until, forKey: untilKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: untilKey)
                }
                // 转正之后试用记录就没用了
                trialUntil = nil
                UserDefaults.standard.removeObject(forKey: trialUntilKey)
                hasLocalGrant = true
                phase = .granted
                return
            }
            // 输卡密失败时，别把原本有效的授权给弄没了
            if case .granted = phase {
                switch payload.reason {
                case "code_invalid", "code_used":
                    return
                default:
                    break
                }
            }
            switch payload.reason {
            case "expired":
                phase = .denied(.expired(payload.until))
            case "blocked":
                phase = .denied(.blocked)
            case "baddate":
                phase = .denied(.badDate)
            case "trial_used":
                phase = .denied(.trialUsed)
            case "code_invalid":
                phase = .denied(.codeInvalid)
            case "code_used":
                phase = .denied(.codeUsed)
            case "too_many":
                phase = .denied(.tooMany)
            default:
                phase = .denied(.unknown)
            }
            // 被拒就把本地的授权时间清掉，免得下次断网启动又被放行
            UserDefaults.standard.removeObject(forKey: grantedAtKey)
            hasLocalGrant = false
        } catch {
            if phase == .granted { return }
            // 试用没过期的，断网也让人先听着
            if case .trial(let until) = phase, Date() < until { return }
            if let text = UserDefaults.standard.string(forKey: trialUntilKey),
               let date = Self.parseISO(text), date > Date() {
                trialUntil = date
                phase = .trial(date)
                return
            }
            phase = .denied(.offline)
        }
    }

    /// 只用来「输一张卡密试试」：试用中也随时能激活，输错了不把手上能用的状态弄没。
    /// 返回 nil 表示成功，否则是给用户看的一句话。
    func activate(code: String) async -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "卡密是空的" }

        let previous = phase
        let previousTrial = trialUntil
        let previousGranted = hasLocalGrant

        await refresh(code: trimmed)

        if case .granted = phase {
            // 服务端没把码返回来时，用刚输入的那张兜底，保证卡片上一直能复制
            if activeCode == nil || activeCode?.isEmpty == true {
                activeCode = trimmed.uppercased()
                UserDefaults.standard.set(trimmed.uppercased(), forKey: activeCodeKey)
            }
            return nil
        }

        guard case .denied(let why) = phase else { return nil }
        switch why {
        case .codeInvalid, .codeUsed, .offline, .tooMany:
            // 试用中、已授权的，别因为输错一张码就掉状态
            phase = previous
            trialUntil = previousTrial
            hasLocalGrant = previousGranted
        default:
            break
        }
        return Self.hint(for: why)
    }

    /// 卡密那条路的小白文案
    static func hint(for why: Denial) -> String {
        switch why {
        case .codeInvalid: return "卡密不对，检查有没有多输或漏输（O 和 0、I 和 1 要分清）"
        case .codeUsed: return "这张卡密已经在别的设备上激活过了，一张卡只能一台机"
        case .offline: return "连不上授权服务器，检查下网络再试"
        case .expired: return "输入的那张卡已经过期了"
        case .blocked: return "这台设备已被停用"
        case .badDate: return "服务器那边日期填错了，找作者改一下"
        case .trialUsed: return "这台设备的试用已经用完了"
        case .tooMany: return "输错次数太多，过一会儿再试"
        case .unknown: return "没查到结果，稍后再试一次"
        }
    }

    /// Worker 给的是带毫秒的 ISO 时间，两种都试一下
    static func parseISO(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    private struct Payload: Decodable {
        let ok: Bool
        let reason: String?
        let until: String?
        let trial: Bool?
        let trialUntil: String?
        let trialUsed: Bool?
        /// 这张机现在用的卡密（显示格式），服务端会给回来
        let code: String?
    }
}

/// 给不能 await 的地方（网盘下载队列）用的授权快照，内部加锁，跨线程读都安全。
final class LicenseDownloadFlag {
    static let shared = LicenseDownloadFlag()
    private let lock = NSLock()
    private var value = true

    var allowed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func update(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// 卡密闸门：文案与错误放在非隔离的地方，队列和界面都能直接用
enum DownloadLock {
    static let needCardKeyTip = "试用中不能下载，输入卡密激活后才能用"

    /// 队列被卡密挡住时的错误：下载中心认它就说「要卡密」，不说「下载失败」
    struct Locked: LocalizedError {
        var errorDescription: String? { DownloadLock.needCardKeyTip }
    }
}

extension LicenseGate {
    /// 队列内部判断用：不弹提示，由界面统一说
    @MainActor
    static var downloadGateOpen: Bool {
        // 挂着调试器 / 包被重打过，一律当没授权
        let ok = shared.canDownload && !EnvGuard.looksTampered
        LicenseDownloadFlag.shared.update(ok)
        return ok
    }

    /// 下载前的总闸。不给下的时候顺手弹一句统一提示，调用处只负责 return。
    @MainActor
    @discardableResult
    static func allowDownload() -> Bool {
        let ok = downloadGateOpen
        if !ok {
            ToastCenter.shared.show(DownloadLock.needCardKeyTip, duration: 3)
        }
        return ok
    }
}

/// 没授权时挡在最前面的那一屏
struct LicenseGateView: View {
    @ObservedObject var gate: LicenseGate
    @State private var working = false
    @State private var copied = false
    /// 到期那个提示只自动弹一次，别每次重绘都弹
    @State private var expiredAlertShown = false
    @State private var showExpiredAlert = false
    /// 刚复制了哪一项，用来把图标变成对勾
    @State private var copiedField: String?
    @State private var copyFailedHint: String?
    /// 用户在授权页输入的卡密
    @State private var cardCode = ""

    private var denial: LicenseGate.Denial? {
        if case .denied(let why) = gate.phase { return why }
        // 试用到期但还没重新问服务器时，也要说人话，别一直「正在验证」
        if case .trial(let until) = gate.phase, Date() >= until { return .trialUsed }
        return nil
    }

    private var title: String {
        switch denial {
        case .expired: return "授权已过期"
        case .blocked: return "这台设备已被停用"
        case .unknown: return "这台设备还没授权"
        case .badDate: return "授权日期填错了"
        case .offline: return "需要联网验证一次"
        case .trialUsed: return "试用已经用过了"
        case .codeInvalid: return "卡密不对"
        case .codeUsed: return "这张卡密绑在别的手机上了"
        case .tooMany: return "试错太多了"
        case nil: return "正在验证"
        }
    }

    private var message: String {
        switch denial {
        case .expired(let until):
            let day = (until?.isEmpty == false) ? until! : "到期日"
            return "这台设备的授权到 \(day) 为止，已经到期了。续期后点下面的「重新验证」就能继续用。"
        case .blocked:
            return "这台设备的授权已被停用。有疑问请联系作者。"
        case .unknown:
            return "输入卡密就能激活。没有卡密的话，把下面这串设备码发给作者。"
        case .badDate:
            return "名单里这台设备的日期格式不对，作者那边改一下就好，格式要写成 2027-03-31 这样。"
        case .offline:
            return "连不上授权服务器。第一次使用需要联网验证一下，之后断网也能正常听。"
        case .trialUsed:
            return "这台设备的 24 小时试用已经结束了。输入卡密就能继续用，试听不受影响，下载解锁。"
        case .codeInvalid:
            return "这串卡密校验不过，检查一下有没有多输或少输字符，注意区分 O 和 0、I 和 1。"
        case .codeUsed:
            return "这张卡密已经绑在另一台手机上了，一张卡只对应一台设备。换手机的话，把上面的设备码和这张卡密发给作者解绑——解绑之后在新手机上重新输入同一张卡密就能继续用，剩余天数接着算，不会重新起算。"
        case .tooMany:
            return "短时间内输错的次数有点多，等十来分钟再试一次就行。"
        case nil:
            return "稍等一下。"
        }
    }

    /// 到期就直接弹一次窗，别让人以为软件坏了
    private func checkExpiredAlert() {
        guard case .denied(.expired) = gate.phase, !expiredAlertShown else { return }
        expiredAlertShown = true
        showExpiredAlert = true
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 8)

                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.primary)

                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 26)

                VStack(spacing: 8) {
                    Text("设备码")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)

                    Text(gate.deviceCode)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )

                    Button {
                        UIPasteboard.general.string = gate.deviceCode
                        BeansHaptics.tap()
                        copied = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            Text(copied ? "已复制" : "复制设备码")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 26)
                .padding(.top, 4)

                // 卡密输入：新设备、试用用完，都从这儿进
                VStack(spacing: 8) {
                    Text("卡密")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)

                    TextField("STM-XXXXX-XXXXX-XXXXX", text: $cardCode)
                        .font(.system(size: 15, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .textContentType(.oneTimeCode)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                }
                .padding(.horizontal, 26)
                .padding(.top, 12)

                Button {
                    working = true
                    let input = cardCode
                    Task {
                        await gate.refresh(code: input)
                        working = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        if working {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                        Text(working ? "正在激活…" : "用卡密激活")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(cardCode.trimmingCharacters(in: .whitespaces).isEmpty
                                  ? Color.accentColor.opacity(0.35)
                                  : Color.accentColor)
                    )
                    .foregroundStyle(Color.white)
                }
                .buttonStyle(.plain)
                .disabled(working || cardCode.trimmingCharacters(in: .whitespaces).isEmpty)
                .padding(.horizontal, 26)
                .padding(.top, 4)

                Button {
                    working = true
                    Task {
                        await gate.refresh()
                        working = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        if working {
                            ProgressView().controlSize(.small)
                        }
                        Text(working ? "正在验证…" : "已有授权，重新验证")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(working)
                .padding(.horizontal, 26)

                Spacer(minLength: 0)

                VStack(spacing: 8) {
                    Text("联系作者")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)

                    VStack(spacing: 0) {
                        contactRow(
                            icon: "envelope.fill",
                            label: "邮箱",
                            value: LicenseGate.contactEmail,
                            hint: nil,
                            onTap: { copyField(LicenseGate.contactEmail) },
                            onCopy: { copyField(LicenseGate.contactEmail) }
                        )

                        Divider().padding(.leading, 46)

                        contactRow(
                            icon: "person.2.fill",
                            label: "QQ群",
                            value: LicenseGate.contactGroup,
                            hint: "点一下用 QQ 打开",
                            onTap: { openQQGroup() },
                            onCopy: { copyField(LicenseGate.contactGroup) }
                        )
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .padding(.horizontal, 26)

                    if let copyFailedHint {
                        Text(copyFailedHint)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.secondary)
                            .transition(.opacity)
                    }
                }

                Text("随身听 \(UpdateChecker.displayVersion)")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.secondary.opacity(0.7))
                    .padding(.top, 8)
                    .padding(.bottom, 18)
            }
        }
        .onAppear { checkExpiredAlert() }
        .onChange(of: gate.phase) { _, _ in checkExpiredAlert() }
        .alert("授权已过期", isPresented: $showExpiredAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text(expiredAlertMessage)
        }
    }

    private var expiredAlertMessage: String {
        var text = "这台设备的授权已经到期，续期后点「重新验证」就能继续用。"
        if case .denied(.expired(let until)) = gate.phase, let day = until, !day.isEmpty {
            text = "这台设备的授权到 \(day) 为止，已经到期了。续期后点「重新验证」就能继续用。"
        }
        text += "\n\n邮箱：\(LicenseGate.contactEmail)"
        text += "\nQQ群：\(LicenseGate.contactGroup)"
        text += "\n设备码：\(gate.deviceCode)"
        return text
    }

    /// 一行联系方式：左边图标+名称+内容，右边一个复制按钮
    private func contactRow(
        icon: String,
        label: String,
        value: String,
        hint: String?,
        onTap: @escaping () -> Void,
        onCopy: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(label)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                    Text(value)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                if let hint {
                    Text(hint)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.secondary.opacity(0.8))
                }
            }

            Spacer(minLength: 0)

            Button {
                onCopy()
            } label: {
                Image(systemName: copiedField == value ? "checkmark.circle.fill" : "doc.on.doc")
                    .font(.system(size: 14))
                    .foregroundStyle(copiedField == value ? Color.green : Color.accentColor)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
    }

    private func copyField(_ text: String) {
        UIPasteboard.general.string = text
        BeansHaptics.tap()
        withAnimation(.easeInOut(duration: 0.15)) {
            copiedField = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if copiedField == text {
                withAnimation(.easeInOut(duration: 0.15)) {
                    copiedField = nil
                }
            }
        }
    }

    /// 点群号直接跳 QQ 群资料页；没装 QQ 就把群号复制走
    private func openQQGroup() {
        let number = LicenseGate.contactGroup
        let scheme = "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=\(number)&card_type=group&source=qrcode"
        if let url = URL(string: scheme), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
            return
        }

        UIPasteboard.general.string = number
        BeansHaptics.tap()
        withAnimation(.easeInOut(duration: 0.15)) {
            copiedField = number
            copyFailedHint = "没找到 QQ，群号已经复制好了"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            withAnimation(.easeInOut(duration: 0.15)) {
                if copiedField == number { copiedField = nil }
                copyFailedHint = nil
            }
        }
    }
}