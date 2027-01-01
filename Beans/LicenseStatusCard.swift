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
    @State private var icon: BeansAppIcon = BeansAppIcon.resolvedCurrent
    /// 试用中也让人直接输卡密激活
    @State private var cardCode = ""
    @State private var activating = false
    @State private var codeHint: String?

    private var active: Bool { gate.phase == .granted }
    /// 试用中：能听不能下载，卡片上要说清楚，别让人以为是永久激活
    private var trialing: Bool { gate.isTrial }
    private var statusText: String {
        if active { return "已激活" }
        return trialing ? "试用中" : "未激活"
    }
    private var statusColor: Color {
        if active { return Color.beansAmber }
        return trialing ? Color.blue : Color.red
    }
    /// 试用到期时刻，写成本地时间
    private var trialDateText: String {
        guard let until = gate.trialUntil else { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return formatter.string(from: until)
    }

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
                Text(statusText)
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(statusColor)
            }

            VStack(alignment: .leading, spacing: 9) {
                row("设备 UID", DeviceIdentity.publicID)
                coloredRow("激活状态", trialing ? "试用中（下载已锁）" : statusText,
                           color: statusColor)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    row("剩余时间", trialing ? gate.trialRemainingText : gate.remainingText)
                }
                row("到期时间", trialing ? trialDateText : gate.expiryText)
                row("激活时间", gate.grantedAtText)
                if active, gate.activeCode?.isEmpty == false { cardCodeRow }
            }

            // 试用中能提前激活，已激活的也能再输一张续期（天数往上加）
            if trialing {
                trialScopeList
            } else if active {
                Text("续期：再输一张卡密，天数接在后面往上加，不用等到期。")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            activateSection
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

    /// 试用期能做 / 不能做，一眼看清
    private var trialScopeList: some View {
        VStack(alignment: .leading, spacing: 5) {
            scopeLine(true, "能听：全部歌曲、电台回听、播客")
            scopeLine(true, "能用：歌词、换图标、备份导入")
            scopeLine(false, "不能下：歌曲 / 歌单 / 推荐 / 网盘 / 电台 / 播客")
            Text("试用没走完也能输卡密提前激活。")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 1)
        }
        .padding(.vertical, 2)
    }

    private func scopeLine(_ allowed: Bool, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: allowed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(allowed ? Color.green : Color.red)
                .padding(.top, 1)
            Text(text)
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansLabel)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// 卡密输入 + 激活按钮（未激活、试用中、已激活续期都显示）
    private var activateSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                TextField("STM-XXXXX-XXXXX-XXXXX", text: $cardCode)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .textContentType(.oneTimeCode)
                    .submitLabel(.done)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(.tertiarySystemGroupedBackground))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.beansSecondary.opacity(0.18), lineWidth: 0.8)
                    }
                    .onChange(of: cardCode) { _, _ in
                        if codeHint != nil { codeHint = nil }
                    }

                Button {
                    BeansHaptics.tap()
                    let input = cardCode
                    activating = true
                    codeHint = nil
                    Task {
                        let hint = await gate.activate(code: input)
                        await MainActor.run {
                            activating = false
                            if let hint {
                                codeHint = hint
                                BeansHaptics.medium()
                            } else {
                                cardCode = ""
                                BeansHaptics.success()
                            }
                        }
                    }
                } label: {
                    Group {
                        if activating {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("激活")
                                .font(BeansFont.appFont(12.5, .semibold))
                        }
                    }
                    .frame(width: 56, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.beansHighlight.opacity(cardCode.trimmingCharacters(in: .whitespaces).isEmpty ? 0.3 : 1))
                    )
                    .foregroundStyle(Color.white)
                }
                .buttonStyle(.plain)
                .disabled(activating || cardCode.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if let codeHint {
                Text(codeHint)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 值带颜色的那一行（激活状态用绿色/红色）
    private func coloredRow(_ title: String, _ value: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansSecondary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(BeansFont.appFont(12.5, .semibold))
                .foregroundStyle(color)
            Spacer(minLength: 0)
        }
    }

    /// 卡密：脱敏显示，点「复制」拿明文（很多人不存码，换机时靠这里找回来）
    private var cardCodeRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("卡密")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansSecondary)
                .frame(width: 62, alignment: .leading)

            Text(maskedCardCode)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color.beansLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Spacer(minLength: 4)

            Button {
                let plain = gate.activeCode ?? ""
                guard !plain.isEmpty else {
                    ToastCenter.shared.show("还没拿到卡密，联网后再试一次")
                    return
                }
                UIPasteboard.general.string = plain
                ToastCenter.shared.show("卡密已复制，记得存到能找回来的地方")
            } label: {
                Text("复制")
                    .font(BeansFont.appFont(11, .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(Color.accentColor.opacity(0.12))
                    )
            }
            .buttonStyle(.plain)
        }
    }

    /// STM-1MSF6-WF67F-WCVJF → STM-1MSF6-•••••-WCVJF
    private var maskedCardCode: String {
        guard let code = gate.activeCode, !code.isEmpty else { return "—" }
        let parts = code.uppercased().split(separator: "-")
        guard parts.count == 4 else { return code }
        return "\(parts[0])-\(parts[1])-•••••-\(parts[3])"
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

}
