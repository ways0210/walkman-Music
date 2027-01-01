import SwiftUI

/// 账号列表里的平台。顺序按用户要求：网易 → QQ → 酷我 → 酷狗 → 酷狗概念版。
enum AccountPlatformKind: String, Identifiable, CaseIterable {
    case netease
    case qq
    case kuwo
    case kugou
    case kugouConcept

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .kuwo: return "酷我音乐"
        case .kugou: return "酷狗音乐"
        case .kugouConcept: return "酷狗概念版"
        }
    }

    /// 有品牌图的用图，没有的给 SF Symbol（酷我没有独立品牌图）
    var brandImage: String? {
        switch self {
        case .netease: return "BrandNetease"
        case .qq: return "BrandQQ"
        case .kugou, .kugouConcept: return "BrandKugou"
        case .kuwo: return nil
        }
    }

    var fallbackIcon: String {
        switch self {
        case .kuwo: return "music.note"
        default: return "music.note.tv"
        }
    }

    var isKugouFamily: Bool { self == .kugou || self == .kugouConcept }
}

/// 单个平台的账号信息页：头像昵称、会员与等级、听歌时长同步、听歌足迹、退出登录。
/// 酷狗和概念版多两块——等级（来自 get_grade_info）和时长同步；概念版还内嵌听歌领会员。
struct AccountDetailView: View {
    let platform: AccountPlatformKind

    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var kugouAuth = KugouMusicAuth.shared
    @ObservedObject private var kuwoAuth = KuwoAuth.shared
    @ObservedObject private var conceptAuth = KugouConceptAuth.shared
    @ObservedObject private var conceptVip = KugouConceptVipStore.shared
    @ObservedObject private var meter = ListeningMeter.shared

