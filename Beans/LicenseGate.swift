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
    }

    enum Phase: Equatable {
        case checking
        case granted
        case denied(Denial)
    }

    /// 作者联系方式，显示在授权页底部和到期提示里
    static let contactEmail = "ways0210@qq.com"
    static let contactGroup = "939452117"

    @Published private(set) var phase: Phase = .checking
    /// 第一次授权成功的时间
    @Published private(set) var grantedAt: Date?
    /// 服务端返回的到期日，nil 表示永久
    @Published private(set) var expiryDate: String?

    /// 校验服务地址
    private let endpoint = "https://sushenting-license.ways0520.workers.dev/check"

    private let grantedAtKey = "beans.license.grantedAt"
    /// 第一次授权成功的时间，只用来显示
    private let firstGrantedAtKey = "beans.license.firstGrantedAt"
    /// 服务端给的到期日（yyyy-MM-dd），空表示永久
    private let untilKey = "beans.license.until"
    /// 授权之后离线也能用多少天，避免断网把自己关在门外
    private let graceDays: Double = 3

    /// 本地还有效的授权记录（启动时用来判断要不要等网络）
    private(set) var hasLocalGrant: Bool = false

    var deviceCode: String { DeviceIdentity.userID }

    /// 地址还没填之前一律放行，避免自己把自己锁在门外
    private var isConfigured: Bool {
        !endpoint.contains("REPLACE-WITH")
    }

    var isBlocking: Bool { isConfigured && phase != .granted }

    private init() {
        grantedAt = UserDefaults.standard.object(forKey: firstGrantedAtKey) as? Date
        expiryDate = UserDefaults.standard.string(forKey: untilKey)
        // 授权过的老用户一开 App 就直接放行，不闪一下授权页、也不用等网络
        if let stamp = UserDefaults.standard.object(forKey: grantedAtKey) as? Date,
           Date().timeIntervalSince(stamp) < graceDays * 86400 {
            hasLocalGrant = true
            phase = .granted
        }
    }

    func start() async {
        await refresh()
    }

    func refresh() async {
        guard isConfigured else { return }
        guard var components = URLComponents(string: endpoint) else {
            phase = .denied(.offline)
            return
        }
        components.queryItems = [URLQueryItem(name: "device", value: deviceCode)]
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
                // 记一笔时间，之后离线也能续上
                let now = Date()
                UserDefaults.standard.set(now, forKey: grantedAtKey)
                if UserDefaults.standard.object(forKey: firstGrantedAtKey) == nil {
                    UserDefaults.standard.set(now, forKey: firstGrantedAtKey)
                }
                grantedAt = UserDefaults.standard.object(forKey: firstGrantedAtKey) as? Date
                expiryDate = payload.until
                if let until = payload.until, !until.isEmpty {
                    UserDefaults.standard.set(until, forKey: untilKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: untilKey)
                }
                hasLocalGrant = true
                phase = .granted
                return
            }
            switch payload.reason {
            case "expired":
                phase = .denied(.expired(payload.until))
            case "blocked":
                phase = .denied(.blocked)
            case "baddate":
                phase = .denied(.badDate)
            default:
                phase = .denied(.unknown)
            }
            // 被拒就把本地的授权时间清掉，免得下次断网启动又被放行
            UserDefaults.standard.removeObject(forKey: grantedAtKey)
            hasLocalGrant = false
        } catch {
            if phase == .granted { return }
            phase = .denied(.offline)
        }
    }

    private struct Payload: Decodable {
        let ok: Bool
        let reason: String?
        let until: String?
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

    private var denial: LicenseGate.Denial? {
        if case .denied(let why) = gate.phase { return why }
        return nil
    }

    private var title: String {
        switch denial {
        case .expired: return "授权已过期"
        case .blocked: return "这台设备已被停用"
        case .unknown: return "这台设备还没授权"
        case .badDate: return "授权日期填错了"
        case .offline: return "需要联网验证一次"
        case nil: return "正在验证"
        }
    }

    private var message: String {
        switch denial {
        case .expired(let until):
            let day = (until?.isEmpty == false) ? until! : "到期日"
            return "这台设备的授权到 \(day) 为止，已经到期了。联系作者续期后，点下面的「重新验证」就能继续用。"
        case .blocked:
            return "这台设备的授权已被停用。有疑问请联系作者。"
        case .unknown:
            return "随身听是个人自用软件。把下面这串设备码发给作者，加进名单后点「重新验证」就能进。"
        case .badDate:
            return "名单里这台设备的日期格式不对，作者那边改一下就好，格式要写成 2027-03-31 这样。"
        case .offline:
            return "连不上授权服务器。第一次使用需要联网验证一下，之后断网也能正常听。"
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

                Button {
                    working = true
                    Task {
                        await gate.refresh()
                        working = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        if working {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                        Text(working ? "正在验证…" : "重新验证")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor)
                    )
                    .foregroundStyle(Color.white)
                }
                .buttonStyle(.plain)
                .disabled(working)
                .padding(.horizontal, 26)
                .padding(.top, 6)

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