import SwiftUI
import UIKit

// MARK: - 授权信息（显示用）

extension LicenseGate {
    /// 到期那一刻：到期日当天北京时间 23:59:59
    var expiryMoment: Date? {
        guard let expiryDate else { return nil }
        let text = expiryDate.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return formatter.date(from: text + " 23:59:59")
    }

    /// 没有到期日就是永久
    var isPermanentGrant: Bool {
        guard let expiryDate else { return true }
        return expiryDate.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 剩余时间：超过一天说「X 天 X 小时」，不到一天说「X 小时 X 分」
    var remainingText: String {
        if isPermanentGrant { return "永久" }
        guard let moment = expiryMoment else { return "未知" }
        let seconds = moment.timeIntervalSinceNow
        if seconds <= 0 { return "已过期" }
        let totalMinutes = Int(seconds / 60)
        let days = totalMinutes / 1440
        let hours = (totalMinutes % 1440) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
        return "\(minutes) 分"
    }

    var grantedAtText: String {
        guard let grantedAt else { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return formatter.string(from: grantedAt)
    }

    var expiryText: String {
        if isPermanentGrant { return "永久" }
        return expiryDate ?? "—"
    }
}

// MARK: - 当前图标（系统值优先，本地记录兜底）

extension BeansAppIcon {
    /// 系统记的图标名最准；万一系统没及时更新，再退回设置里存的那个。
    static var resolvedCurrent: BeansAppIcon {
        if let name = UIApplication.shared.alternateIconName,
           let match = allCases.first(where: { $0.alternateName == name }) {
            return match
        }
        if let raw = UserDefaults.standard.string(forKey: "beans.settings.appIcon"),
           let stored = BeansAppIcon(rawValue: raw) {
            return stored
        }
        return .classic
    }
}

// MARK: - 设置页右上角的圆形图标

/// 圆形图标跟着桌面图标走：换过 App 图标，这里也跟着变。
struct ProfileLicenseButton: View {
    @State private var showing = false
    @State private var icon: BeansAppIcon = BeansAppIcon.resolvedCurrent

    var body: some View {
        Button {
            BeansHaptics.tap()
            showing.toggle()
        } label: {
            Image(icon.previewImage)
                .resizable()
                .scaledToFill()
                .frame(width: 34, height: 34)
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.beansLabel.opacity(0.12), lineWidth: 0.8)
                }
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(GlassPressButtonStyle())
        .popover(isPresented: $showing, arrowEdge: .top) {
            LicenseStatusCard()
                .presentationCompactAdaptation(.popover)
        }
        .onAppear { icon = BeansAppIcon.resolvedCurrent }
        .onReceive(NotificationCenter.default.publisher(for: .beansAppIconDidChange)) { _ in
            icon = BeansAppIcon.resolvedCurrent
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            icon = BeansAppIcon.resolvedCurrent
        }
        // 换图标时系统不一定发通知，每秒对一下，保证这里永远和桌面一致
        .task {
            while !Task.isCancelled {
                let now = BeansAppIcon.resolvedCurrent
                if now != icon { icon = now }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        .accessibilityLabel("授权状态")
    }
}

// MARK: - 浮窗内容

struct LicenseStatusCard: View {
    @ObservedObject private var gate = LicenseGate.shared
    @State private var copied = false
    @State private var icon: BeansAppIcon = BeansAppIcon.resolvedCurrent

    private var active: Bool { gate.phase == .granted }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(icon.previewImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
                Text("授权状态")
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer(minLength: 0)
                Text(active ? "已激活" : "未激活")
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(active ? Color.beansAmber : Color.red)
            }

            VStack(alignment: .leading, spacing: 9) {
                row("设备 UID", DeviceIdentity.publicID)
                deviceCodeRow
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    statusRow
                }
                row("到期时间", gate.expiryText)
                row("激活时间", gate.grantedAtText)
            }
        }
        .padding(16)
        .frame(width: 292)
        .background(Color(.secondarySystemGroupedBackground))
        .task {
            icon = BeansAppIcon.resolvedCurrent
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansAppIconDidChange)) { _ in
            icon = BeansAppIcon.resolvedCurrent
        }
    }

    /// 激活状态和剩余时间并排一行
    private var statusRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("激活状态")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansSecondary)
            Text(active ? "已激活" : "未激活")
                .font(BeansFont.appFont(12.5, .medium))
                .foregroundStyle(active ? Color.beansAmber : Color.red)

            Spacer(minLength: 8)

            Text("剩余时间")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansSecondary)
            Text(gate.remainingText)
                .font(BeansFont.appFont(12.5, .medium))
                .foregroundStyle(Color.beansLabel)
        }
    }

    private var deviceCodeRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("设备码")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansSecondary)
                .frame(width: 62, alignment: .leading)

            Text(masked(gate.deviceCode))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.beansLabel)
                .textSelection(.enabled)

            Spacer(minLength: 2)

            Button {
                UIPasteboard.general.string = gate.deviceCode
                BeansHaptics.success()
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    copied = false
                }
            } label: {
                Text(copied ? "已复制" : "复制")
                    .font(BeansFont.appFont(11.5, .medium))
                    .foregroundStyle(Color.beansAmber)
            }
            .buttonStyle(.plain)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansSecondary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(BeansFont.appFont(12.5, .medium))
                .foregroundStyle(Color.beansLabel)
            Spacer(minLength: 0)
        }
    }

    /// 中间打码，头尾各留 5 位
    private func masked(_ text: String) -> String {
        guard text.count > 12 else { return text }
        return String(text.prefix(5)) + "*******" + String(text.suffix(5))
    }
}