    @State private var gradeLevel: Int?
    @State private var vipGrade: Int?
    @State private var apiMembership: KugouMembershipInfo?
    @State private var vipEndSeconds: Int?
    @State private var serverSeconds: Int?
    @State private var refreshing = false
    @State private var showHistory = false
    @State private var confirmLogout = false
    @State private var refreshNote = ""

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        profileCard
                        membershipCard
                        if platform == .kugouConcept, conceptAuth.isLoggedIn {
                            conceptVipCard
                        }
                        if platform.isKugouFamily {
                            syncCard
                        }
                        footprintCard
                        logoutButton
                    }
                    .padding(16)
                }
                .beansScrollIndicatorsHidden()
            }
            .navigationTitle("账号信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showHistory) {
            if let player = PlayerManager.shared {
                HistoryView()
                    .environmentObject(player)
                    .environmentObject(theme)
            }
        }
        .confirmationDialog("退出\(platform.displayName)？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { performLogout() }
            Button("取消", role: .cancel) {}
        }
        .onAppear { loadGrade() }
    }

    // MARK: - 头像与昵称

    private var profileCard: some View {
        HStack(spacing: 14) {
            avatarView
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(displayName)
                    .font(BeansFont.appFont(18, .bold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                HStack(spacing: 6) {
                    brandBadge
                    Text(platform.displayName)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                    if let badge = vipBadge {
                        VIPBadgeView(text: badge)
                    }
                }
            }
            Spacer()
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)) }
        .beansCardShadow(radius: 10, y: 4)
    }

    @ViewBuilder
    private var avatarView: some View {
        if let url = avatarURL {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    placeholderAvatar
                }
            }
        } else {
            placeholderAvatar
        }
    }

    private var placeholderAvatar: some View {
        ZStack {
            Color.beansGlassFill
            if let imageName = platform.brandImage {
                Image(imageName).resizable().scaledToFit().padding(10)
            } else {
                Image(systemName: platform.fallbackIcon)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(red: 0.10, green: 0.62, blue: 0.96))
            }
        }
    }

    @ViewBuilder
    private var brandBadge: some View {
        if let imageName = platform.brandImage {
            Image(imageName).resizable().scaledToFit().frame(width: 16, height: 16)
        } else {
            Image(systemName: platform.fallbackIcon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 0.10, green: 0.62, blue: 0.96))
        }
    }

    // MARK: - 会员

    private var membershipCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("会员")
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color.beansComment.opacity(0.8))
                .padding(.bottom, 8)
            row("会员等级", value: membershipLevelText, valueColor: (apiMembership == nil && vipBadge == nil) ? Color.beansComment : Color.red.opacity(0.85))
            divider
            row("平台等级", value: levelText)
            if platform.isKugouFamily {
                divider
                Button {
                    BeansHaptics.tap()
                    loadGrade(force: true)
                } label: {
                    HStack(spacing: 6) {
                        if refreshing { ProgressView().scaleEffect(0.7) }
                        Text(refreshing ? "正在刷新…" : "刷新会员状态")
                    }
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(Color.beansAmber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(refreshing)
                if !refreshNote.isEmpty {
                    Text(refreshNote)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .padding(.bottom, 8)
                }
            }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    private var membershipLevelText: String {
        // 会员接口回来的最准：档位 + 等级 + 到期日一次给全
        if let m = apiMembership {
            var text = m.label
            if let level = m.level { text += " \(level) 级" }
            if let expiry = m.expiry { text += " · \(expiry) 到期" }
            return text
        }
        guard let badge = membershipBadge else {
            // 会员类型还没读到（概念版扫码回包不一定带），别直接判成「无」冤枉人
            return platform.isKugouFamily ? "刷新后显示" : "无"
        }
        // 会员等级是 VIP6 那个「6」，和听歌等级（平台等级）不是一回事，别拿混了
        var text = badge
        if let vip = vipGrade { text = "\(badge) \(vip) 级" }
        if let end = vipEndText { text += " · \(end) 到期" }
        return text
    }

    private var membershipBadge: String? { vipBadge }

    /// 到期日只给到日，别铺时间
    private var vipEndText: String? {
        guard let seconds = vipEndSeconds, seconds > 1_000_000_000 else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    private var levelText: String {
        if let level = gradeLevel { return "Lv.\(level)" }
        return platform.isKugouFamily ? "刷新后显示" : "—"
    }

    /// 听歌领会员（概念版专属）
    private var conceptVipCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("听歌领会员")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                if conceptVip.claimedToday {
                    Text("今日已领")
                        .font(BeansFont.appFont(11, .semibold))
                        .foregroundStyle(Color.green.opacity(0.85))
                }
                Spacer()
                if let days = conceptVip.monthClaimedDays {
                    Text("本月已领 \(days) 天")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
            }
            Text(conceptVip.progressText)
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
            ProgressView(value: min(1, conceptVip.todaySeconds / Double(KugouConceptVipStore.targetSeconds)))
                .tint(Color.beansAmber)
            if !conceptVip.message.isEmpty {
                Text(conceptVip.message)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button {
                    BeansHaptics.tap()
                    conceptVip.claim()
                } label: {
                    HStack(spacing: 6) {
                        if conceptVip.busy {
                            ProgressView().scaleEffect(0.7)
                        } else {
                            Image(systemName: "gift")
                        }
                        Text(conceptVip.claimedToday ? "今天已领 · 明天再来" : "领取今日会员")
                    }
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background { BeansSurface(shape: Capsule()) }
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.95))
                .disabled(conceptVip.busy || conceptVip.claimedToday)

                Toggle(isOn: $conceptVip.autoClaimEnabled) { EmptyView() }
                    .labelsHidden()
                    .tint(Color.beansAmber)
                    .frame(width: 46)
                Text("自动领取")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                Spacer()
            }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    // MARK: - 听歌时长同步

    private var syncCard: some View {
        let synced = platform == .kugouConcept ? meter.syncedConcept : meter.syncedMain
        let pending = platform == .kugouConcept ? meter.pendingConceptSeconds : meter.pendingMainSeconds
        return VStack(alignment: .leading, spacing: 0) {
            Text("听歌时长同步")
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color.beansComment.opacity(0.8))
                .padding(.bottom, 8)
            row("本机累计收听", value: "\(Int(meter.todaySeconds) / 60) 分钟")
            divider
            row("平台同步", value: "已同步累计 \(synced) 秒，待同步 \(pending) 秒")
            if let serverSeconds {
                divider
                row("服务端累计", value: Self.durationText(seconds: serverSeconds))
            }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    // MARK: - 听歌足迹

    private var footprintCard: some View {
        Button {
            BeansHaptics.tap()
            showHistory = true
        } label: {
            HStack {
                Text("听歌足迹")
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text("\(Int(meter.todaySeconds) / 60) 分")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansComment)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(16)
            .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    private var logoutButton: some View {
        Button {
            BeansHaptics.medium()
            confirmLogout = true
        } label: {
            Text("退出登录")
                .font(BeansFont.appFont(15, .semibold))
                .foregroundStyle(Color.red)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.beansComment.opacity(0.12))
            .frame(height: 0.6)
    }

    /// 秒数说人话：不到一小时只给分，超了就「x 小时 x 分」，不铺一串秒
    static func durationText(seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let minutes = total % 3600 / 60
        if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
        if minutes > 0 { return "\(minutes) 分" }
        return "\(total) 秒"
    }

    private func row(_ title: String, value: String, valueColor: Color = Color.beansComment) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(BeansFont.appFont(14))
                .foregroundStyle(Color.beansLabel)
            Spacer()
            Text(value)
                .font(BeansFont.appFont(13))
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 11)
    }

    // MARK: - 平台数据

    private var displayName: String {
        switch platform {
        case .netease:
            let name = auth.user?.nickname ?? ""
            return name.isEmpty ? "网易云用户" : name
        case .qq:
            return qqAuth.nickname.isEmpty ? "QQ 音乐用户" : qqAuth.nickname
        case .kuwo:
            return kuwoAuth.nickname.isEmpty ? "酷我用户" : kuwoAuth.nickname
        case .kugou:
            return kugouAuth.nickname.isEmpty ? "酷狗用户" : kugouAuth.nickname
        case .kugouConcept:
            return conceptAuth.nickname.isEmpty ? "酷狗概念版用户" : conceptAuth.nickname
        }
    }

    private var avatarURL: URL? {
        switch platform {
        case .netease: return auth.user?.avatarURL
        case .qq: return nil
        case .kuwo: return nil
        case .kugou: return kugouAuth.avatarURL
        case .kugouConcept: return conceptAuth.avatarURL
        }
    }

    private var vipBadge: String? {
        switch platform {
        case .netease: return auth.user?.vipBadge
        case .qq: return qqAuth.vipBadge
        case .kuwo: return nil
        case .kugou: return kugouAuth.vipBadge
        case .kugouConcept:
            if let badge = conceptAuth.vipBadge { return badge }
            // 概念版扫码回包常常不带会员类型。要是和主号是同一个 kugouid，直接借主号的结论
            if !conceptAuth.userId.isEmpty, conceptAuth.userId == kugouAuth.userId {
                return kugouAuth.vipBadge
            }
            return nil
        }
    }

    private func performLogout() {
        switch platform {
        case .netease:
            auth.logout()
            WebLoginDataCleaner.clearNetEase()
        case .qq:
            qqAuth.logout()
            WebLoginDataCleaner.clearQQMusic()
        case .kuwo:
            kuwoAuth.logout()
        case .kugou:
            kugouAuth.logout()
            WebLoginDataCleaner.clearKugou()
        case .kugouConcept:
            conceptAuth.logout()
        }
        ToastCenter.shared.show("已退出\(platform.displayName)")
        dismiss()
    }

    // MARK: - 等级与上报

    private func loadGrade(force: Bool = false) {
        guard platform.isKugouFamily, !refreshing else { return }
        let concept = platform == .kugouConcept
        refreshing = true
        refreshNote = ""
        Task {
            // 先把待同步的真实播放时长报上去，再查一次等级
            let pending = concept ? meter.pendingConceptSeconds : meter.pendingMainSeconds
            if pending > 0 {
                let result = await KugouAccountStats.report(diffSec: pending, concept: concept)
                await MainActor.run {
                    if result != nil {
                        meter.markSynced(pending, concept: concept)
                    }
                    if let result {
                        apply(result)
                    }
                    refreshNote = result == nil ? "同步失败，稍后再试" : "已同步 \(pending) 秒"
                }
            }
            let membership = await KugouMembershipService.query(concept: concept)
            let info = await KugouAccountStats.query(concept: concept)
            await MainActor.run {
                if let membership { apiMembership = membership }
                refreshing = false
                if let info {
                    apply(info)
                } else if refreshNote.isEmpty {
                    refreshNote = "没拿到等级数据，可能是登录过期或风控"
                }
            }
        }
    }

    private func apply(_ info: KugouAccountStats.GradeInfo) {
        if let level = info.level { gradeLevel = level }
        if let vip = info.vipLevel { vipGrade = vip }
        if let end = info.vipEnd { vipEndSeconds = end }
        // 接口只要给了会员类型，就补进账号里，详情页的会员角标才会亮
        if let type = info.vipType, type > 0 {
            switch platform {
            case .kugou: kugouAuth.updateVIPType(type)
            case .kugouConcept: conceptAuth.updateVIPType(type)
            default: break
            }
        }
        if let seconds = info.dSec { serverSeconds = seconds }
    }
}
