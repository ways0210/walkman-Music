import SwiftUI
import UIKit
import PhotosUI
import ActivityKit
import UniformTypeIdentifiers

/// 自动下载新版 IPA 的结果
enum DownloadOutcome {
    case success(fileName: String)
    case failure(message: String)
}

private struct BeansProfileGlobalFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

private struct BeansProfileThemeRevealOverlay: View {
    let snapshot: UIImage
    let origin: CGPoint
    let progress: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let farthestX = max(origin.x, proxy.size.width - origin.x)
            let farthestY = max(origin.y, proxy.size.height - origin.y)
            let radius = hypot(farthestX, farthestY) + 4

            Image(uiImage: snapshot)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .mask {
                    Rectangle()
                        .fill(Color.white)
                        .overlay {
                            Circle()
                                .fill(Color.black)
                                .frame(width: radius * 2, height: radius * 2)
                                .scaleEffect(max(progress, 0.001))
                                .position(origin)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private struct BeansExclusiveIDBadgeSurface: View {
    let style: BeansExclusiveIDBadgeStyle

    var body: some View {
        Group {
            if style == .classicGold {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.42, green: 0.23, blue: 0.03), Color(red: 0.96, green: 0.66, blue: 0.12), Color(red: 0.50, green: 0.29, blue: 0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        Capsule().strokeBorder(Color(red: 1, green: 0.90, blue: 0.55).opacity(0.9), lineWidth: 1)
                    }
                    .shadow(color: Color(red: 0.94, green: 0.59, blue: 0.06).opacity(0.36), radius: 5, y: 1)
            } else {
                TimelineView(.periodic(from: .now, by: 1.0 / 12.0)) { timeline in
                    let phase = Angle.degrees((timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 12)) * 30)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.035, green: 0.025, blue: 0.075),
                                    Color(red: 0.16, green: 0.055, blue: 0.25),
                                    Color(red: 0.055, green: 0.03, blue: 0.10)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    AngularGradient(
                                        colors: [
                                            Color(red: 0.43, green: 0.24, blue: 0.74),
                                            Color(red: 1.0, green: 0.84, blue: 0.36),
                                            Color(red: 0.68, green: 0.43, blue: 0.10),
                                            Color(red: 0.43, green: 0.24, blue: 0.74)
                                        ],
                                        center: .center,
                                        angle: phase
                                    ),
                                    lineWidth: 1
                                )
                        }
                        .overlay {
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.45)
                                .padding(1.2)
                        }
                        .shadow(color: Color(red: 0.52, green: 0.26, blue: 0.90).opacity(0.42), radius: 5, y: 1)
                        .shadow(color: Color(red: 1.0, green: 0.72, blue: 0.16).opacity(0.24), radius: 3, y: 1)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ProfileView: View {
    /// 由主页头像以 sheet 打开时，使用主页同一套壁纸背景。
    var forceHomeBackdrop = false
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.beansUsesSharedRootBackdrop) private var usesSharedRootBackdrop
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("beans.themeMode") private var themeModeRaw = BeansThemeMode.system.rawValue
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.liquid.rawValue
    @AppStorage("beans.homeHeaderHideSort") private var homeHeaderHideSort = false
    @AppStorage("beans.pauseHomeRendering") private var homeRenderingPaused = false
    @AppStorage(BeansBackendSettings.exclusiveIDKey) private var hasExclusiveID = false
    @AppStorage(BeansBackendSettings.exclusiveIDBadgeStyleKey) private var exclusiveBadgeStyleRaw = BeansExclusiveIDBadgeStyle.blackPurpleGold.rawValue
    @AppStorage(BeansBackendSettings.publicIDRevisionKey) private var publicIDRevision = 0

    @State private var showHistory = false
    @State private var showFollowedArtists = false
    @StateObject private var followedStore = FollowedArtistStore.shared
    @State private var showDownloadManager = false
    @State private var showLocalSongs = false
    @State private var showProfileSourceManager = false

    /// 统一账号登录面板（网易云 + QQ 音乐整合）
    @State private var showAccountHub = false
    /// 设置页（外观 + 歌词翻译等）
    @State private var showSettings = false
    /// 「我的」页顶部的设置搜索框
    @State private var profileSettingsSearch = ""
    /// 从「我的」页点进哪一组设置
    @State private var focusedSettingsGroup: SettingsGroupFocus?
    @State private var themeRevealSnapshot: UIImage?
    @State private var themeRevealOrigin = CGPoint.zero
    @State private var themeRevealProgress: CGFloat = 0
    @State private var profileGlobalFrame = CGRect.zero
    /// 自动下载新版 IPA
    @ObservedObject private var ipaDownloader = IPADownloader.shared
    @State private var showDownloadOverlay = false
    @State private var downloadOutcome: DownloadOutcome?
    @State private var showDownloadOutcome = false
    @State private var pendingUpdateInfo: UpdateChecker.ReleaseInfo?
    @State private var updateShareFile: ShareFileItem?
    @State private var updateShareFileURL: URL?
    @State private var didRefreshProfileAccount = false
    @State private var showAvatarPicker = false
    @State private var showProfileNameBackgroundPicker = false
    @State private var easterEggStep = 0
    @State private var easterEggPrompt = "点我有惊喜"
    @AppStorage("beans.profile.customNickname") private var customNickname = ""
    @ObservedObject private var avatarStore = BeansAvatarStore.shared
    @ObservedObject private var profileNameBackgroundStore = BeansProfileNameBackgroundStore.shared
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var kugouAuth = KugouMusicAuth.shared
    @ObservedObject private var conceptAuth = KugouConceptAuth.shared
    @ObservedObject private var platformPrefs = PlatformPreferenceStore.shared
    @AppStorage("beans.language") private var languageRaw = AppLanguage.chinese.rawValue
    @AppStorage("beans.globalFloatingEffect") private var globalFloatingEffectRaw = BeansGlobalFloatingEffect.off.rawValue
    @AppStorage("beans.globalFloatingDensity") private var globalFloatingDensity = 1.0
    @AppStorage("beans.globalFloatingSize") private var globalFloatingSize = 1.0
    @AppStorage("beans.globalFloatingSpeed") private var globalFloatingSpeed = 1.0
    @AppStorage("beans.globalFloatingText") private var globalFloatingText = "❄️"
    @AppStorage("beans.globalFloatingRotation") private var globalFloatingRotation = 0.0
    @AppStorage("beans.globalFloatingSkew") private var globalFloatingSkew = 0.0

    private var themeMode: BeansThemeMode {
        BeansThemeMode(rawValue: themeModeRaw) ?? .system
    }

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    private var usesExclusiveIDBadge: Bool {
        DeviceIdentity.isDeveloperInstallation || hasExclusiveID
    }

    private var exclusiveBadgeStyle: BeansExclusiveIDBadgeStyle {
        BeansExclusiveIDBadgeStyle(rawValue: exclusiveBadgeStyleRaw) ?? .blackPurpleGold
    }

    private var isEnglish: Bool { languageRaw == AppLanguage.english.rawValue }

    private var displayPlatformSummary: String {
        let providers = platformPrefs.enabledSearchProviders.filter { $0 != .qishui }
        if !isEnglish { return providers.map(\.rawValue).joined(separator: " / ") }
        return providers.map { provider in
            switch provider {
            case .netease: return "NetEase Cloud Music"
            case .qq: return "QQ Music"
            case .kugou: return "Kugou Music"
            case .qishui: return "Qishui Music"
            case .bilibili: return "Bilibili"
            }
        }.joined(separator: " / ")
    }

    private var appVersionText: String {
        // 带构建号，方便一眼看出手上是哪一个包
        "随身听 · \(UpdateChecker.displayVersion)"
    }

    /// 登录状态的合并提示（展示各平台真实昵称）
    private var accountStatusLine: String {
        var parts: [String] = []
        if auth.isLoggedIn {
            if let nick = auth.user?.nickname, !nick.isEmpty {
                parts.append("网易云音乐 \(nick)")
            } else {
                parts.append("网易云音乐 UID \(auth.user?.uid ?? 0)")
            }
        }
        if qqAuth.isLoggedIn {
                parts.append(qqAuth.nickname.isEmpty ? (isEnglish ? "QQ Music Logged In" : "QQ 已登录") : qqAuth.nickname)
        }
        if kugouAuth.isLoggedIn {
                parts.append(kugouAuth.nickname.isEmpty ? (isEnglish ? "Kugou Music Logged In" : "酷狗已登录") : kugouAuth.nickname)
        }
        if parts.isEmpty {
            return isEnglish ? "Sign in to sync \(displayPlatformSummary) playlists" : "登录后可同步 \(displayPlatformSummary) 歌单"
        }
        return parts.joined(separator: " · ")
    }

    private var hasVisibleAccountLogin: Bool {
        auth.isLoggedIn || qqAuth.isLoggedIn || kugouAuth.isLoggedIn
    }

    private var resolvedThemeToggleTarget: BeansThemeMode {
        if themeMode == .dark { return .light }
        if themeMode == .light { return .dark }
        return colorScheme == .dark ? .light : .dark
    }

    @ViewBuilder
    private var profileLicenseStatusButton: some View {
        // 右上角原来放的是深浅色切换，主题和壁纸里已经能设，这里改成授权状态入口
        if !forceHomeBackdrop {
            ProfileLicenseButton()
        }
    }

    private func beginProfileThemeReveal(from globalLocation: CGPoint?) {
        let target = resolvedThemeToggleTarget
        guard themeRevealSnapshot == nil else { return }

        if reduceMotion {
            themeModeRaw = target.rawValue
            return
        }

        guard let captured = currentProfileWindowSnapshot() else {
            themeModeRaw = target.rawValue
            return
        }

        let frame = profileGlobalFrame == .zero
            ? CGRect(origin: .zero, size: captured.size)
            : profileGlobalFrame
        let requested = globalLocation ?? CGPoint(x: frame.midX, y: frame.midY)
        themeRevealOrigin = CGPoint(
            x: min(max(requested.x - frame.minX, 0), frame.width),
            y: min(max(requested.y - frame.minY, 0), frame.height)
        )
        themeRevealSnapshot = captured.image
        themeRevealProgress = 0

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            themeModeRaw = target.rawValue
        }

        DispatchQueue.main.async {
            withAnimation(.timingCurve(0.16, 0.82, 0.22, 1.0, duration: 1.12)) {
                themeRevealProgress = 1
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.22) {
            themeRevealSnapshot = nil
            themeRevealProgress = 0
        }
    }

    private func currentProfileWindowSnapshot() -> (image: UIImage, size: CGSize)? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { $0.windowLevel == .normal && !$0.isHidden }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else { return nil }

        // Render the visible profile region into a same-sized image so a sheet
        // presentation does not misalign the reveal overlay on older iOS.
        let globalFrame = profileGlobalFrame == .zero
            ? window.convert(window.bounds, to: nil)
            : profileGlobalFrame
        let windowFrame = window.convert(globalFrame, from: nil)
        guard windowFrame.width > 1, windowFrame.height > 1 else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = min(window.screen.scale, 1.5)
        format.opaque = false
        let image = UIGraphicsImageRenderer(
            size: windowFrame.size,
            format: format
        ).image { context in
            context.cgContext.translateBy(x: -windowFrame.minX, y: -windowFrame.minY)
            if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) {
                window.layer.render(in: context.cgContext)
            }
        }
        return (image, windowFrame.size)
    }

    /// Delay presentation by one main-queue turn so the active profile tab
    /// finishes its update before the settings controller is created.
    private func openSettings() {
        guard !showSettings else { return }
        BeansHaptics.tap()
        CrashReporter.shared.recordEvent("点击设置入口")
        homeRenderingPaused = true
        DispatchQueue.main.async {
            CrashReporter.shared.beginContext("settings")
            CrashReporter.shared.recordEvent("使用全屏设置容器")
            showSettings = true
        }
    }

    private func settingsScreen(_ screen: SettingsView) -> some View {
        screen
            .environmentObject(theme)
            .environmentObject(player)
            .environmentObject(auth)
            .onDisappear {
                CrashReporter.shared.endContext("settings")
            }
    }

    private var profileSettingsButton: some View {
        Button {
            openSettings()
        } label: {
            Image(systemName: isNativeClean ? "gearshape" : "gearshape.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.beansLabel)
                .frame(width: 44, height: 44)
                .background {
                    BeansGlass(shape: Circle(), forceLiquid: true)
                }
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(GlassPressButtonStyle())
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .zIndex(10)
        .accessibilityLabel("设置")
    }

    /// 顶部只有一个颜色切换按钮（标题已去掉，页面本身就是设置）
    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("设置")
                    .font(BeansFont.appFont(30, .bold))
                    .foregroundStyle(Color.beansLabel)
            }
            Spacer()
            profileLicenseStatusButton
        }
        .padding(.top, 8)
    }

    private var appleHeader: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("设置")
                        .font(BeansFont.appFont(30, .bold))
                        .foregroundStyle(Color.beansLabel)
                }
                Spacer(minLength: 12)
                profileLicenseStatusButton
            }
            Rectangle()
                .fill(Color.beansLabel.opacity(0.10))
                .frame(height: 1)
        }
        .padding(.top, 4)
    }


    /// 「我的」页顶部的设置搜索框（和设置里的搜索共用一份关键词）
    private var profileSettingsSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.beansComment)
            TextField("搜索设置", text: $profileSettingsSearch)
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansLabel)
                .submitLabel(.search)
            if !profileSettingsSearch.isEmpty {
                Button {
                    profileSettingsSearch = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.beansComment)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background {
            BeansGlass(shape: Capsule())
        }
        .overlay {
            Capsule()
                .strokeBorder(Color.beansLabel.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    /// 页面最底部：听歌时长 + 关注的歌手
    private var profileStatsCard: some View {
        HStack(spacing: 0) {
            profileStat(
                title: isEnglish ? "Listening time" : "听歌时长",
                value: player.formattedListeningDuration,
                icon: "clock"
            )

            Rectangle()
                .fill(Color.beansLabel.opacity(0.10))
                .frame(width: 1, height: 30)
                .padding(.horizontal, 12)

            followedArtistsEntry(isEnglish: isEnglish)
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    /// 和「下载管理」同款的入口卡：图标块 + 标题 + 说明 + 箭头
    private func profileEntryCard(for group: SettingsGroupFocus, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: group.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(group.tint)
                    .frame(width: 34, height: 34)
                    .background(group.tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text(group.subtitle)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }

    private var sourceManagerCard: some View {
        Button {
            BeansHaptics.tap()
            showProfileSourceManager = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 34, height: 34)
                    .background(Color.beansAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("音源管理")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("导入、检测、排序自定义音源")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }

    private var localSongsCard: some View {
        Button {
            BeansHaptics.tap()
            showLocalSongs = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 34, height: 34)
                    .background(Color.beansAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地歌曲")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("离线曲库 · 从文件或已下载导入")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }

    private var downloadManagerCard: some View {
        Button {
            BeansHaptics.tap()
            showDownloadManager = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 34, height: 34)
                    .background(Color.beansAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("下载管理")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("查看、删除或导出已下载的歌曲")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let _ = theme.accent
        ZStack {
            if forceHomeBackdrop || !usesSharedRootBackdrop {
                // 头像入口作为主页延伸时始终沿用主页壁纸；常规“我的”页继续遵循同步开关。
                GlassBackdrop(
                    customColor: forceHomeBackdrop ? theme.customBackground : (theme.backgroundSyncAll ? theme.customBackground : nil),
                    homeMode: forceHomeBackdrop
                )
            }
            // 实例级 UITabBar 清透风格（固定全透明，无需调节）
            TabBarAppearanceConfigurator()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: isNativeClean ? 26 : 22) {
                    if isNativeClean {
                        appleHeader
                    } else {
                        header
                    }
                    profileSettingsSearchField
                    if !profileSettingsSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        SettingsView(embedded: true, externalSearch: $profileSettingsSearch)
                            .environmentObject(theme)
                            .environmentObject(player)
                            .environmentObject(auth)
                    }
                    localSongsCard
                    profileEntryCard(for: .theme) { focusedSettingsGroup = .theme }
                    profileEntryCard(for: .playback) { focusedSettingsGroup = .playback }
                    profileEntryCard(for: .account) { focusedSettingsGroup = .account }
                    // 下载管理比备份更常用，往上挪；备份清理这类低频操作压到最后
                    downloadManagerCard
                    profileEntryCard(for: .backup) { focusedSettingsGroup = .backup }
                    sourceManagerCard
                }
                .padding(.horizontal, isNativeClean ? 24 : 16)
                .padding(.top, isNativeClean ? 14 : 8)
                .padding(.bottom, 24)
                .beansAdaptiveContentWidth()
            }
            .beansScrollIndicatorsHidden()
            .scrollBounceBehavior(.basedOnSize)
            .sheet(item: $focusedSettingsGroup) { group in
                Group {
                    if group == .theme {
                        ThemeSettingsSheet()
                            .environmentObject(theme)
                    } else {
                        FocusedSettingsSheet(group: group, onClose: { focusedSettingsGroup = nil })
                            .environmentObject(theme)
                            .environmentObject(player)
                            .environmentObject(auth)
                    }
                }
            }

            if let themeRevealSnapshot {
                BeansProfileThemeRevealOverlay(
                    snapshot: themeRevealSnapshot,
                    origin: themeRevealOrigin,
                    progress: themeRevealProgress
                )
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: BeansProfileGlobalFrameKey.self,
                    value: proxy.frame(in: .global)
                )
            }
        }
        .onPreferenceChange(BeansProfileGlobalFrameKey.self) { frame in
            profileGlobalFrame = frame
        }
        .task {
            guard !didRefreshProfileAccount else { return }
            didRefreshProfileAccount = true
            await auth.refreshAccount()
            if qqAuth.isLoggedIn {
                await qqAuth.fetchVIPStatus()
            }
        }
        .background {
            HighRefreshConfigurator()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        // The avatar-presented profile is its own sheet, so its content must
        // receive the selected color scheme instead of only the backdrop.
        .modifier(BeansRadioAwareAppearance(musicMode: themeMode))
        .sheet(isPresented: $showProfileSourceManager) {
            ThirdPartySourceManagerSheet()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showDownloadManager) {
            DownloadLibraryView()
        }
        .fullScreenCover(isPresented: $showLocalSongs) {
            LocalSongsView()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showFollowedArtists) {
            FollowedArtistsSheet()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showHistory) {
            HistoryView()
                .environmentObject(player)
                .environmentObject(auth)
                .environmentObject(theme)
        }
        .sheet(isPresented: $showAvatarPicker) {
            AvatarMediaPicker { selection in
                if selection.isVideo {
                    avatarStore.saveVideo(data: selection.data, fileExtension: selection.fileExtension)
                } else {
                    avatarStore.save(data: selection.data)
                }
            }
        }
        .sheet(isPresented: $showProfileNameBackgroundPicker) {
            AvatarMediaPicker { selection in
                profileNameBackgroundStore.save(data: selection.data, fileExtension: selection.fileExtension)
            }
        }
        .sheet(isPresented: $showSettings) {
            settingsScreen(SettingsView(onClose: { showSettings = false }))
                .modifier(BeansSheetModifier(detents: [.fraction(0.62), .large], dragIndicator: true))
                .modifier(SettingsLiquidSheetPresentation())
        }
        .sheet(item: $updateShareFile, onDismiss: cleanupUpdateShareFile) { item in
            ShareSheet(items: [item.url])
        }
        .overlay {
            if showDownloadOverlay { downloadProgressOverlay }
        }
        .alert("下载新版", isPresented: $showDownloadOutcome, presenting: downloadOutcome) { outcome in
            switch outcome {
            case .success:
                Button("好", role: .cancel) {}
            case .failure:
                Button("好", role: .cancel) {}
                Button("前往更新页") {
                    if let info = pendingUpdateInfo {
                        UIApplication.shared.open(info.htmlURL)
                    }
                }
            }
        } message: { outcome in
            switch outcome {
            case .success(let fileName):
                Text("新版 IPA 已下载完成，但未能打开分享面板。\n文件名：\(fileName)")
            case .failure(let message):
                Text("下载失败：\(message)")
            }
        }
    }

    /// 下载进度浮层（居中卡片，兼容所有系统版本）
    private var downloadProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.beansHighlight)
                    Text("正在下载新版 IPA")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                }
                if ipaDownloader.progress >= 0 {
                    ProgressView(value: ipaDownloader.progress)
                        .progressViewStyle(.linear)
                        .tint(Color.beansAmber)
                    Text("\(Int(ipaDownloader.progress * 100))%")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                } else {
                    ProgressView()
                        .tint(Color.beansAmber)
                    Text("正在连接下载服务器…")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                EmptyView()
            }
            .padding(22)
            .frame(maxWidth: 300)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .beansCardShadow(radius: 12, y: 6)
            .padding(32)
        }
        .transition(.opacity)
    }

    private var customAvatarCard: some View {
        VStack(spacing: 15) {
            HStack(spacing: 13) {
                Button {
                    BeansHaptics.tap()
                    showAvatarPicker = true
                } label: {
                    BeansAvatarView(remoteURL: nil, size: 58, useCustom: true)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "camera.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.white)
                                .frame(width: 20, height: 20)
                                .background(Color.beansAmber, in: Circle())
                                .overlay(Circle().stroke(Color.beansBackground, lineWidth: 2))
                        }
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.94))

                VStack(alignment: .leading, spacing: 5) {
                    TextField(isEnglish ? "Nickname" : "自定义昵称", text: $customNickname)
                        .font(BeansFont.appFont(17, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .textFieldStyle(.plain)
                        .lineLimit(1)
                    compactIdentityButton
                }
                Spacer(minLength: 8)
                Button {
                    BeansHaptics.tap()
                    showProfileNameBackgroundPicker = true
                } label: {
                    Image(systemName: "waveform")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.9))
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.55)
                        .onEnded { _ in
                            guard profileNameBackgroundStore.url != nil else {
                                ToastCenter.shared.show("当前没有名片背景")
                                return
                            }
                            BeansHaptics.medium()
                            profileNameBackgroundStore.clear()
                            ToastCenter.shared.show("已清除名片背景")
                        }
                )
                .accessibilityLabel("更换昵称区域背景")
                .accessibilityHint("长按可清除当前名片背景")
            }

            Rectangle()
                .fill(Color.beansLabel.opacity(0.10))
                .frame(height: 1)

            HStack(spacing: 0) {
                profileStat(
                    title: isEnglish ? "Listening time" : "听歌时长",
                    value: player.formattedListeningDuration,
                    icon: "clock"
                )

                Rectangle()
                    .fill(Color.beansLabel.opacity(0.10))
                    .frame(width: 1, height: 30)
                    .padding(.horizontal, 12)

                followedArtistsEntry(isEnglish: isEnglish)
            }
        }
        .padding(16)
        .background {
            Group {
                if let backgroundURL = profileNameBackgroundStore.url {
                    ZStack {
                        BeansProfileNameBackgroundView(url: backgroundURL)
                            .opacity(0.72)
                        LinearGradient(
                            colors: [
                                Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08),
                                Color.black.opacity(colorScheme == .dark ? 0.12 : 0.02)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
                } else {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            // Animated media hosts can otherwise retain a UIKit hit-test view
            // above the profile header after a name-background upload.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .beansCardShadow(radius: 8, y: 3)
    }

    private var compactIdentityButton: some View {
        let _ = publicIDRevision
        let isExclusive = usesExclusiveIDBadge
        return Button {
            UIPasteboard.general.string = DeviceIdentity.publicID
            BeansHaptics.tap()
            ToastCenter.shared.show("用户 ID 已复制")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isExclusive ? "crown.fill" : "number.circle.fill")
                    .font(.system(size: 9, weight: .bold))
                Text(isExclusive ? "专属 ID · \(DeviceIdentity.publicID)" : "ID · \(DeviceIdentity.publicID)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(isExclusive ? Color(red: 1.0, green: 0.89, blue: 0.52) : Color(red: 0.30, green: 0.34, blue: 0.40))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                if isExclusive {
                    BeansExclusiveIDBadgeSurface(style: exclusiveBadgeStyle)
                } else {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.82), Color(red: 0.62, green: 0.66, blue: 0.73).opacity(0.72)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay {
                            Capsule().strokeBorder(Color.white.opacity(0.72), lineWidth: 0.7)
                        }
                        .shadow(color: Color.black.opacity(0.10), radius: 4, y: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("用户 ID \(DeviceIdentity.publicID)，点击复制")
    }
    private func profileStat(title: String, value: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(BeansFont.appFont(11, .medium))
                    .foregroundStyle(Color.beansSecondary)
                Text(value)
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 「我的」页听歌时长右侧：关注的歌手折叠入口，点开才看全部。
    private func followedArtistsEntry(isEnglish: Bool) -> some View {
        let _ = followedStore.revision
        let count = followedStore.artists.count
        return Button {
            BeansHaptics.tap()
            showFollowedArtists = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isEnglish ? "Artists" : "关注歌手")
                        .font(BeansFont.appFont(11, .medium))
                        .foregroundStyle(Color.beansSecondary)
                    HStack(spacing: 3) {
                        Text(count == 0 ? "—" : "\(count) 位")
                            .font(BeansFont.appFont(15, .semibold))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                        if count > 0 {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.beansComment)
                        }
                    }
                }
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
        .accessibilityLabel(isEnglish ? "Followed artists, \(count)" : "关注的歌手 \(count) 位，点击查看全部")
    }

    private var easterEggCard: some View {
        Button {
            BeansHaptics.tap()
            switch easterEggStep {
            case 0:
                easterEggStep = 1
                easterEggPrompt = ["再点一下", "求你了，再点一下", "哥哥我要来了"].randomElement() ?? "再点一下"
            case 1:
                easterEggStep = 2
                easterEggPrompt = ["最后一下！！", "马上出来了！！", "啊啊我要来了"].randomElement() ?? "最后一下！！"
            default:
                NotificationCenter.default.post(name: .beansEasterEggRequested, object: nil)
                easterEggStep = 0
                easterEggPrompt = "点我有惊喜"
            }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                Text(easterEggPrompt)
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.65))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    private var userCard: some View {
        VStack(spacing: 16) {
            Button {
                BeansHaptics.tap()
                // 统一账号面板：网易云 + QQ 音乐登录整合在一起
                showAccountHub = true
            } label: {
                HStack(spacing: 14) {
                    // 头像：主题渐变描边环
                    BeansAvatarView(remoteURL: auth.user?.avatarURL, size: 64, useCustom: true)
                    .background(Color.beansGlassFill, in: Circle())

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(auth.user?.nickname ?? (auth.isLoggedIn ? (isEnglish ? "NetEase Cloud Music Logged In" : "网易云音乐已登录") : (isEnglish ? "Guest · Tap to Sign In" : "免登录 · 点击登录")))
                                .font(BeansFont.appFont(20, .bold))
                                .foregroundStyle(Color.beansLabel)
                                .lineLimit(1)
                            if auth.isLoggedIn, let badge = auth.user?.vipBadge {
                                VIPBadgeView(text: badge)
                            }
                        }
                        Text(accountStatusLine)
                            .font(BeansFont.appFont(12, .regular, .monospaced))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.7))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if auth.isLoggedIn || qqAuth.isLoggedIn || kugouAuth.isLoggedIn || conceptAuth.isLoggedIn {
                platformStatusRow
            }
        }
        .padding(16)
        .background {
                        BeansGlass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .beansCardShadow(radius: 10, y: 4)
    }

    /// 每个登录平台单独展示登录成功状态（网易云 / QQ 音乐）
    private var platformStatusRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if auth.isLoggedIn {
                platformChip(imageName: "BrandNetease", name: "网易云音乐", status: auth.user?.nickname ?? "已登录", badge: auth.user?.vipBadge)
            }
            if qqAuth.isLoggedIn {
                platformChip(imageName: "BrandQQ", name: "QQ 音乐", status: qqAuth.nickname.isEmpty ? "已登录" : qqAuth.nickname, badge: qqAuth.vipBadge)
            }
            if kugouAuth.isLoggedIn {
                platformChip(imageName: "BrandKugou", name: "酷狗音乐", status: kugouAuth.nickname.isEmpty ? "已登录" : kugouAuth.nickname, badge: kugouAuth.vipBadge)
            }
            if conceptAuth.isLoggedIn {
                platformChip(imageName: "BrandKugou", name: "酷狗概念版", status: conceptAuth.nickname.isEmpty ? "已登录" : conceptAuth.nickname, badge: conceptAuth.vipBadge)
            }
        }
        .padding(.top, 2)
    }

    private func platformChip(imageName: String, name: String, status: String, badge: String?) -> some View {
        HStack(spacing: 6) {
            Image(imageName)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
            Text(name)
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color.beansLabel)
            Text(status)
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let badge {
                VIPBadgeView(text: badge)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background { BeansSurface(shape: Capsule()) }
    }



    /// 壁纸格子：点击应用为当前背景；使用中的壁纸显示主题色边框+勾选；右上角删除
    private func wallpaperCell(path: String) -> some View {
        let isActive = path == theme.backgroundImagePath
        return ZStack(alignment: .topTrailing) {
            Button {
                BeansHaptics.tap()
                theme.applyWallpaper(at: path)
            } label: {
                Group {
                    if let img = BeansImageFileCache.image(at: path) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.beansGlassFill
                    }
                }
                .frame(height: 108)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.beansAmber)
                            .background { BeansSurface(shape: Circle()) }
                            .padding(5)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                BeansHaptics.medium()
                theme.deleteWallpaper(at: path)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 28, height: 28)
                    .background { BeansSurface(shape: Circle()) }
                    .clipShape(Circle())
                    .contentShape(Circle())
                    .padding(6)
            }
            .buttonStyle(.plain)
            .zIndex(2)
        }
    }

    /// 功能宫格：常用功能统一整合排版
    private var featuresGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "我的功能")
            VStack(spacing: 12) {
                featureCell(icon: "clock.arrow.circlepath", title: "播放历史", subtitle: String(format: NSLocalizedString("最近播放 %d 首", comment: ""), player.history.count)) {
                    showHistory = true
                }
                featureCell(icon: hasVisibleAccountLogin ? "checkmark.seal.fill" : "globe", title: isEnglish ? "Accounts and Sign-in" : "账号与登录", subtitle: hasVisibleAccountLogin ? accountStatusLine : (isEnglish ? "Sign in to \(displayPlatformSummary)" : "登录 \(displayPlatformSummary)")) {
                    BeansHaptics.tap()
                    showAccountHub = true
                }
            }
        }
    }

    private func featureCell(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 34, height: 34)
                    .background(Color.beansGlassFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(title))
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)
                    Text(subtitle)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(2)
                        .minimumScaleFactor(0.78)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background {
                                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }

    private func startAutoDownload(info: UpdateChecker.ReleaseInfo, assetURL: URL) {
        showDownloadOverlay = true
        Task {
            do {
                let url = try await ipaDownloader.download(assetURL: assetURL, version: info.version)
                await MainActor.run {
                    showDownloadOverlay = false
                    updateShareFileURL = url
                    updateShareFile = ShareFileItem(url: url)
                }
            } catch {
                await MainActor.run {
                    showDownloadOverlay = false
                    downloadOutcome = .failure(message: error.localizedDescription)
                    showDownloadOutcome = true
                }
            }
        }
    }

    private func cleanupUpdateShareFile() {
        guard let url = updateShareFileURL else { return }
        try? FileManager.default.removeItem(at: url)
        updateShareFile = nil
        updateShareFileURL = nil
    }
}

// MARK: - 统一账号登录面板（网易云 + QQ 音乐整合）

struct AccountHubSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var kugouAuth = KugouMusicAuth.shared
    @ObservedObject private var kuwoAuth = KuwoAuth.shared
    @ObservedObject private var conceptAuth = KugouConceptAuth.shared
    @ObservedObject private var conceptVip = KugouConceptVipStore.shared
    @ObservedObject private var platformPrefs = PlatformPreferenceStore.shared
    @AppStorage("beans.language") private var languageRaw = AppLanguage.chinese.rawValue
    @Environment(\.dismiss) private var dismiss

    @State private var showNeteaseLogin = false
    @State private var showQQLogin = false
    @State private var showKugouLogin = false
    @State private var showKugouConceptLogin = false
    @State private var showKuwoLogin = false
    @State private var detailPlatform: AccountPlatformKind?

    private var isEnglish: Bool { languageRaw == AppLanguage.english.rawValue }
    private var displayPlatformSummary: String {
        if !isEnglish { return platformPrefs.summaryText }
        return platformPrefs.enabledSearchProviders.map { provider in
            switch provider {
            case .netease: return "NetEase Cloud Music"
            case .qq: return "QQ Music"
            case .kugou: return "Kugou Music"
            case .qishui: return "Qishui Music"
            case .bilibili: return "Bilibili"
            }
        }.joined(separator: " / ")
    }

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionHeader(title: "账号")
                        // 这里是「管理账号」的地方：三个平台的卡片一律常驻。
                        // 以前跟着「平台显示」的开关走，用户一关网易云，登录卡也跟着消失，
                        // 看着就像账号被删了。
                        neteaseCard
                        qqCard
                        kuwoCard
                        kugouCard
                        kugouConceptCard
                    }
                    .padding(16)
                }
                .beansScrollIndicatorsHidden()
            }
            .navigationTitle("账号登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showNeteaseLogin) {
            LoginView()
                .environmentObject(auth)
                .environmentObject(theme)
        }
        .sheet(isPresented: $showQQLogin) {
            QQLoginSheet()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showKugouLogin) {
            KugouLoginSheet()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showKugouConceptLogin) {
            KugouConceptLoginSheet()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showKuwoLogin) {
            KuwoLoginSheet()
                .environmentObject(theme)
        }
        .sheet(item: $detailPlatform) { platform in
            AccountDetailView(platform: platform)
                .environmentObject(auth)
                .environmentObject(theme)
        }
    }

    /// 网易云账号卡片
    private var neteaseCard: some View {
        Button {
            BeansHaptics.tap()
            if auth.isLoggedIn { detailPlatform = .netease } else { showNeteaseLogin = true }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.white.opacity(0.06))
                        .frame(width: 48, height: 48)
                    Image("BrandNetease")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("网易云音乐")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    HStack(spacing: 6) {
                        Group {
                            if auth.isLoggedIn {
                                Text(auth.user?.nickname ?? NSLocalizedString("已登录", comment: ""))
                            } else {
                                Text(LocalizedStringKey("未登录 · 扫码登录同步歌单"))
                            }
                        }
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        if auth.isLoggedIn, let badge = auth.user?.vipBadge {
                            VIPBadgeView(text: badge)
                        }
                    }
                }
                Spacer()
                Text(auth.isLoggedIn ? "详情" : "登录")
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background { BeansSurface(shape: Capsule()) }
            }
            .padding(14)
            .background {
                                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }

    /// QQ 音乐账号卡片
    private var qqCard: some View {
        Button {
            BeansHaptics.tap()
            if qqAuth.isLoggedIn { detailPlatform = .qq } else { showQQLogin = true }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.white.opacity(0.06))
                        .frame(width: 48, height: 48)
                    Image("BrandQQ")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("QQ 音乐")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    HStack(spacing: 6) {
                        Group {
                            if qqAuth.isLoggedIn {
                                Text(qqAuth.nickname.isEmpty ? NSLocalizedString("已登录", comment: "") : qqAuth.nickname)
                            } else {
                                Text(LocalizedStringKey("未登录 · 网页 / 扫码 / Cookie 登录"))
                            }
                        }
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        if qqAuth.isLoggedIn, let badge = qqAuth.vipBadge {
                            VIPBadgeView(text: badge)
                        }
                    }
                }
                Spacer()
                Text(qqAuth.isLoggedIn ? "详情" : "登录")
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background { BeansSurface(shape: Capsule()) }
            }
            .padding(14)
            .background {
                                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }

    /// 酷我音乐账号卡片
    private var kuwoCard: some View {
        Button {
            BeansHaptics.tap()
            if kuwoAuth.isLoggedIn { detailPlatform = .kuwo } else { showKuwoLogin = true }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.white.opacity(0.06))
                        .frame(width: 48, height: 48)
                    Image(systemName: "music.note")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color(red: 0.10, green: 0.62, blue: 0.96))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("酷我音乐")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text(kuwoAuth.isLoggedIn ? "已登录 · 解析带登录态，不再出试听口播" : "未登录 · 网页登录或粘贴 Cookie")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                Spacer()
                Text(kuwoAuth.isLoggedIn ? "详情" : "登录")
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background { BeansSurface(shape: Capsule()) }
            }
            .padding(14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }

    private var kugouCard: some View {
        Button {
            BeansHaptics.tap()
            if kugouAuth.isLoggedIn { detailPlatform = .kugou } else { showKugouLogin = true }
        } label: {
            HStack(spacing: 14) {
                Image("BrandKugou")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: Color(red: 0.08, green: 0.43, blue: 1.0).opacity(0.22), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text("酷狗音乐")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    HStack(spacing: 6) {
                        Group {
                            if kugouAuth.isLoggedIn {
                                Text(kugouAuth.nickname.isEmpty ? NSLocalizedString("已登录", comment: "") : kugouAuth.nickname)
                            } else {
                                Text(LocalizedStringKey("未登录 · App 扫码同步歌单"))
                            }
                        }
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        if kugouAuth.isLoggedIn, let badge = kugouAuth.vipBadge {
                            VIPBadgeView(text: badge)
                        }
                    }
                }
                Spacer()
                Text(kugouAuth.isLoggedIn ? "详情" : "登录")
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background { BeansSurface(shape: Capsule()) }
            }
            .padding(14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
    }


    private var kugouConceptCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                BeansHaptics.tap()
                if conceptAuth.isLoggedIn { detailPlatform = .kugouConcept } else { showKugouConceptLogin = true }
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(red: 0.08, green: 0.43, blue: 1.0).opacity(0.16))
                            .frame(width: 48, height: 48)
                        Image(systemName: "music.note.tv")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(Color(red: 0.08, green: 0.43, blue: 1.0))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("酷狗概念版")
                                .font(BeansFont.appFont(15, .semibold))
                                .foregroundStyle(Color.beansLabel)
                            if conceptAuth.isLoggedIn, let badge = conceptAuth.vipBadge {
                                VIPBadgeView(text: badge)
                            }
                        }
                        Text(conceptAuth.isLoggedIn
                             ? (conceptAuth.nickname.isEmpty ? "已登录" : conceptAuth.nickname)
                             : "未登录 · 主号拿不到时用它的账号，还能听歌领会员")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer()
                    Text(conceptAuth.isLoggedIn ? "详情" : "登录")
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background { BeansSurface(shape: Capsule()) }
                }
                .padding(14)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.97))
        }
    }

}

// MARK: - 设置页（外观 + 歌词翻译，从「我的」右上角齿轮进入）

/// 「我的」页里的设置入口分组。
enum SettingsGroupFocus: String, Identifiable, Hashable {
    case account
    case theme
    case playback
    case backup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .account: return "账号登录"
        case .theme: return "主题壁纸"
        case .playback: return "播放设置"
        case .backup: return "备份清理"
        }
    }

    var subtitle: String {
        switch self {
        case .account: return "网易云、QQ 音乐、酷狗、酷我账号"
        case .theme: return "外观、字体、静态壁纸、底栏"
        case .playback: return "平台显示、音质、均衡器、播放行为"
        case .backup: return "导出、导入、缓存清理、诊断"
        }
    }

    var icon: String {
        switch self {
        case .account: return "person.crop.circle.badge.checkmark"
        case .theme: return "paintpalette.fill"
        case .playback: return "play.circle.fill"
        case .backup: return "externaldrive.fill"
        }
    }

    /// 一律跟着配色主题走：只用强调色的不同深浅做区分，
    /// 写死红色的话换了主题这几格还是红的，看着就割裂。
    var tint: Color {
        switch self {
        case .account: return Color.beansAmber
        case .theme: return Color.beansAmber.opacity(0.92)
        case .playback: return Color.beansAmber.opacity(0.84)
        case .backup: return Color.beansAmber.opacity(0.76)
        }
    }
}

/// 备份导出的进行状态。
/// 存在的理由：进度要显示在「备份清理」窗口的顶栏上，而顶栏是外面那层画的，
/// 设置页里的 @State 传不出去，所以放在单例里，两边都读同一份。
final class BackupExportStatus: ObservableObject {
    static let shared = BackupExportStatus()
    @Published var text: String?
    @Published var startedAt: Date?

    var isBusy: Bool { text != nil }

    func begin(_ text: String) {
        self.text = text
        self.startedAt = Date()
    }

    func update(_ text: String) { self.text = text }

    func finish() {
        self.text = nil
        self.startedAt = nil
    }

    /// 「已用 12 秒」，界面每一秒算一次
    func elapsedText(at date: Date = Date()) -> String {
        let seconds = Int(max(0, date.timeIntervalSince(startedAt ?? date)))
        return "已用 \(seconds) 秒"
    }
}

struct SettingsView: View {
    var onClose: (() -> Void)? = nil
    /// 嵌进「我的」页时：不画背景、不套滚动层，直接输出设置分组。
    var embedded = false
    /// 只显示某一组设置（从「我的」页单个入口进来时用）。
    var focus: SettingsGroupFocus? = nil
    /// 嵌入模式下由外部持有搜索关键词。
    var externalSearch: Binding<String>? = nil
    @AppStorage(DownloadNameOrder.storageKey) private var downloadNameOrder: DownloadNameOrder = .songFirst
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("beans.themeMode") private var themeModeRaw = BeansThemeMode.system.rawValue
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.liquid.rawValue
    @AppStorage("beans.disableLiquidGlass") private var disableLiquidGlass = false
    @AppStorage("beans.language") private var languageRaw = AppLanguage.chinese.rawValue
    @AppStorage("beans.globalFloatingEffect") private var globalFloatingEffectRaw = BeansGlobalFloatingEffect.off.rawValue
    @AppStorage("beans.globalFloatingDensity") private var globalFloatingDensity = 1.0
    @AppStorage("beans.globalFloatingSize") private var globalFloatingSize = 1.0
    @AppStorage("beans.globalFloatingSpeed") private var globalFloatingSpeed = 1.0
    @AppStorage("beans.globalFloatingText") private var globalFloatingText = "❄️"
    @AppStorage("beans.globalFloatingRotation") private var globalFloatingRotation = 0.0
    @AppStorage("beans.globalFloatingSkew") private var globalFloatingSkew = 0.0
    @AppStorage("beans.globalFloatingImageData") private var globalFloatingImageData = ""
    @AppStorage("beans.homeWallpaperBlur") private var homeWallpaperBlur = 0.0
    /// 底栏是否显示文字（关闭后只显示图标）
    @AppStorage("beans.tabLabelsVisible") private var tabLabelsVisible = true
    @AppStorage("beans.tabIconStyle") private var tabIconStyleRaw = BeansTabIconStyle.sfSymbols.rawValue
    @AppStorage("beans.legacyTabCornerRadius") private var legacyTabCornerRadius = 32.0
    @AppStorage("beans.legacyTabWidth") private var legacyTabWidth = 356.0
    @AppStorage("beans.legacyTabOffsetX") private var legacyTabOffsetX = 0.0
    @AppStorage("beans.legacyTabOffsetY") private var legacyTabOffsetY = 0.0
    /// 第三方音源播放会员歌成功时提醒，默认开启
    @AppStorage("beans.showThirdPartyVIPNotice") private var showThirdPartyVIPNotice = true
    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true
    @AppStorage("beans.audio.mixothers.v1") private var mixesWithOthers = false
    @AppStorage(PlayerScreenAwake.storageKey) private var keepScreenOn = true
    @AppStorage("beans.nowPlaying.enabled.v1") private var nowPlayingEnabled = true
    @AppStorage("beans.audioQuality") private var playbackAudioQualityRaw = BeansAudioQuality.hires.rawValue
    @AppStorage(PlayerManager.autoCrossPlatformFallbackKey) private var autoCrossPlatformFallback = true
    @AppStorage(PlayerManager.playbackSourcePreferenceKey) private var playbackSourcePreferenceRaw = PlaybackSourcePreference.automatic.rawValue
    @AppStorage(PlayerManager.strictThirdPartyCacheKey) private var strictThirdPartyCache = false
    @AppStorage(PlaybackNetdiskOption.storageKey) private var netdiskFallback = true
    @AppStorage(NetworkAudioQuality.connectionAwareKey) private var connectionAwareQuality = false
    @AppStorage(NetworkAudioQuality.wifiOfficialKey) private var wifiPlaybackAudioQualityRaw = BeansAudioQuality.hires.rawValue
    @AppStorage(NetworkAudioQuality.cellularOfficialKey) private var cellularPlaybackAudioQualityRaw = BeansAudioQuality.higher.rawValue
    @AppStorage("beans.favoriteDestination") private var favoriteDestinationRaw = FavoriteDestination.local.rawValue
    @AppStorage(BeansHaptics.enabledKey) private var hapticsEnabled = true
    @AppStorage("beans.playback.autoResumeLast") private var autoResumeLastPlayback = false
    @State private var showPlaybackDiagSheet = false
    @State private var showCrashDiagSheet = false
    @State private var listenCacheBytes: Int64 = 0
    @State private var audioCacheBytes: Int64 = 0
    @AppStorage(AudioPlaybackCache.limitDefaultsKey) private var audioCacheLimitMB = AudioPlaybackCache.defaultLimitMB
    @State private var artistPhotoCount = 0
    @State private var artistPhotoSize = "0 KB"
    @State private var downloadedPortraitCount = 0
    @State private var lyricCacheCount = 0
    @AppStorage(TryListenCacheCleaner.autoCleanDefaultsKey) private var listenCacheAutoCleanDays = 7
    @AppStorage("beans.preload.enabled") private var preloadEnabled = true
    @AppStorage("beans.preload.count") private var preloadCount = 3
    @AppStorage("beans.preload.interval") private var preloadInterval = 1
    /// 默认只在 Wi-Fi 下预取整首，关掉就是流量下也预取（更快但费流量）
    @AppStorage("beans.preload.wifiOnly") private var preloadWifiOnly = true
    /// 边播边存：播放时顺手把整首存到本地（可断点续传），默认关
    @AppStorage(AudioMirrorStore.enabledKey) private var mirrorCacheEnabled = false
    @AppStorage("beans.labelColorHex") private var labelColorHex = ""
    @AppStorage("beans.homeGreetingText") private var homeGreetingText = ""
    @AppStorage("beans.homeGreetingSize") private var homeGreetingSize = 30.0
    @AppStorage("beans.homeGreetingHeight") private var homeGreetingHeight = 0.0
    @AppStorage("beans.homeGreetingColorHex") private var homeGreetingColorHex = ""
    @AppStorage("beans.homeGreetingLine1Size") private var homeGreetingLine1Size = 0.0
    @AppStorage("beans.homeGreetingLine2Size") private var homeGreetingLine2Size = 0.0
    @AppStorage("beans.homeGreetingLine3Size") private var homeGreetingLine3Size = 0.0
    @AppStorage("beans.homeGreetingLine1ColorHex") private var homeGreetingLine1ColorHex = ""
    @AppStorage("beans.homeGreetingLine2ColorHex") private var homeGreetingLine2ColorHex = ""
    @AppStorage("beans.homeGreetingLine3ColorHex") private var homeGreetingLine3ColorHex = ""
    @AppStorage("beans.homeGreetingLine1OffsetY") private var homeGreetingLine1OffsetY = 0.0
    @AppStorage("beans.homeGreetingLine2OffsetY") private var homeGreetingLine2OffsetY = 0.0
    @AppStorage("beans.homeGreetingLine3OffsetY") private var homeGreetingLine3OffsetY = 0.0
    @AppStorage("beans.homeGreetingLine1GradientStartHex") private var homeGreetingLine1GradientStartHex = ""
    @AppStorage("beans.homeGreetingLine2GradientStartHex") private var homeGreetingLine2GradientStartHex = ""
    @AppStorage("beans.homeGreetingLine3GradientStartHex") private var homeGreetingLine3GradientStartHex = ""
    @AppStorage("beans.homeGreetingLine1GradientEndHex") private var homeGreetingLine1GradientEndHex = ""
    @AppStorage("beans.homeGreetingLine2GradientEndHex") private var homeGreetingLine2GradientEndHex = ""
    @AppStorage("beans.homeGreetingLine3GradientEndHex") private var homeGreetingLine3GradientEndHex = ""
    @AppStorage("beans.homeGreetingGlowEnabled") private var homeGreetingGlowEnabled = false
    @AppStorage("beans.homeGreetingGlowIntensity") private var homeGreetingGlowIntensity = 0.45
    @AppStorage("beans.homeGreetingUnderline") private var homeGreetingUnderline = false
    @AppStorage("beans.homeGreetingGradient") private var homeGreetingGradient = false
    @AppStorage("beans.homeGreetingGradientStartHex") private var homeGreetingGradientStartHex = ""
    @AppStorage("beans.homeGreetingGradientEndHex") private var homeGreetingGradientEndHex = ""
    @AppStorage("beans.homeGreetingFont") private var homeGreetingFontName = ""
    @AppStorage("beans.pauseHomeRendering") private var homeRenderingPaused = false
    @AppStorage("beans.homeHideUsername") private var homeHideUsername = false
    @AppStorage("beans.homeHeaderHideSort") private var homeHeaderHideSort = false
    @AppStorage("beans.homeHeaderHideRefresh") private var homeHeaderHideRefresh = true
    @AppStorage(PlatformPreferenceStore.hidePickerKey) private var hidePlatformPicker = false
    @AppStorage("beans.home.dailySongsListStyle") private var dailySongsListStyle = false
    @ObservedObject private var sourceStore = UnblockSourceStore.shared
    @ObservedObject private var equalizer = BeansEqualizer.shared
    @AppStorage(ThirdPartyAudioQuality.storageKey) private var thirdPartyAudioQualityRaw = ThirdPartyAudioQuality.kb320.rawValue
    @AppStorage(NetworkAudioQuality.wifiThirdPartyKey) private var wifiThirdPartyAudioQualityRaw = ThirdPartyAudioQuality.flac.rawValue
    @AppStorage(NetworkAudioQuality.cellularThirdPartyKey) private var cellularThirdPartyAudioQualityRaw = ThirdPartyAudioQuality.kb320.rawValue
    @ObservedObject private var platformPrefs = PlatformPreferenceStore.shared
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var kugouAuth = KugouMusicAuth.shared
    @ObservedObject private var kugouConceptAuth = KugouConceptAuth.shared

    @State private var appearanceExpanded = false
    @State private var appearanceDetailsExpanded = false
    @State private var platformExpanded = false
    @State private var searchFilterExpanded = false
    @State private var showSearchFilterSheet = false
    @State private var playbackExpanded = false
    @State private var audioQualityExpanded = false
    @State private var showWallpaperPicker = false
    @State private var wallpaperAppearanceTarget: BeansWallpaperAppearance = .light
    @State private var showFontImporter = false
    @State private var showGreetingFontImporter = false
    /// 更新日志
    @State private var showChangelog = false
    @State private var backupDoc: BackupDocument?
    @State private var showExportBackup = false
    @State private var showRestorePicker = false
    @State private var pendingRestore: [String: Any]?
    @State private var showRestoreConfirm = false
    @State private var showSourceManager = false
    @State private var showEqualizer = false
    @State private var backupExpanded = false
    /// 缓存清理 / 分析诊断：一级菜单里的两个折叠入口，默认收起
    @State private var cacheCleanupExpanded = false
    @State private var diagnosticsExpanded = false
    @State private var backupIncludeAccounts = true
    @State private var backupIncludeWallpapers = false
    @State private var backupIncludePhotos = true
    @State private var backupMessage: String?
    /// 导出备份的进度文案（nil 表示空闲）：文件多的时候让用户看得见在干活
    @ObservedObject private var exportStatus = BackupExportStatus.shared
    /// 导出中就有文字；按钮标题和顶栏都读这一个
    private var backupBusyText: String? { exportStatus.text }
    @State private var clearingImageCache = false
    @State private var showAccountHub = false
    @State private var cloudDiskExpanded = false
    @State private var showCloudDisk = false
    @State private var showNeteaseCloudDisk = false
    @State private var showQQCloudDisk = false
    @State private var updateResult: UpdateChecker.CheckResult?
    @State private var showUpdateResult = false
    // 「检查更新」折叠区：开关 + 手动检查 + 弹窗 + 就地下载
    @State private var updateSectionExpanded = false
    @State private var aboutSectionExpanded = false
    @State private var manualCheckingUpdate = false
    @State private var manualUpdateInfo: UpdateChecker.ReleaseInfo?
    @State private var showManualUpdatePrompt = false
    // 摇一摇切歌：一根四档条兼管开关和灵敏度，入口默认收起
    @StateObject private var shakeStore = ShakeToSkipStore.shared
    @State private var shakeExpanded = false
    /// 直播那条默认是折叠的，点一下才展开
    @State private var liveExpanded = false
    /// 直播 tab 要不要显示。初始值直接从存储读，默认开着
    @State private var liveTabOn = (UserDefaults.standard.object(forKey: "beans.tab.live.visible") as? Bool ?? true)
    // 视频来源：排序 + 开关，默认收起
    @StateObject private var videoSourceStore = VideoSourceOrderStore.shared
    @State private var videoSourceExpanded = false
    /// 启动时打开哪一页：music / radio
    @AppStorage("beans.launchPage") private var launchPage = "music"
    @AppStorage(UpdateChecker.autoCheckKey) private var autoCheckUpdate = true
    @ObservedObject private var updateDownloader = IPADownloader.shared
    @State private var downloadedIPA: URL?
    @State private var showUpdateShare = false
    @State private var isDownloadingUpdate = false
    /// 让「上次检查」那一行在检查完能跟着刷新
    @State private var lastCheckTick = 0
    @State private var downloadOutcome: DownloadOutcome?
    @State private var showDownloadOutcome = false
    @State private var disclaimerExpanded = false
    @State private var showFloatingImagePicker = false
    @State private var showTabVisibilitySettings = false
    @State private var settingsSearchLocal = ""
    @State private var settingsContentReady = false
    @State private var runtimeEnvironmentExpanded = false
    @AppStorage(BeansLockScreenArtwork.enabledKey) private var lockScreenImmersiveArtworkEnabled = true
    @AppStorage(BeansImmersiveDetailHeader.enabledKey) private var immersiveDetailEnabled = true

    private var themeMode: BeansThemeMode {
        BeansThemeMode(rawValue: themeModeRaw) ?? .system
    }

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    private var usesCustomWallpaper: Bool {
        theme.backgroundSyncAll && theme.customBackgroundImage(for: colorScheme) != nil
    }

    /// iOS/iPadOS 26 and earlier can tear down a large full-screen SwiftUI tree
    /// while its presenting tab is being recomputed.  Present a stable shell
    /// first, then attach the existing settings content on the next run loop.
    private var defersSettingsContentForCompatibility: Bool {
        if #available(iOS 27, *) { return false }
        return true
    }

    private func settingsMatches(_ terms: String...) -> Bool {
        let query = settingsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return terms.joined(separator: " ").localizedCaseInsensitiveContains(query)
    }

    private var customSourceCount: Int {
        sourceStore.managementVisibleSources.count
    }

    private var thirdPartyAudioQualityOptions: [ThirdPartyAudioQuality] {
        let options = sourceStore.availableThirdPartyQualities()
        return options.isEmpty ? ThirdPartyAudioQuality.allCases : options
    }

    private var thirdPartyAudioQualitySelection: Binding<ThirdPartyAudioQuality> {
        Binding(
            get: {
                let stored = ThirdPartyAudioQuality(sourceValue: thirdPartyAudioQualityRaw) ?? .kb320
                return thirdPartyAudioQualityOptions.first(where: { $0 == stored }) ?? thirdPartyAudioQualityOptions.first ?? .kb320
            },
            set: { newValue in
                thirdPartyAudioQualityRaw = newValue.rawValue
            }
        )
    }

    private var thirdPartyAudioQualityTitle: String {
        beansLocalized("第三方音源音质", "Third-party source quality")
    }

    private var thirdPartyAudioQualityHint: String {
        beansLocalized("会优先按所选音质解析第三方音源，不可用时会自动降级。", "Third-party sources will try the selected quality first and downgrade automatically when unavailable.")
    }

    private var thirdPartyAudioQualityOptionsSignature: String {
        thirdPartyAudioQualityOptions.map(\.rawValue).joined(separator: ",")
    }

    @ViewBuilder
    private func liquidQualityOptionBackground(selected: Bool) -> some View {
        ZStack {
            BeansGlass(shape: Capsule())
            if selected {
                Capsule()
                    .fill(Color.beansAmber.opacity(0.16))
            }
        }
    }

    private func normalizeThirdPartyAudioQualitySelection() {
        let valid = thirdPartyAudioQualityOptions.first(where: { $0.rawValue == thirdPartyAudioQualityRaw }) ?? thirdPartyAudioQualityOptions.first ?? .kb320
        if valid.rawValue != thirdPartyAudioQualityRaw {
            thirdPartyAudioQualityRaw = valid.rawValue
        }
    }

    private var playbackAudioQualitySelection: Binding<BeansAudioQuality> {
        Binding(
            get: { BeansAudioQuality(rawValue: playbackAudioQualityRaw) ?? .hires },
            set: { playbackAudioQualityRaw = $0.rawValue }
        )
    }

    private var wifiPlaybackAudioQualitySelection: Binding<BeansAudioQuality> {
        Binding(
            get: { BeansAudioQuality(rawValue: wifiPlaybackAudioQualityRaw) ?? .hires },
            set: { wifiPlaybackAudioQualityRaw = $0.rawValue }
        )
    }

    private var cellularPlaybackAudioQualitySelection: Binding<BeansAudioQuality> {
        Binding(
            get: { BeansAudioQuality(rawValue: cellularPlaybackAudioQualityRaw) ?? .higher },
            set: { cellularPlaybackAudioQualityRaw = $0.rawValue }
        )
    }

    private var wifiThirdPartyAudioQualitySelection: Binding<ThirdPartyAudioQuality> {
        thirdPartyAudioQualityBinding(rawValue: $wifiThirdPartyAudioQualityRaw)
    }

    private var cellularThirdPartyAudioQualitySelection: Binding<ThirdPartyAudioQuality> {
        thirdPartyAudioQualityBinding(rawValue: $cellularThirdPartyAudioQualityRaw)
    }

    private func thirdPartyAudioQualityBinding(rawValue: Binding<String>) -> Binding<ThirdPartyAudioQuality> {
        Binding(
            get: {
                let stored = ThirdPartyAudioQuality(sourceValue: rawValue.wrappedValue) ?? .kb320
                return thirdPartyAudioQualityOptions.first(where: { $0 == stored }) ?? thirdPartyAudioQualityOptions.first ?? .kb320
            },
            set: { rawValue.wrappedValue = $0.rawValue }
        )
    }

    private var playbackQualitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(beansLocalized("播放音质", "Playback quality"))
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text(beansLocalized("按列表选择，无法使用时会由平台自动降级。", "Choose a quality below; the platform will downgrade automatically when unavailable."))
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(BeansAudioQuality.allCases) { quality in
                        let selected = playbackAudioQualitySelection.wrappedValue == quality
                        Button {
                            playbackAudioQualitySelection.wrappedValue = quality
                            BeansHaptics.select()
                        } label: {
                            HStack(spacing: 5) {
                                Text(quality.displayName)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                }
                            }
                            .font(BeansFont.appFont(12, selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.beansAmber : Color.beansLabel)
                            .padding(.horizontal, 12)
                            .frame(height: 31)
                            .background {
                                liquidQualityOptionBackground(selected: selected)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }

    private var homeGreetingLines: [String] {
        let custom = homeGreetingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if custom.isEmpty { return ["自动问候"] }
        return custom.components(separatedBy: .newlines)
    }

    private func greetingLineSizeBinding(_ index: Int) -> Binding<Double> {
        Binding(
            get: {
                switch index {
                case 0: return homeGreetingLine1Size > 0 ? homeGreetingLine1Size : homeGreetingSize
                case 1: return homeGreetingLine2Size > 0 ? homeGreetingLine2Size : homeGreetingSize
                default: return homeGreetingLine3Size > 0 ? homeGreetingLine3Size : homeGreetingSize
                }
            },
            set: { value in
                switch index {
                case 0: homeGreetingLine1Size = value
                case 1: homeGreetingLine2Size = value
                default: homeGreetingLine3Size = value
                }
            }
        )
    }

    private func greetingLineColorBinding(_ index: Int) -> Binding<Color> {
        Binding(
            get: {
                let raw: String
                switch index {
                case 0: raw = homeGreetingLine1ColorHex
                case 1: raw = homeGreetingLine2ColorHex
                default: raw = homeGreetingLine3ColorHex
                }
                return Color(hex: raw) ?? (Color(hex: homeGreetingColorHex) ?? Color.beansLabel)
            },
            set: { color in
                let hex = color.hexString
                switch index {
                case 0: homeGreetingLine1ColorHex = hex
                case 1: homeGreetingLine2ColorHex = hex
                default: homeGreetingLine3ColorHex = hex
                }
            }
        )
    }

    private func greetingLineOffsetBinding(_ index: Int) -> Binding<Double> {
        Binding(
            get: {
                switch index {
                case 0: return homeGreetingLine1OffsetY
                case 1: return homeGreetingLine2OffsetY
                default: return homeGreetingLine3OffsetY
                }
            },
            set: { value in
                switch index {
                case 0: homeGreetingLine1OffsetY = value
                case 1: homeGreetingLine2OffsetY = value
                default: homeGreetingLine3OffsetY = value
                }
            }
        )
    }

    private func greetingLineGradientStartBinding(_ index: Int) -> Binding<Color> {
        Binding(
            get: {
                let raw: String
                switch index {
                case 0: raw = homeGreetingLine1GradientStartHex
                case 1: raw = homeGreetingLine2GradientStartHex
                default: raw = homeGreetingLine3GradientStartHex
                }
                return Color(hex: raw) ?? (Color(hex: homeGreetingGradientStartHex) ?? Color.beansLabel)
            },
            set: { color in
                switch index {
                case 0: homeGreetingLine1GradientStartHex = color.hexString
                case 1: homeGreetingLine2GradientStartHex = color.hexString
                default: homeGreetingLine3GradientStartHex = color.hexString
                }
            }
        )
    }

    private func greetingLineGradientEndBinding(_ index: Int) -> Binding<Color> {
        Binding(
            get: {
                let raw: String
                switch index {
                case 0: raw = homeGreetingLine1GradientEndHex
                case 1: raw = homeGreetingLine2GradientEndHex
                default: raw = homeGreetingLine3GradientEndHex
                }
                return Color(hex: raw) ?? (Color(hex: homeGreetingGradientEndHex) ?? Color.beansLabel)
            },
            set: { color in
                switch index {
                case 0: homeGreetingLine1GradientEndHex = color.hexString
                case 1: homeGreetingLine2GradientEndHex = color.hexString
                default: homeGreetingLine3GradientEndHex = color.hexString
                }
            }
        )
    }

    private func resetGreetingLineStyle(_ index: Int) {
        switch index {
        case 0:
            homeGreetingLine1Size = 0
            homeGreetingLine1ColorHex = ""
            homeGreetingLine1OffsetY = 0
            homeGreetingLine1GradientStartHex = ""
            homeGreetingLine1GradientEndHex = ""
        case 1:
            homeGreetingLine2Size = 0
            homeGreetingLine2ColorHex = ""
            homeGreetingLine2OffsetY = 0
            homeGreetingLine2GradientStartHex = ""
            homeGreetingLine2GradientEndHex = ""
        default:
            homeGreetingLine3Size = 0
            homeGreetingLine3ColorHex = ""
            homeGreetingLine3OffsetY = 0
            homeGreetingLine3GradientStartHex = ""
            homeGreetingLine3GradientEndHex = ""
        }
    }

    var body: some View {
        content
        .environment(\.beansSettingsPerformanceMode, false)
        .modifier(BeansRadioAwareAppearance(musicMode: themeMode))
        .onAppear {
            wallpaperAppearanceTarget = colorScheme == .dark ? .dark : .light
            if defersSettingsContentForCompatibility {
                DispatchQueue.main.async {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        settingsContentReady = true
                    }
                }
            } else {
                settingsContentReady = true
            }
            if #unavailable(iOS 26) {
                HighRefreshKeeper.shared.suspendTemporarily()
            }
        }
        .sheet(isPresented: $showWallpaperPicker) {
            WallpaperPhotoPicker { data in
                theme.addWallpaper(data, for: wallpaperAppearanceTarget.colorScheme)
                BeansHaptics.success()
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showFloatingImagePicker) {
            WallpaperPhotoPicker(allowsMultiple: false) { data in
                if let base64 = normalizedFloatingImageBase64(from: data) {
                    globalFloatingImageData = base64
                }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showFontImporter) {
            FontDocumentPicker { url in
                installFont(from: url)
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showGreetingFontImporter) {
            FontDocumentPicker { url in
                installGreetingFont(from: url)
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showChangelog) {
            ChangelogListView()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showUpdateShare, onDismiss: { downloadedIPA = nil }) {
            if let url = downloadedIPA {
                ShareSheet(items: [url])
            }
        }
        .overlay {
            if isDownloadingUpdate {
                updateDownloadOverlay
            }
        }
        .overlay {
            if showManualUpdatePrompt, let info = manualUpdateInfo {
                UpdatePromptOverlay(
                    info: info,
                    onOpen: {
                        showManualUpdatePrompt = false
                        // 点了「立即更新」不受当天限制，以后有新版照常弹
                        UpdateChecker.clearDismissToday()
                        if let assetURL = info.assetURL {
                            beginUpdateDownload(info: info, assetURL: assetURL)
                        } else {
                            UIApplication.shared.open(info.htmlURL)
                        }
                    },
                    onRemindLater: {
                        // 只有这一种情况才记「今天别再弹」
                        UpdateChecker.recordDismissToday()
                        showManualUpdatePrompt = false
                    },
                    onDismiss: { showManualUpdatePrompt = false }
                )
                .transition(.opacity)
                .zIndex(30)
            }
        }
        .alert("下载新版", isPresented: $showDownloadOutcome, presenting: downloadOutcome) { _ in
            Button("好", role: .cancel) {}
        } message: { outcome in
            switch outcome {
            case .success(let name):
                Text("\(name) 已下载完成")
            case .failure(let message):
                Text("下载失败：\(message)")
            }
        }
        .fileExporter(
            isPresented: $showExportBackup,
            document: backupDoc,
            contentType: .json,
            defaultFilename: "随身听设置备份-\(Self.backupDateString())"
        ) { result in
            switch result {
            case .success:
                backupMessage = "配置备份已导出"
                ToastCenter.shared.show("配置备份已导出")
            case .failure(let error):
                backupMessage = "导出失败：\(error.localizedDescription)"
                ToastCenter.shared.show("导出失败")
            }
        }
        .sheet(isPresented: $showSourceManager) {
            ThirdPartySourceManagerSheet()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showPlaybackDiagSheet) {
            PlaybackDiagSheet()
        }
        .sheet(isPresented: $showCrashDiagSheet) {
            CrashDiagnosticsSheet()
        }
        .sheet(isPresented: $showAccountHub) {
            AccountHubSheet()
                .environmentObject(auth)
                .environmentObject(theme)
        }
        .sheet(isPresented: $showCloudDisk) {
            KugouCloudDiskView()
                .environmentObject(theme)
                .environmentObject(auth)
                .environmentObject(FavoritesStore.shared)
        }
        .sheet(isPresented: $showNeteaseCloudDisk) {
            NeteaseCloudDiskView()
                .environmentObject(theme)
                .environmentObject(auth)
                .environmentObject(FavoritesStore.shared)
        }
        .sheet(isPresented: $showQQCloudDisk) {
            QQCloudDiskView()
                .environmentObject(theme)
                .environmentObject(auth)
                .environmentObject(FavoritesStore.shared)
        }
        .alert("检查更新", isPresented: $showUpdateResult, presenting: updateResult) { result in
            switch result {
            case .update(let info):
                Button("立即更新") { UIApplication.shared.open(info.htmlURL) }
                Button("取消", role: .cancel) {}
            case .upToDate, .failed:
                Button("好", role: .cancel) {}
            }
        } message: { result in
            switch result {
            case .update(let info):
                Text("发现新版本 \(info.version)，是否前往更新页？")
            case .upToDate:
                Text("当前已是最新版本")
            case .failed:
                Text("没连上 GitHub，再点一次手动检查就行。\n如果开着代理，反而是代理偶尔会拦这条路，换个节点或先关掉再试。")
            }
        }
        .sheet(isPresented: $showEqualizer) {
            EqualizerSettingsView()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showTabVisibilitySettings) {
            TabVisibilitySettingsSheet()
                .environmentObject(theme)
        }
        .fullScreenCover(isPresented: $showRestorePicker) {
            BackupDocumentPicker { url in
                handleBackupImport(url)
            }
            .ignoresSafeArea()
        }
        .confirmationDialog("导入备份将覆盖当前部分设置，是否继续？", isPresented: $showRestoreConfirm, titleVisibility: .visible) {
            Button("恢复", role: .destructive) {
                applyRestore(pendingRestore)
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            homeRenderingPaused = true
            // 设置页里不响应摇一摇，免得调档位时手一晃就切歌
            ShakeSkipMonitor.shared.setSettingsVisible(true)
        }
        .onDisappear {
            homeRenderingPaused = false
            ShakeSkipMonitor.shared.setSettingsVisible(false)
            onClose?()
            if #unavailable(iOS 26) {
                HighRefreshKeeper.shared.resumeAfterTemporaryPause()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let focus {
            ZStack {
                // 分组面板只用纯色打底：以前这里还叠了 GlassBackdrop 和
                // SettingsCompactGlassSurface 两层 UIKit 玻璃，在 sheet 里首次
                // 呈现时容易出问题，去掉后视觉上几乎看不出差别。
                Color.beansBackground
                if settingsContentReady || focus != nil {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            // 这里每一块都必须用 AnyView 擦掉具体类型。
                            // iOS 27 上这几组直接内联渲染时，SwiftUI 会把
                            // 泛型嵌套拼成极长的类型名，运行时递归解析名字
                            // 直接把栈打穿（SIGSEGV / 爆栈），所以「播放设置」
                            // 「账号登录」「备份清理」一点就闪退。整页设置那边
                            // 一直用 AnyView 包着，所以从来没崩过。
                            switch focus {
                            case .account:
                                AnyView(SettingsCatalogGroup {
                                    AnyView(accountSection)
                                })
                            case .theme:
                                AnyView(SettingsCatalogGroup {
                                    AnyView(appearanceSection)
                                    catalogDivider
                                    AnyView(wallpaperSection)
                                })
                            case .playback:
                                AnyView(SettingsCatalogGroup {
                                    AnyView(platformSection)
                                    catalogDivider
                                    AnyView(searchFilterSection)
                                    catalogDivider
                                    AnyView(audioQualitySection)
                                    catalogDivider
                                    AnyView(playbackSection)
                                    catalogDivider
                                    AnyView(equalizerSection)
                                    catalogDivider
                                    AnyView(launchPageSection)
                                    catalogDivider
                                    AnyView(shakeSection)
                                    catalogDivider
                                    AnyView(videoSourceSection)
                                    catalogDivider
                                    AnyView(liveTVSection)
                                    catalogDivider
                                    AnyView(liveLyricsSection)
                                })
                            case .backup:
                                AnyView(SettingsCatalogGroup {
                                    // 「我的」页点进来的是这个专注面板，
                                    // 缓存清理和分析诊断也必须在这里出现，不能只放在整页设置里。
                                    AnyView(cacheCleanupSection)
                                    catalogDivider
                                    AnyView(diagnosticsSection)
                                    catalogDivider
                                    AnyView(backupSection)
                                    catalogDivider
                                    // 检查更新、关于本软件的入口就挂在「备份清理」这一屏
                                    AnyView(updateSection)
                                    catalogDivider
                                    AnyView(aboutSection)
                                })
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 40)
                    }
                    .beansScrollIndicatorsHidden()
                    .background(Color.beansBackground.opacity(0.001))
                } else {
                    ProgressView()
                        .tint(Color.beansAmber)
                        .controlSize(.regular)
                }
            }
        } else if embedded {
            VStack(alignment: .leading, spacing: 20) {
                AnyView(coreSettingsGroup)
                AnyView(wallpaperSettingsGroup)
                AnyView(playbackSettingsGroup)
                AnyView(utilitySettingsGroup)
                if !hasSettingsSearchResults {
                    Text("没有找到相关设置")
                        .font(BeansFont.appFont(14))
                        .foregroundStyle(Color.beansComment)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                }
            }
        } else {
            ZStack {
                // Settings is presented over the home screen. Sample the same
                // wallpaper/backdrop as the home cards so its clear glass does not
                // turn into a milky white surface at either sheet detent.
                GlassBackdrop(
                    customColor: theme.customBackground,
                    homeMode: true
                )
                SettingsCompactGlassSurface()
                if settingsContentReady {
                    settingsScrollContent
                } else {
                    ProgressView()
                        .tint(Color.beansAmber)
                        .controlSize(.regular)
                }
            }
        }
    }

    private var settingsScrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                AnyView(settingsSearchField)
                AnyView(coreSettingsGroup)
                AnyView(wallpaperSettingsGroup)
                AnyView(playbackSettingsGroup)
                AnyView(utilitySettingsGroup)
                if !hasSettingsSearchResults {
                    Text("没有找到相关设置")
                        .font(BeansFont.appFont(14))
                        .foregroundStyle(Color.beansComment)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 40)
            .beansAdaptiveContentWidth()
        }
        .beansScrollIndicatorsHidden()
    }

    private func closeSettings() {
        onClose?()
        dismiss()
    }

    private var showAccountSettings: Bool {
        settingsMatches("账号 登录 网易云 QQ 酷狗")
    }

    private var settingsSearchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.beansComment)
            TextField("搜索设置", text: settingsSearchBinding)
                .font(BeansFont.appFont(16, .medium))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !settingsSearchQuery.isEmpty {
                Button {
                    settingsSearchBinding.wrappedValue = ""
                    BeansHaptics.tap()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.beansComment.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .background {
            BeansGlass(shape: Capsule())
        }
        .overlay {
            Capsule()
                .strokeBorder(Color.beansLabel.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var settingsSearchQuery: String {
        externalSearch?.wrappedValue ?? settingsSearchLocal
    }

    private var settingsSearchBinding: Binding<String> {
        externalSearch ?? $settingsSearchLocal
    }

    private var showAppearanceSettings: Bool { settingsMatches("主题 外观 背景 壁纸 字体 底栏 颜色 赞助") }
    private var showWallpaperSettings: Bool { settingsMatches("壁纸 背景图片 静态图 jpg png 播放界面 显示范围") }
    private var showPlatformSettings: Bool { settingsMatches("平台 显示 网易云 QQ 酷狗") }
    private var showAudioSettings: Bool { settingsMatches("音源 音质 网络 Wi-Fi 蜂窝 导入") }
    private var showPlaybackSettings: Bool { settingsMatches("播放 触感 锁屏 灵动岛 收藏") }
    private var showEqualizerSettings: Bool { settingsMatches("均衡器 音效") }
    private var showShakeSettings: Bool { settingsMatches("摇一摇 摇动 切歌 shake") }
    private var showLiveTVSettings: Bool { settingsMatches("直播 电视 频道 m3u m3u8 央视") }
    private var showVideoSourceSettings: Bool { settingsMatches("视频来源 视频 来源 mv 排序 开 关") }
    private var showLaunchPageSettings: Bool { settingsMatches("启动 首页 默认页 打开 音乐 电台") }
    private var showLiveLyricsSettings: Bool { settingsMatches("歌词 锁屏 灵动岛 实时活动") }
    private var showBackupSettings: Bool { settingsMatches("备份 恢复 导出 导入 更新 版本 关于 检查") }
    private var showCacheSettings: Bool { settingsMatches("缓存 清理 试听 写真 歌词 空间") }
    private var showDiagnosticsSettings: Bool { settingsMatches("诊断 播放诊断 崩溃 日志") }
    private var showChangelogSettings: Bool { false }
    private var showSupportSettings: Bool { false }
    private var hasSettingsSearchResults: Bool {
        showAccountSettings || showAppearanceSettings || showWallpaperSettings || showPlatformSettings
            || showAudioSettings || showPlaybackSettings || showEqualizerSettings || showLiveTVSettings
            || showBackupSettings || showCacheSettings || showDiagnosticsSettings
    }

    @ViewBuilder
    private var coreSettingsGroup: some View {
        if showAccountSettings || showAppearanceSettings || showPlatformSettings {
            SettingsCatalogGroup {
                if showAccountSettings { accountSection }
                if showAccountSettings && (showAppearanceSettings || showPlatformSettings) { catalogDivider }
                if showAppearanceSettings { appearanceSection }
                if showAppearanceSettings && showPlatformSettings { catalogDivider }
                if showPlatformSettings { platformSection }
            }
        }
    }

    @ViewBuilder
    private var playbackSettingsGroup: some View {
        if showAudioSettings || showPlaybackSettings || showEqualizerSettings || showLiveTVSettings {
            SettingsCatalogGroup {
                if showAudioSettings { audioQualitySection }
                if showAudioSettings && (showPlaybackSettings || showEqualizerSettings) { catalogDivider }
                if showPlaybackSettings { playbackSection }
                if showPlaybackSettings && (showLaunchPageSettings || showEqualizerSettings || showShakeSettings) { catalogDivider }
                if showLaunchPageSettings { launchPageSection }
                if showLaunchPageSettings && (showEqualizerSettings || showShakeSettings) { catalogDivider }
                if showEqualizerSettings { equalizerSection }
                if showEqualizerSettings && showShakeSettings { catalogDivider }
                if showShakeSettings { shakeSection }
                if showShakeSettings { catalogDivider }
                if showVideoSourceSettings { videoSourceSection }
                if showVideoSourceSettings && showLiveTVSettings { catalogDivider }
                if showLiveTVSettings { liveTVSection }
                if (showShakeSettings || showEqualizerSettings || showLiveTVSettings || showVideoSourceSettings) && showLiveLyricsSettings { catalogDivider }
                if showLiveLyricsSettings { liveLyricsSection }
            }
        }
    }

    @ViewBuilder
    private var utilitySettingsGroup: some View {
        SettingsCatalogGroup {
            // 缓存清理、分析诊断放在这一组最前面：以前藏在「备份与恢复」里面，
            // 折叠起来根本看不见，挪成同级入口后也优先露出来。
            if showCacheSettings { cacheCleanupSection }
            if showCacheSettings && showDiagnosticsSettings { catalogDivider }
            if showDiagnosticsSettings { diagnosticsSection }
            if (showCacheSettings || showDiagnosticsSettings) && showBackupSettings { catalogDivider }
            if showBackupSettings { AnyView(backupSection) }
            if showBackupSettings { catalogDivider }
            if showBackupSettings { AnyView(updateSection) }
            if showBackupSettings { catalogDivider }
            if showBackupSettings { AnyView(aboutSection) }
            // 下载文件命名与下载换源顺序已挪到「我的 → 下载管理」里，设置页不再重复。
        }
    }

    private var catalogDivider: some View {
        Divider()
            .overlay(Color.primary.opacity(0.09))
            .padding(.leading, 48)
    }

    private func officialQualityPills(_ selection: Binding<BeansAudioQuality>) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BeansAudioQuality.allCases) { quality in
                    let selected = selection.wrappedValue == quality
                    Button {
                        selection.wrappedValue = quality
                        BeansHaptics.select()
                    } label: {
                        Text(quality.displayName)
                            .font(BeansFont.appFont(12, selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.beansAmber : Color.beansLabel)
                            .padding(.horizontal, 12)
                            .frame(height: 31)
                            .background { liquidQualityOptionBackground(selected: selected) }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 1)
        }
    }

    private func thirdPartyQualityPills(_ selection: Binding<ThirdPartyAudioQuality>) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(thirdPartyAudioQualityOptions) { quality in
                    let selected = selection.wrappedValue == quality
                    Button {
                        selection.wrappedValue = quality
                        BeansHaptics.select()
                    } label: {
                        Text(quality.displayName)
                            .font(BeansFont.appFont(12, selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.beansAmber : Color.beansLabel)
                            .padding(.horizontal, 12)
                            .frame(height: 31)
                            .background { liquidQualityOptionBackground(selected: selected) }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 1)
        }
    }

    private func networkQualityRow(
        title: String,
        icon: String,
        officialSelection: Binding<BeansAudioQuality>,
        thirdPartySelection: Binding<ThirdPartyAudioQuality>
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: icon)
                .font(BeansFont.appFont(14, .semibold))
                .foregroundStyle(Color.beansLabel)
            Text("官方音质")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
            officialQualityPills(officialSelection)
            Text("第三方音源")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
            thirdPartyQualityPills(thirdPartySelection)
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var audioQualitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    audioQualityExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                Image(systemName: "waveform")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("音质设置")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text(connectionAwareQuality ? "已按 Wi-Fi / 蜂窝网络分别选择" : "统一音质")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    Image(systemName: audioQualityExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if audioQualityExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("播放来源")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        // 一个平台账号都没登录时，自动/官方根本拿不到可播地址，直接锁死在第三方
                        let accountsReady = PlaybackSourcePreference.anyAccountLoggedIn
                        // 没登录账号时，界面上把「第三方」当作当前选中，跟实际播放行为一致
                        let activeRaw = accountsReady ? playbackSourcePreferenceRaw : PlaybackSourcePreference.thirdParty.rawValue
                        HStack(spacing: 6) {
                            ForEach(PlaybackSourcePreference.allCases) { preference in
                                let isSelected = activeRaw == preference.rawValue
                                let isBlocked = !accountsReady && preference != .thirdParty
                                Button {
                                    guard !isBlocked else {
                                        BeansHaptics.tap()
                                        return
                                    }
                                    BeansHaptics.select()
                                    playbackSourcePreferenceRaw = preference.rawValue
                                    // 当场按新设置重新解析当前这首，不然会以为设置没生效
                                    player.reloadCurrentForSettingsChange()
                                    ToastCenter.shared.show("播放来源已改为「\(preference.title)」，正在重新加载当前歌曲")
                                } label: {
                                    Text(preference.title)
                                        .font(BeansFont.appFont(13, .semibold))
                                        .foregroundStyle(
                                            isBlocked
                                            ? Color.beansComment.opacity(0.45)
                                            : (isSelected ? Color.beansAmber : Color.beansLabel)
                                        )
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(
                                            (isSelected ? Color.beansAmber.opacity(0.16) : Color.primary.opacity(0.05)),
                                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                .strokeBorder(isSelected ? Color.beansAmber.opacity(0.5) : .clear, lineWidth: 1)
                                        )
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text(accountsReady
                             ? (PlaybackSourcePreference(rawValue: playbackSourcePreferenceRaw) ?? .automatic).detail
                             : "还没登录任何平台账号，只能用第三方音源；登录后自动/官方才可选")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)

                        if NetdiskConfigStore.shared.snapshot.audioShowSwitch {
                            Toggle(isOn: $netdiskFallback) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("网盘兜底")
                                        .font(BeansFont.appFont(13, .semibold))
                                        .foregroundStyle(Color.beansLabel)
                                    Text("官方、第三方都拿不到时，用网盘里的同名歌顶上（只对自动和第三方有效，选官方不碰网盘）")
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(Color.beansComment)
                                }
                            }
                            .tint(Color.beansAmber)
                            .onChange(of: netdiskFallback) { value in
                                ToastCenter.shared.show(value ? "网盘兜底已打开" : "网盘兜底已关闭")
                                if value { return }
                                player.reloadCurrentForSettingsChange()
                            }
                        }

                        // 速度优先：听过的歌直接播本地缓存。
                        // 打开「严格第三方」后，官方缓存也会被丢掉重新找源，会明显变慢。
                        Toggle(isOn: $strictThirdPartyCache) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("严格按第三方，不用官方缓存")
                                    .font(BeansFont.appFont(13, .semibold))
                                    .foregroundStyle(Color.beansLabel)
                                Text("关掉（推荐）：听过的歌秒开；打开：每次都会重新去第三方找源，比较慢")
                                    .font(BeansFont.appFont(11))
                                    .foregroundStyle(Color.beansComment)
                            }
                        }
                        .tint(Color.beansAmber)
                    }

                    Divider().overlay(Color.beansComment.opacity(0.15))
                    Toggle("按网络类型选择音质", isOn: $connectionAwareQuality)
                        .font(BeansFont.appFont(14))
                        .tint(Color.beansAmber)

                    if connectionAwareQuality {
                        networkQualityRow(
                            title: "Wi-Fi",
                            icon: "wifi",
                            officialSelection: wifiPlaybackAudioQualitySelection,
                            thirdPartySelection: wifiThirdPartyAudioQualitySelection
                        )
                        networkQualityRow(
                            title: "蜂窝数据",
                            icon: "antenna.radiowaves.left.and.right",
                            officialSelection: cellularPlaybackAudioQualitySelection,
                            thirdPartySelection: cellularThirdPartyAudioQualitySelection
                        )
                    } else {
                        playbackQualitySection
                        Divider().overlay(Color.beansComment.opacity(0.15))
                        Text(thirdPartyAudioQualityTitle)
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        thirdPartyQualityPills(thirdPartyAudioQualitySelection)
                    }

                    Divider().overlay(Color.beansComment.opacity(0.15))
                    Toggle(isOn: $autoCrossPlatformFallback) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("播放失败时切换平台")
                                .font(BeansFont.appFont(14, .semibold))
                            Text("当前平台及其音源失败后，会匹配其它平台的同一歌曲并交给已启用音源解析。")
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                    }
                    .tint(Color.beansAmber)

                }
                .padding(.horizontal, 4)
                .padding(.bottom, 14)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .task(id: thirdPartyAudioQualityOptionsSignature) {
                    normalizeThirdPartyAudioQualitySelection()
                }
            }
        }
    }

    /// 主题相关设置统一归组，避免平台和排行榜外观选项散落在设置页。
    private var themeSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            appearanceSection
            platformSection
        }
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                BeansHaptics.tap()
                showAccountHub = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(beansLocalized("账号登录", "Account sign-in"))
                            .font(BeansFont.appFont(15, .semibold))
                            .foregroundStyle(Color.beansLabel)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.65))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            // 云盘：放在账号登录下面，默认折叠，点一下才展开
            Button {
                BeansHaptics.tap()
                withAnimation(.easeInOut(duration: 0.2)) { cloudDiskExpanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "icloud")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 30)
                    Text(beansLocalized("云盘", "Cloud disk"))
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.65))
                        .rotationEffect(.degrees(cloudDiskExpanded ? 0 : -90))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if cloudDiskExpanded {
                Button {
                    BeansHaptics.tap()
                    if kugouCloudLoggedIn {
                        showCloudDisk = true
                    } else {
                        showAccountHub = true
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(beansLocalized("酷狗音乐网盘", "Kugou cloud disk"))
                                .font(BeansFont.appFont(14, .medium))
                                .foregroundStyle(Color.beansLabel)
                            Text(kugouCloudLoggedIn
                                 ? beansLocalized("自己上传到云盘的歌，能看能播也能下载", "Your uploaded songs: play and download")
                                 : beansLocalized("还没登录酷狗，点这里去登录", "Sign in to Kugou first"))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: kugouCloudLoggedIn ? "chevron.right" : "person.crop.circle.badge.exclamationmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.beansComment.opacity(0.65))
                    }
                    .padding(.horizontal, 4)
                    .padding(.leading, 12)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.98))

                Button {
                    BeansHaptics.tap()
                    if auth.isLoggedIn {
                        showNeteaseCloudDisk = true
                    } else {
                        showAccountHub = true
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(beansLocalized("网易云音乐云盘", "NetEase cloud disk"))
                                .font(BeansFont.appFont(14, .medium))
                                .foregroundStyle(Color.beansLabel)
                            Text(auth.isLoggedIn
                                 ? beansLocalized("自己上传到网易云盘里的歌", "Your uploaded NetEase songs")
                                 : beansLocalized("还没登录网易云，点这里去登录", "Sign in to NetEase first"))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: auth.isLoggedIn ? "chevron.right" : "person.crop.circle.badge.exclamationmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.beansComment.opacity(0.65))
                    }
                    .padding(.horizontal, 4)
                    .padding(.leading, 12)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.98))

                Button {
                    BeansHaptics.tap()
                    if qqAuth.isLoggedIn {
                        showQQCloudDisk = true
                    } else {
                        showAccountHub = true
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(beansLocalized("QQ 音乐云盘", "QQ Music cloud disk"))
                                .font(BeansFont.appFont(14, .medium))
                                .foregroundStyle(Color.beansLabel)
                            Text(qqAuth.isLoggedIn
                                 ? beansLocalized("自己上传到 QQ 音乐云盘里的歌", "Your uploaded QQ Music songs")
                                 : beansLocalized("还没登录 QQ 音乐，点这里去登录", "Sign in to QQ Music first"))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: qqAuth.isLoggedIn ? "chevron.right" : "person.crop.circle.badge.exclamationmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.beansComment.opacity(0.65))
                    }
                    .padding(.horizontal, 4)
                    .padding(.leading, 12)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.98))
            }
        }
    }

    /// 主号或概念版任一个登录，就能拉云盘
    private var kugouCloudLoggedIn: Bool {
        kugouAuth.isLoggedIn || kugouConceptAuth.isLoggedIn
    }

    /// 校验扩展名并安装字体（asCopy 返回的 URL 已在沙盒内，可直接读取）
    private func installFont(from url: URL) {
        let ext = url.pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext) else {
            ToastCenter.shared.show("请选择 ttf / otf 字体文件")
            return
        }
        if let name = FontManager.install(from: url) {
            BeansHaptics.success()
            ToastCenter.shared.show("字体已应用：\(name)")
        } else {
            ToastCenter.shared.show("字体安装失败，请使用 ttf / otf 文件")
        }
    }

    private func installGreetingFont(from url: URL) {
        let ext = url.pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext) else {
            ToastCenter.shared.show("请选择 ttf / otf 字体文件")
            return
        }
        if let name = FontManager.installGreeting(from: url) {
            homeGreetingFontName = name
            BeansHaptics.success()
            ToastCenter.shared.show("主页问候字体已应用：\(name)")
        } else {
            ToastCenter.shared.show("主页问候字体安装失败，请使用 ttf / otf 文件")
        }
    }

    /// 搜索页两排按钮（平台 / 结果类型）的排序与隐藏
    private var searchFilterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    searchFilterExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("搜索栏排序与隐藏")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                    }
                    Spacer()
                    Image(systemName: searchFilterExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if searchFilterExpanded {
                Button {
                    BeansHaptics.tap()
                    showSearchFilterSheet = true
                } label: {
                    HStack(spacing: 10) {
                        Text("打开排序与隐藏")
                            .font(BeansFont.appFont(14, .medium))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.beansComment.opacity(0.6))
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.98))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .sheet(isPresented: $showSearchFilterSheet) {
            SearchFilterSheet()
        }
    }

    private var platformSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    platformExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checklist")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("平台显示")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                    }
                    Spacer()
                    Image(systemName: platformExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if platformExpanded {
                PlatformPreferencePicker()
                    .padding(.horizontal, 4)
                    .padding(.bottom, 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private var wallpaperSettingsGroup: some View {
        if showWallpaperSettings {
            SettingsCatalogGroup {
                wallpaperSection
            }
        }
    }

    /// 静态壁纸：用自己的 jpg / png 图片当背景，并决定要不要铺到播放界面
    private var wallpaperSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "photo.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                Text("静态壁纸")
                    .font(BeansFont.appFont(15))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
            }

            HStack(spacing: 12) {
                if let image = theme.customBackgroundImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.beansComment.opacity(0.12))
                        .frame(width: 64, height: 64)
                        .overlay {
                            Image(systemName: "photo")
                                .foregroundStyle(Color.beansComment)
                        }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        showWallpaperPicker = true
                        BeansHaptics.tap()
                    } label: {
                        HStack(spacing: 6) {
                            Text(theme.customBackgroundImage == nil ? "选择图片" : "更换图片")
                            Image(systemName: "photo.badge.plus")
                        }
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)

                    if theme.customBackgroundImage != nil {
                        Button {
                            theme.clearBackgroundImage(for: wallpaperAppearanceTarget.colorScheme)
                            BeansHaptics.select()
                        } label: {
                            Text("清除图片背景")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }

            Text("支持 jpg / png，从相册选一张就行，会自动压缩成手机友好的尺寸。")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)

            Picker("显示范围", selection: Binding(
                get: { theme.wallpaperScope },
                set: { theme.setWallpaperScope($0) }
            )) {
                ForEach(BeansWallpaperScope.allCases) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .tint(Color.beansAmber)

            Text(theme.wallpaperScope == .all ? "当前：搜索、音乐库、我的、播放界面都铺这张图。" : "当前：除了播放界面，其它页面都铺这张图。")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 6)
    }

    /// 外观设置（原「我的」页外观折叠内容）
    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 外观设置行：点击展开 / 收起全部外观设置
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.25)) {
                    appearanceExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "paintpalette.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    Text("主题模式")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Image(systemName: appearanceExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if appearanceExpanded {
            VStack(alignment: .leading, spacing: 14) {
                Toggle("沉浸详情界面", isOn: $immersiveDetailEnabled)
                    .tint(Color.beansAmber)
                    .accessibilityIdentifier("beans.settings.immersive-detail")
                Picker("主题模式", selection: $themeModeRaw) {
                    ForEach(BeansThemeMode.allCases) { mode in
                        Text(LocalizedStringKey(mode.title)).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Picker("语言", selection: $languageRaw) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .tint(Color.beansAmber)

                if #available(iOS 26, *) {
                    Toggle("关闭液态模式", isOn: $disableLiquidGlass)
                        .font(BeansFont.appFont(15))
                        .tint(Color.beansAmber)
                }

                DisclosureGroup(isExpanded: $appearanceDetailsExpanded) {
                    VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("全局漂浮特效")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                        }
                    }
                    Picker("全局漂浮特效", selection: $globalFloatingEffectRaw) {
                        ForEach(BeansGlobalFloatingEffect.allCases) { effect in
                            Label(effect.title, systemImage: effect.icon).tag(effect.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .tint(Color.beansAmber)
                    if globalFloatingEffectRaw != BeansGlobalFloatingEffect.off.rawValue {
                        layoutSettingSlider("特效密度", value: $globalFloatingDensity, range: 0.4...2.4, step: 0.1, format: "%.1fx")
                        layoutSettingSlider("粒子大小", value: $globalFloatingSize, range: 0.6...2.2, step: 0.1, format: "%.1fx")
                        layoutSettingSlider("动画速度", value: $globalFloatingSpeed, range: 0.4...1.8, step: 0.1, format: "%.1fx")
                        if globalFloatingEffectRaw == BeansGlobalFloatingEffect.customText.rawValue {
                            TextField("文字或 Emoji", text: $globalFloatingText)
                                .textFieldStyle(.roundedBorder)
                                .font(BeansFont.appFont(14))
                            HStack(spacing: 12) {
                                Button {
                                    showFloatingImagePicker = true
                                } label: {
                                    Label(
                                        globalFloatingImageData.isEmpty ? "上传漂浮图片" : "更换漂浮图片",
                                        systemImage: "photo.badge.plus"
                                    )
                                    .font(BeansFont.appFont(13, .medium))
                                    .foregroundStyle(Color.beansAmber)
                                }
                                .buttonStyle(.plain)
                                if !globalFloatingImageData.isEmpty {
                                    Button("清除图片") {
                                        globalFloatingImageData = ""
                                    }
                                    .font(BeansFont.appFont(12))
                                    .foregroundStyle(Color.beansComment)
                                    .buttonStyle(.plain)
                                }
                            }
                            layoutSettingSlider("旋转", value: $globalFloatingRotation, range: -180...180, step: 1, format: "%.0f°")
                            layoutSettingSlider("倾斜", value: $globalFloatingSkew, range: -45...45, step: 1, format: "%.0f°")
                        }
                    }
                }

                Toggle(isOn: $tabLabelsVisible) {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.3.group")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("底栏显示文字")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)

                Button {
                    BeansHaptics.tap()
                    showTabVisibilitySettings = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.3.group.bubble")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("底部栏显示")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                            Text("选择要显示的主页入口")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.beansComment)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        Text("底栏图标样式")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                    }
                    Picker("底栏图标样式", selection: $tabIconStyleRaw) {
                        ForEach(BeansTabIconStyle.allCases) { style in
                            Text(style.title).tag(style.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .tint(Color.beansAmber)
                }

                Toggle(isOn: $showSongVIPBadge) {
                    HStack(spacing: 12) {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("显示歌曲 VIP 图标")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)

                Divider().overlay(Color.beansComment.opacity(0.15))

                Divider().overlay(Color.beansComment.opacity(0.15))

                if #unavailable(iOS 26) {
                    legacyTabBarSettings

                    Divider().overlay(Color.beansComment.opacity(0.15))
                }

                 VStack(alignment: .leading, spacing: 8) {
                     HStack {
                         Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        Text("全局 UI 样式")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                    }
                    Picker("全局 UI 样式", selection: Binding(
                        get: { theme.uiStyle },
                        set: { theme.setUIStyle($0) }
                    )) {
                        ForEach(BeansUIStyle.allCases, id: \.self) { style in
                            Text(LocalizedStringKey(style.title)).tag(style)
                        }
                    }
                     .pickerStyle(.segmented)
                 }

                 HStack {
                     Image(systemName: "drop.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("液态容器颜色")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text("只影响 Beans 自定义液态容器，系统原生玻璃不变")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer(minLength: 10)
                    ColorPicker("", selection: Binding(
                        get: {
                            theme.liquidGlassColor ?? Color(red: 0.86, green: 0.91, blue: 1.0)
                        },
                        set: { theme.setLiquidGlassColor($0.hexString) }
                    ), supportsOpacity: false)
                    .labelsHidden()
                }
                HStack(spacing: 12) {
                    Button {
                        theme.clearLiquidGlassColor()
                        BeansHaptics.select()
                    } label: {
                        Text("恢复默认")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Text(theme.liquidGlassColorHex == nil ? "默认清透" : "已自定义")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                HStack {
                    Image(systemName: "eyedropper.halffull")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    Text("自定义强调色")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    ColorPicker("", selection: Binding(
                        get: { theme.customAccent ?? Color.beansAmber },
                        set: { theme.setCustomAccent($0.hexString) }
                    ))
                    .labelsHidden()
                }
                HStack(spacing: 12) {
                    Button {
                        theme.clearCustomAccent()
                        BeansHaptics.select()
                    } label: {
                        Text("恢复预设")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                            Text(LocalizedStringKey(theme.customAccentHex == nil ? "使用预设主题" : "已自定义"))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }

                    Divider().overlay(Color.beansComment.opacity(0.15))

                    HStack {
                        Image(systemName: "photo.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        Text(beansLocalized("主页背景色", "Home Background Color"))
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                    }
                    Picker(beansLocalized("背景模式", "Background Mode"), selection: $wallpaperAppearanceTarget) {
                        ForEach(BeansWallpaperAppearance.allCases) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                    .pickerStyle(.segmented)
                    .tint(Color.beansAmber)
                    HStack {
                        Image(systemName: "circle.lefthalf.filled")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        Text(beansLocalized("背景颜色", "Background Color"))
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        ColorPicker("", selection: Binding(
                            get: { theme.customBackground(for: wallpaperAppearanceTarget.colorScheme) ?? Color.beansBackground },
                            set: { theme.setBackground($0.hexString, for: wallpaperAppearanceTarget.colorScheme) }
                        ))
                        .labelsHidden()
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        Button {
                            showWallpaperPicker = true
                        } label: {
                            HStack(spacing: 8) {
                                Text("上传壁纸（可多张）")
                                    .font(BeansFont.appFont(15))
                                    .foregroundStyle(Color.beansLabel)
                                Spacer()
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 22))
                                    .foregroundStyle(Color.beansAmber)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    // 壁纸库：所有已上传壁纸，点击即应用为当前背景
                    if !theme.wallpaperPaths.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                            ForEach(theme.wallpaperPaths, id: \.self) { path in
                                wallpaperCell(path: path, appearance: wallpaperAppearanceTarget)
                            }
                        }
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: "photo.stack")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.beansComment)
                            Text("还没有壁纸，上传后会显示在这里")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                            Spacer()
                        }
                    }
                    HStack(spacing: 12) {
                        if theme.customBackgroundImage(for: wallpaperAppearanceTarget.colorScheme) != nil {
                            Button {
                                theme.clearBackgroundImage(for: wallpaperAppearanceTarget.colorScheme)
                                BeansHaptics.select()
                            } label: {
                                Text("清除当前背景")
                                    .font(BeansFont.appFont(13, .medium))
                                    .foregroundStyle(.red)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background { BeansSurface(shape: Capsule()) }
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                            Text(LocalizedStringKey(theme.customBackgroundImage(for: wallpaperAppearanceTarget.colorScheme) == nil ? "当前：默认背景" : "当前：已应用壁纸"))
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                Toggle(isOn: Binding(
                    get: { theme.backgroundSyncAll },
                    set: { theme.setBackgroundSyncAll($0) }
                )) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.beansAmber)
                        Text(LocalizedStringKey("同步到搜索 / 音乐库 / 我的"))
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansLabel)
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)

                Divider().overlay(Color.beansComment.opacity(0.15))

                HStack {
                    Button {
                        theme.setBackground("")
                        BeansHaptics.select()
                    } label: {
                        Text("恢复默认背景")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                HStack {
                    Image(systemName: "text.quote")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    Text("注释文字颜色")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    ColorPicker("", selection: Binding(
                        get: {
                            if let raw = UserDefaults.standard.string(forKey: "beans.commentColorHex"),
                               let c = Color(hex: raw) { return c }
                            return Color.beansComment
                        },
                        set: { UserDefaults.standard.set($0.hexString, forKey: "beans.commentColorHex") }
                    ))
                    .labelsHidden()
                }
                HStack(spacing: 12) {
                    Button {
                        UserDefaults.standard.removeObject(forKey: "beans.commentColorHex")
                        BeansHaptics.select()
                    } label: {
                        Text("恢复默认")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Text(LocalizedStringKey("全 App 说明文字颜色"))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                HStack {
                    Image(systemName: "house.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    Text("主文字颜色")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    ColorPicker("", selection: Binding(
                        get: {
                            if let c = Color(hex: labelColorHex) { return c }
                            return Color.beansLabel
                        },
                        set: {
                            labelColorHex = $0.hexString
                            theme.objectWillChange.send()
                        }
                    ), supportsOpacity: false)
                    .labelsHidden()
                }
                HStack(spacing: 12) {
                    Button {
                        labelColorHex = ""
                        theme.objectWillChange.send()
                        BeansHaptics.select()
                    } label: {
                        Text("恢复默认")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Text(LocalizedStringKey("全 App 主文字颜色"))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                // Greeting customization was removed; retain only wallpaper controls below.
                if false {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "text.badge.star")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        Text("主页问候文字")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        ColorPicker("", selection: Binding(
                            get: { Color(hex: homeGreetingColorHex) ?? Color.beansLabel },
                            set: { homeGreetingColorHex = $0.hexString }
                        ), supportsOpacity: false)
                        .labelsHidden()
                    }

                    HStack {
                        Image(systemName: "drop.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        Text("主页壁纸模糊度")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        Text("\(Int(homeWallpaperBlur))")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    Slider(value: $homeWallpaperBlur, in: 0...30, step: 1)
                        .tint(Color.beansAmber)
                    TextEditor(text: $homeGreetingText)
                        .font(BeansFont.appFont(15))
                        .frame(minHeight: 88, maxHeight: 180)
                        .padding(6)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            if homeGreetingText.isEmpty {
                                Text(LocalizedStringKey("留空自动显示早上好/下午好/晚上好"))
                                    .font(BeansFont.appFont(13))
                                    .foregroundStyle(Color.beansComment.opacity(0.8))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 14)
                                    .allowsHitTesting(false)
                            }
                        }
                    VStack(spacing: 8) {
                        HStack {
                            Text("文字大小")
                            Spacer()
                            Text("\(Int(homeGreetingSize))")
                                .foregroundStyle(Color.beansComment)
                        }
                        Slider(value: $homeGreetingSize, in: 20...64, step: 1)
                        HStack {
                            Text("标题区高度")
                            Spacer()
                            Text(homeGreetingHeight <= 0 ? "自动" : "\(Int(homeGreetingHeight))")
                                .foregroundStyle(Color.beansComment)
                        }
                        Slider(value: $homeGreetingHeight, in: 0...260, step: 1)
                    }
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansLabel)
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("开启文字背景发光", isOn: $homeGreetingGlowEnabled)
                        HStack {
                            Text("发光强度")
                            Spacer()
                            Text("\(Int(homeGreetingGlowIntensity * 100))%")
                                .foregroundStyle(Color.beansComment)
                        }
                        Slider(value: $homeGreetingGlowIntensity, in: 0...2, step: 0.01)
                            .tint(Color.beansAmber)
                            .disabled(!homeGreetingGlowEnabled)
                    }
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansLabel)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "textformat")
                                .foregroundStyle(Color.beansAmber)
                            Text("问候语专属字体")
                            Spacer()
                            Text(LocalizedStringKey(homeGreetingFontName.isEmpty ? "跟随全局" : "已设置"))
                                .foregroundStyle(Color.beansComment)
                        }
                        HStack(spacing: 10) {
                            Button {
                                showGreetingFontImporter = true
                            } label: {
                                Label("选择字体", systemImage: "text.badge.plus")
                            }
                            .buttonStyle(.bordered)
                            .tint(Color.beansAmber)
                            if !homeGreetingFontName.isEmpty {
                                Button("清除专属字体") {
                                    FontManager.clearGreeting()
                                    homeGreetingFontName = ""
                                    BeansHaptics.select()
                                }
                                .buttonStyle(.bordered)
                                .tint(Color.beansComment)
                            }
                        }
                        Text("仅主页问候语使用该字体；清除后跟随全局字体，没有全局字体时使用系统字体。")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansLabel)
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("显示底部横线", isOn: $homeGreetingUnderline)
                        Toggle("开启上下渐变字", isOn: $homeGreetingGradient)
                        if homeGreetingGradient {
                            ColorPicker("渐变起始颜色", selection: Binding(
                                get: { Color(hex: homeGreetingGradientStartHex) ?? (Color(hex: homeGreetingColorHex) ?? Color.beansLabel) },
                                set: { homeGreetingGradientStartHex = $0.hexString }
                            ), supportsOpacity: false)
                            ColorPicker("渐变结束颜色", selection: Binding(
                                get: { Color(hex: homeGreetingGradientEndHex) ?? (Color(hex: homeGreetingColorHex) ?? Color.beansLabel) },
                                set: { homeGreetingGradientEndHex = $0.hexString }
                            ), supportsOpacity: false)
                        }
                    }
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansLabel)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("逐行调节")
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        ForEach(Array(homeGreetingLines.prefix(3).enumerated()), id: \.offset) { index, line in
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Text(String(format: NSLocalizedString("第%d行", comment: ""), index + 1))
                                        .font(BeansFont.appFont(12, .semibold))
                                    Text(line.isEmpty ? "空行" : line)
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(Color.beansComment)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("跟随全局") {
                                        resetGreetingLineStyle(index)
                                    }
                                    .font(BeansFont.appFont(11, .medium))
                                    .foregroundStyle(Color.beansAmber)
                                    .buttonStyle(.plain)
                                }
                                HStack {
                                    Text("字号")
                                    Spacer()
                                    Text("\(Int(greetingLineSizeBinding(index).wrappedValue))")
                                        .foregroundStyle(Color.beansComment)
                                }
                                Slider(value: greetingLineSizeBinding(index), in: 12...80, step: 1)
                                    .tint(Color.beansAmber)
                                HStack(spacing: 12) {
                                    ColorPicker("颜色", selection: greetingLineColorBinding(index), supportsOpacity: false)
                                    Spacer()
                                    Text("上下偏移 \(Int(greetingLineOffsetBinding(index).wrappedValue))")
                                        .foregroundStyle(Color.beansComment)
                                }
                                Slider(value: greetingLineOffsetBinding(index), in: -80...80, step: 1)
                                    .tint(Color.beansAmber)
                                if homeGreetingGradient {
                                    HStack(spacing: 12) {
                                        ColorPicker("渐变起始", selection: greetingLineGradientStartBinding(index), supportsOpacity: false)
                                        Spacer()
                                        ColorPicker("渐变结束", selection: greetingLineGradientEndBinding(index), supportsOpacity: false)
                                    }
                                }
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansLabel)
                }

                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("主页壁纸模糊度")
                        Spacer()
                        Text("\(Int(homeWallpaperBlur))")
                            .foregroundStyle(Color.beansComment)
                    }
                    .font(BeansFont.appFont(12))
                    Slider(value: $homeWallpaperBlur, in: 0...30, step: 1)
                        .tint(Color.beansAmber)
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                appearanceToggle("隐藏主页用户名", isOn: $homeHideUsername)
                appearanceToggle("隐藏所有界面排序按钮", isOn: $homeHeaderHideSort)
                appearanceToggle("隐藏顶部平台列表", isOn: $hidePlatformPicker)
                appearanceToggle("隐藏主页刷新按钮", isOn: $homeHeaderHideRefresh)
                appearanceToggle("每日推荐使用旧版样式", isOn: $dailySongsListStyle)

                HStack {
                    Image(systemName: "textformat")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    Text("全局字体")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(FontManager.installedFontName ?? "系统默认")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                HStack(spacing: 12) {
                    Button {
                        showFontImporter = true
                    } label: {
                        Text("上传字体")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                    Button {
                        FontManager.clear()
                        BeansHaptics.select()
                        ToastCenter.shared.show("已恢复系统默认字体")
                    } label: {
                        Text("恢复默认字体")
                            .font(BeansFont.appFont(13, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                    }
                } label: {
                    Label("更多外观与主页设置", systemImage: "slider.horizontal.3")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                }
                .tint(Color.beansAmber)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 14)
            }
        }
    }

    private func appearanceToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(BeansFont.appFont(13))
            .toggleStyle(.switch)
            .tint(Color.beansAmber)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 10)
            .contentShape(Rectangle())
    }

    /// 播放与歌词设置。
    private var equalizerSection: some View {
        Button {
            BeansHaptics.select()
            showEqualizer = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(beansLocalized("均衡器", "Equalizer"))
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                }
                Spacer()
                Text(equalizer.isEnabled ? beansLocalized("已开启", "On") : beansLocalized("已关闭", "Off"))
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(equalizer.isEnabled ? Color.beansAmber : Color.beansComment)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    /// 锁屏歌词（实时活动）的状态：系统没允许时，一键跳过去打开
    private var liveLyricsSection: some View {
        let allowed = ActivityAuthorizationInfo().areActivitiesEnabled
        let error = BeansNowPlayingLiveActivity.shared.lastError
        return Button {
            BeansHaptics.tap()
            if !allowed, let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
                return
            }
            // 点一下就用当前这首歌强推一次，方便对证「到底弹没弹出来」
            BeansNowPlayingLiveActivity.shared.update(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                lyric: BeansLiveLyrics.shared.currentLyric.isEmpty ? "歌词显示测试" : BeansLiveLyrics.shared.currentLyric,
                nextLyric: BeansLiveLyrics.shared.currentNextLyric,
                force: true
            )
            ToastCenter.shared.show("已经让它显示一次，去锁屏或通知中心看看")
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "quote.bubble.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("锁屏歌词")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Text(allowed
                         ? (error.map { "上次没弹出来：\($0)" } ?? "已启用，锁屏和灵动岛会显示当前唱到的那句")
                         : "系统里没允许实时活动，点这里去打开")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(allowed && error == nil ? Color.beansComment : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Text(allowed ? "已开启" : "未允许")
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(allowed ? Color.beansComment : Color.orange)
                if !allowed {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    /// 启动时打开音乐还是电台：两格并排选，选完立即生效
    private var launchPageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "power")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("启动时打开")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Text("下次打开 App 直接进这一页")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
            }
            Picker("", selection: $launchPage) {
                Text("音乐").tag("music")
                Text("电台").tag("radio")
            }
            .pickerStyle(.segmented)
            .padding(.leading, 40)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 14)
    }

    /// 摇一摇切歌：独立一条，跟均衡器同级摆在一起，不再塞在「播放设置」里面
    private var shakeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    shakeExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "iphone.radiowaves.left.and.right")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("摇一摇切歌")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text(shakeStore.gear == .off ? "已关闭" : "灵敏度：\(shakeStore.gear.title)")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    Image(systemName: shakeExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if shakeExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    ShakeGearBar(gear: $shakeStore.gear)
                        .frame(height: 44)
                    Text(shakeStore.gear.hint)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                    Button {
                        ShakeHaptics.fire()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .font(.system(size: 11, weight: .semibold))
                            Text("试一下震动")
                                .font(BeansFont.appFont(12, .medium))
                        }
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                    Text("只在播放中生效，设置页里摇不会切歌。切歌时轻轻震一下，不弹提示；两次之间至少隔 2 秒，避免一次晃动连跳好几首。")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }


    /// 视频来源：哪几个来源去问、按什么顺序问，都在这里；默认收起
    private var videoSourceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    videoSourceExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("视频来源")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text(videoSourceSummary)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    Image(systemName: videoSourceExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if videoSourceExpanded {
                VStack(spacing: 2) {
                    ForEach(videoSourceStore.order) { kind in
                        videoSourceRow(kind)
                    }
                }
                Text("上面的先试，匹配上就用它；关掉的来源不会去问。改完立刻生效，下一首按新设置走。")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .task {
            // 顺序/开关的默认值也走远程配置；用户自己排过的不覆盖
            await MVSourceConfig.shared.load()
            VideoSourceOrderStore.shared.applyRemoteDefaultsIfNeeded()
        }
    }

    private var videoSourceSummary: String {
        let on = videoSourceStore.enabledOrder
        guard !on.isEmpty else { return "全部关闭" }
        let head = on.prefix(2).map(\.title).joined(separator: " → ")
        return "开着 \(on.count) 个 · 先试 \(head)"
    }

    private func videoSourceRow(_ kind: MVSourceKind) -> some View {
        let enabled = videoSourceStore.isEnabled(kind)
        let index = videoSourceStore.order.firstIndex(of: kind) ?? 0
        return HStack(spacing: 10) {
            VStack(spacing: 2) {
                Button {
                    BeansHaptics.tap()
                    videoSourceStore.moveUp(kind)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(index == 0 ? Color.beansComment.opacity(0.3) : Color.beansComment)
                        .frame(width: 26, height: 16)
                }
                .buttonStyle(.plain)
                .disabled(index == 0)

                Button {
                    BeansHaptics.tap()
                    videoSourceStore.moveDown(kind)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(index == videoSourceStore.order.count - 1 ? Color.beansComment.opacity(0.3) : Color.beansComment)
                        .frame(width: 26, height: 16)
                }
                .buttonStyle(.plain)
                .disabled(index == videoSourceStore.order.count - 1)
            }
            .frame(width: 26)

            Text("\(index + 1)")
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color.beansComment)
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(enabled ? Color.beansLabel : Color.beansComment)
                Text(kind.detail)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment.opacity(0.85))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)

            Toggle("", isOn: Binding(
                get: { videoSourceStore.isEnabled(kind) },
                set: { value in
                    BeansHaptics.tap()
                    videoSourceStore.setEnabled(kind, value)
                }
            ))
            .labelsHidden()
            .tint(Color.beansAmber)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .opacity(enabled ? 1 : 0.55)
    }

    /// 直播：跟摇一摇同级摆着，默认开着。点一下才展开，里面就一个开关
    private var liveTVSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                if !liveExpanded {
                    // 展开时以存储里的实际值为准：在「底部栏显示」那边改过的话这里也跟着对
                    liveTabOn = (UserDefaults.standard.object(forKey: "beans.tab.live.visible") as? Bool ?? true)
                }
                withAnimation(.easeInOut(duration: 0.22)) {
                    liveExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tv")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("直播")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text(liveTabOn ? "已开启，底部导航里有「直播」" : "已关闭，底部导航里不显示")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    Image(systemName: liveExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if liveExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: liveTabBinding) {
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.bottomthird.inset.filled")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.beansAmber)
                                .frame(width: 28)
                            Text("在底部导航显示「直播」")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(Color.beansAmber)
                    .disabled(liveTabOn && visibleBottomTabCount <= 1)

                    Text("关掉之后底部那条「直播」会收起来，台、分组和订阅源都还留着，再打开就恢复。\n进直播页右上角的齿轮里能贴 .m3u 播放列表、自己加 m3u8；同一个台只显示一条，主源起不来会自动换兜底源。")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var visibleBottomTabCount: Int {
        let visibility = BeansTabVisibility.load()
        return RootTab.bottomTabs.filter { visibility.isVisible($0) }.count
    }

    private var liveTabBinding: Binding<Bool> {
        Binding(
            get: { liveTabOn },
            set: { value in
                guard !(liveTabOn && !value && visibleBottomTabCount <= 1) else { return }
                liveTabOn = value
                var visibility = BeansTabVisibility.load()
                visibility.live = value
                visibility.save()
            }
        )
    }

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    playbackExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("播放设置")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                    }
                    Spacer()
                    Image(systemName: playbackExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))

            if playbackExpanded {
            VStack(spacing: 14) {
                Toggle(isOn: $mixesWithOthers) {
                    HStack(spacing: 12) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("与其他音频同时播放")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)
                .onChange(of: mixesWithOthers) { value in
                    player.setMixesWithOthers(value)
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                // 淡入淡出：切歌、播放、暂停时音量渐变，避免一下子很响
                Toggle(isOn: Binding(
                    get: { player.fadeEnabled },
                    set: { player.setFadeEnabled($0) }
                )) {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform.path")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("淡入淡出")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                            Text("播放 / 暂停与切歌时音量渐变")
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)

                if player.fadeEnabled {
                    HStack(spacing: 8) {
                        ForEach([300, 500, 1000, 2000], id: \.self) { ms in
                            Button {
                                player.setFadeDuration(ms)
                                BeansHaptics.select()
                            } label: {
                                Text("\(ms) 毫秒")
                                    .font(BeansFont.appFont(12, .medium))
                                    .foregroundStyle(player.fadeDurationMs == ms ? Color.beansLabel : Color.beansComment)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(player.fadeDurationMs == ms ? Color.beansAmber.opacity(0.18) : Color.beansComment.opacity(0.10))
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                Toggle(isOn: $keepScreenOn) {
                    HStack(spacing: 12) {
                        Image(systemName: "sun.max.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("播放页保持屏幕常亮")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                            Text("只在播放界面生效，搜索、歌单这些页面照常熄屏")
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)

                Divider().overlay(Color.beansComment.opacity(0.15))

                Toggle(isOn: $nowPlayingEnabled) {
                    HStack(spacing: 12) {
                        Image(systemName: "lock.iphone")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(beansLocalized("显示锁屏与灵动岛播放器", "Show Lock Screen and Dynamic Island player"))
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)
                .onChange(of: nowPlayingEnabled) { value in
                    player.setNowPlayingEnabled(value)
                }

                Toggle("锁屏沉浸封面", isOn: $lockScreenImmersiveArtworkEnabled)
                    .tint(Color.beansAmber)
                    .accessibilityIdentifier("beans.settings.lock-screen-artwork")
                    .onChange(of: lockScreenImmersiveArtworkEnabled) { _, _ in player.refreshLockScreenArtwork() }
                Text("支持专辑封面、自定义 GIF 和视频封面。显示效果由系统和辅助功能设置决定。")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                Button("清理未使用的锁屏素材") {
                    Task {
                        do {
                            try await BeansLockScreenVideoStore.shared.clearUnused()
                            ToastCenter.shared.show("已清理未使用的锁屏素材")
                        } catch { ToastCenter.shared.show(error.localizedDescription) }
                    }
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                Toggle(isOn: $autoResumeLastPlayback) {
                    HStack(spacing: 12) {
                        Image(systemName: "play.square.stack.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(beansLocalized("启动时自动播放上次歌曲", "Auto-play the last song on launch"))
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                            Text(beansLocalized("打开软件后自动恢复上次未播放完的歌曲", "Automatically resume the last unfinished song when the app starts."))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)

                Divider().overlay(Color.beansComment.opacity(0.15))

                preloadSettingsCard

                Divider().overlay(Color.beansComment.opacity(0.15))

                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 12) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("收藏保存位置")
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                            Text("QQ 音乐始终保存到本地收藏")
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                    }
                    Picker("收藏保存位置", selection: $favoriteDestinationRaw) {
                        ForEach(FavoriteDestination.allCases) { destination in
                            Text(destination.title).tag(destination.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Divider().overlay(Color.beansComment.opacity(0.15))

                Toggle(isOn: $hapticsEnabled) {
                    HStack(spacing: 12) {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        Text(beansLocalized("触感反馈", "Haptic Feedback"))
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)

                Divider().overlay(Color.beansComment.opacity(0.15))

                Toggle(isOn: $showThirdPartyVIPNotice) {
                    HStack(spacing: 12) {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(beansLocalized("第三方播放会员歌提醒", "VIP song notice for third-party playback"))
                                .font(BeansFont.appFont(15))
                                .foregroundStyle(Color.beansLabel)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.beansAmber)

            }
            .padding(.horizontal, 4)
            .padding(.bottom, 14)
            .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// 更新日志入口
    private var changelogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                BeansHaptics.tap()
                showChangelog = true
            } label: {
                HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    Text("更新日志")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text("v\(ChangelogStore.currentVersion)")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)
        }
    }
    /// 播放链接预加载：等当前歌真的播起来之后，才慢慢解析后面几首的地址。
    private var preloadSettingsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $preloadEnabled) {
                HStack(spacing: 12) {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("切歌预加载")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text("开播 2 秒后就把下一首抓到本地，切过去直接播；再后面几首只提前问好地址")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                }
            }
            .toggleStyle(.switch)
            .tint(Color.beansAmber)

            if preloadEnabled {
                HStack {
                    Text("预加载数量")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Stepper("\(preloadCount) 首", value: $preloadCount, in: 1...5)
                        .font(BeansFont.appFont(13))
                        .fixedSize()
                }
                HStack {
                    Text("请求间隔")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Stepper("\(preloadInterval) 秒", value: $preloadInterval, in: 1...10)
                        .font(BeansFont.appFont(13))
                        .fixedSize()
                }
                Toggle(isOn: $preloadWifiOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("仅 Wi-Fi 预取")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansLabel)
                        Text("关掉以后用流量也整首预取，切歌更快，但会走流量")
                            .font(BeansFont.appFont(10))
                            .foregroundStyle(Color.beansComment)
                    }
                }
                .tint(Color.beansAmber)

                Toggle(isOn: $mirrorCacheEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("边播边存")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansLabel)
                        Text("播放时顺手把整首存到本地，听一半切走下次接着存；它只做旁路，关掉或失败都不影响播放")
                            .font(BeansFont.appFont(10))
                            .foregroundStyle(Color.beansComment)
                    }
                }
                .tint(Color.beansAmber)

                Text("下一首会整首下到本地缓存（受「歌曲缓存上限」限制）。")
                    .font(BeansFont.appFont(10))
                    .foregroundStyle(Color.beansComment)
            }
        }
    }

    /// 检查更新：一个折叠入口，里面是启动自动检查的开关 + 手动检查
    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    updateSectionExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Color.beansAmber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("检查更新")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text("启动自动检查 · 手动检查新版本")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    Image(systemName: updateSectionExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(Color.beansComment)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)

            if updateSectionExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("启动检查更新", isOn: $autoCheckUpdate)
                        .tint(Color.beansAmber)
                        .font(BeansFont.appFont(13))
                    Text("开着的话，每次冷启动只查一次，有新版本就提示；点了「下次再说」当天就不再弹，点「立即更新」不受限制。关掉以后不再自动提示，手动检查照样能用。")
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.beansComment)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("上次检查：\(UpdateChecker.lastCheckInfo)")
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.beansComment.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                        .id(lastCheckTick)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 4)

                backupActionButton(
                    icon: isDownloadingUpdate ? "arrow.down.circle" : "arrow.triangle.2.circlepath",
                    title: manualCheckingUpdate ? "正在检查…"
                        : (isDownloadingUpdate ? "正在下载 \(Int(max(0, updateDownloader.progress) * 100))%" : "手动检查更新")
                ) {
                    runManualUpdateCheck()
                }
                .disabled(manualCheckingUpdate || isDownloadingUpdate)

                if isDownloadingUpdate {
                    Text("下载完成后会直接弹出分享面板，选签名工具装就行。")
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.beansComment)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 关于本软件：图标 + 当前版本 + 一句话说明
    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    aboutSectionExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.beansAmber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("关于随身听")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text("版本 \(UpdateChecker.displayVersion)")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    Image(systemName: aboutSectionExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(Color.beansComment)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)

            if aboutSectionExpanded {
                VStack(spacing: 14) {
                    Image(BeansAppIcon.current.previewImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 19, style: .continuous)
                                .strokeBorder(.white.opacity(0.12), lineWidth: 0.8)
                        }
                    VStack(spacing: 4) {
                        Text("随身听")
                            .font(BeansFont.appFont(17, .bold))
                            .foregroundStyle(Color.beansLabel)
                        Text("版本 \(UpdateChecker.displayVersion)")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    Text("一个自己用的音乐播放器：把网易云、QQ 音乐、酷狗、酷我的歌和本地文件放在一起播，支持歌词逐句滚动、歌手写真背景、自定义布局和离线下载。不联网也能放本地歌。")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
        }
    }

    /// 手动检查：有新版本就弹同一个更新窗口，没有就直接提示
    private func runManualUpdateCheck() {
        guard !manualCheckingUpdate else { return }
        BeansHaptics.tap()
        manualCheckingUpdate = true
        Task {
            let result = await UpdateChecker.checkNow()
            await MainActor.run {
                manualCheckingUpdate = false
                lastCheckTick += 1
                switch result {
                case .update(let info):
                    // 只是查到了新版，不写「今天别再弹」；
                    // 那个标记只在用户点「下次再说」时才记
                    manualUpdateInfo = info
                    showManualUpdatePrompt = true
                case .upToDate:
                    updateResult = .upToDate
                    showUpdateResult = true
                case .failed:
                    updateResult = .failed
                    showUpdateResult = true
                }
            }
        }
    }

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    backupExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.fill")
                        .foregroundStyle(Color.beansAmber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("备份与恢复")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                    }
                    Spacer()
                    Image(systemName: backupExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(Color.beansComment)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)

            if backupExpanded {
            VStack(spacing: 10) {
                Toggle("备份登录信息", isOn: $backupIncludeAccounts)
                    .tint(Color.beansAmber)
                    .font(BeansFont.appFont(13))
                Divider().opacity(0.35)
                Toggle("备份壁纸图片", isOn: $backupIncludeWallpapers)
                    .tint(Color.beansAmber)
                    .font(BeansFont.appFont(13))
                Divider().opacity(0.35)
                Toggle("备份上传的写真与歌词", isOn: $backupIncludePhotos)
                    .tint(Color.beansAmber)
                    .font(BeansFont.appFont(13))
                Divider().opacity(0.35)
                Text("默认带账号和上传的写真；关闭壁纸后只备份普通设置，不写入壁纸图片数据")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            HStack(spacing: 10) {
                backupActionButton(
                    icon: backupBusyText == nil ? "square.and.arrow.up" : "arrow.triangle.2.circlepath",
                    title: backupBusyText.map { "正在导出…\($0)" } ?? "导出备份"
                ) {
                    BeansHaptics.tap()
                    exportBackup(includeAccounts: backupIncludeAccounts, includeWallpapers: backupIncludeWallpapers, includePhotos: backupIncludePhotos)
                }
                // 不用 .disabled：它会把按钮里的字整块降透明度，导出时那行进度反而看不清，
                // 看着就像「没点上」。改成保留原样、只靠 exportBackup 里的 guard 挡重复点击。
                backupActionButton(icon: "square.and.arrow.down", title: "导入恢复") {
                    BeansHaptics.tap()
                    showRestorePicker = true
                }
            }
            backupActionButton(
                icon: clearingImageCache ? "arrow.triangle.2.circlepath" : "trash",
                title: clearingImageCache ? "正在清除图片缓存…" : "清除图片缓存"
            ) {
                guard !clearingImageCache else { return }
                clearingImageCache = true
                BeansCoverImageStore.clearCache { success in
                    clearingImageCache = false
                    backupMessage = success ? "已清除封面图片缓存" : "清除图片缓存失败"
                }
            }
            .disabled(clearingImageCache)


            if let backupMessage {
                Text(backupMessage)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            }
        }
    }

    /// 缓存清理：试听缓存 / 歌手写真 / 歌词，三个清理口子收在一个一级折叠入口里
    private var cacheCleanupSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    cacheCleanupExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "trash.circle.fill")
                        .foregroundStyle(Color.beansAmber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("缓存清理")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text("试听缓存 · 歌手写真 · 歌词")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    Image(systemName: cacheCleanupExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(Color.beansComment)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)

            if cacheCleanupExpanded {
                // 试听缓存：显示占用 + 手动清理 + 自动清理周期
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "internaldrive.fill")
                            .foregroundStyle(Color.beansAmber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("试听缓存")
                                .font(BeansFont.appFont(14, .semibold))
                                .foregroundStyle(Color.beansLabel)
                            Text(TryListenCacheCleaner.sizeText(listenCacheBytes))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                        Spacer()
                        Button {
                            BeansHaptics.tap()
                            _ = TryListenCacheCleaner.clearAll()
                            listenCacheBytes = TryListenCacheCleaner.currentSize()
                            audioCacheBytes = AudioPlaybackCache.currentSize()
                            ToastCenter.shared.show("已清理试听缓存")
                        } label: {
                            Text("清理")
                                .font(BeansFont.appFont(12, .semibold))
                                .foregroundStyle(Color.beansAmber)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.beansAmber.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Divider().opacity(0.35)
                    // 听歌缓存上限：只管播放时自动存下的音频，图片和歌词不归这里管
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("歌曲缓存上限")
                                .font(BeansFont.appFont(13))
                                .foregroundStyle(Color.beansLabel)
                            Text("听歌存下的音频 \(TryListenCacheCleaner.sizeText(audioCacheBytes))，超了先删最久没听的")
                                .font(BeansFont.appFont(10))
                                .foregroundStyle(Color.beansComment)
                        }
                        Spacer()
                        Picker("歌曲缓存上限", selection: $audioCacheLimitMB) {
                            ForEach(AudioPlaybackCache.limitOptionsMB, id: \.self) { mb in
                                Text(AudioPlaybackCache.limitText(mb)).tag(mb)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(Color.beansAmber)
                    }
                    Divider().opacity(0.35)
                    HStack(spacing: 10) {
                        Text("自动清理")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        Picker("自动清理", selection: $listenCacheAutoCleanDays) {
                            Text("不清理").tag(0)
                            Text("1 天").tag(1)
                            Text("3 天").tag(3)
                            Text("7 天").tag(7)
                            Text("每次打开").tag(-1)
                        }
                        .pickerStyle(.menu)
                        .tint(Color.beansAmber)
                    }
                    Text("只清试听留下的临时文件（封面、试听音频等），已下载歌曲和所有设置都不会动。听歌存下的音频单算：超过上面的上限先删最久没听的，歌手写真和歌词都不受影响。")
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.beansComment)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .task {
                    listenCacheBytes = TryListenCacheCleaner.currentSize()
                    audioCacheBytes = AudioPlaybackCache.currentSize()
                }
                .onChange(of: audioCacheLimitMB) { _, _ in
                    // 档位调小之后立刻收一遍，界面上的占用跟着更新
                    AudioPlaybackCache.enforceLimit()
                    Task {
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        audioCacheBytes = AudioPlaybackCache.currentSize()
                    }
                }

                portraitAndLyricCacheSection
            }
        }
    }

    /// 分析诊断：播放诊断 / 崩溃诊断，收在一个一级折叠入口里
    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.select()
                withAnimation(.easeInOut(duration: 0.22)) {
                    diagnosticsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "stethoscope.circle.fill")
                        .foregroundStyle(Color.beansAmber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("分析诊断")
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(Color.beansLabel)
                        Text("播放诊断 · 崩溃诊断")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                    Spacer()
                    Image(systemName: diagnosticsExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(Color.beansComment)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)

            if diagnosticsExpanded {
                backupActionButton(icon: "stethoscope", title: "播放诊断") {
                    BeansHaptics.tap()
                    showPlaybackDiagSheet = true
                }
                backupActionButton(icon: "waveform.path.ecg", title: "崩溃诊断") {
                    BeansHaptics.tap()
                    showCrashDiagSheet = true
                }
            }
        }
    }

    /// 就地下载新版本 ipa，下完直接弹分享面板交给签名工具
    private func beginUpdateDownload(info: UpdateChecker.ReleaseInfo, assetURL: URL) {
        guard !isDownloadingUpdate else { return }
        BeansHaptics.tap()
        isDownloadingUpdate = true
        Task {
            do {
                let url = try await updateDownloader.download(assetURL: assetURL, version: info.version)
                await MainActor.run {
                    isDownloadingUpdate = false
                    downloadedIPA = url
                    showUpdateShare = true
                }
            } catch {
                await MainActor.run {
                    isDownloadingUpdate = false
                    downloadOutcome = .failure(message: error.localizedDescription)
                    showDownloadOutcome = true
                }
            }
        }
    }

    /// 下载中的轻遮罩：只显示进度，不挡操作太久
    private var updateDownloadOverlay: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea()
            VStack(spacing: 12) {
                if updateDownloader.progress >= 0 {
                    ProgressView(value: updateDownloader.progress)
                        .tint(Color.beansAmber)
                        .frame(width: 180)
                    Text(updateDownloader.channelLabel.isEmpty
                         ? "正在下载新版本 \(Int(updateDownloader.progress * 100))%"
                         : "正在下载新版本 \(Int(updateDownloader.progress * 100))% · \(updateDownloader.channelLabel)")
                        .font(BeansFont.appFont(12, .medium))
                        .foregroundStyle(Color.beansLabel)
                } else {
                    ProgressView()
                        .tint(Color.beansAmber)
                    Text(updateDownloader.channelLabel.isEmpty
                         ? "正在连接下载服务器…"
                         : "\(updateDownloader.channelLabel) · 正在下载")
                        .font(BeansFont.appFont(12, .medium))
                        .foregroundStyle(Color.beansLabel)
                }
            }
            .padding(22)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private func backupActionButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(LocalizedStringKey(title))
            }
            .font(BeansFont.appFont(14, .semibold))
            .foregroundStyle(Color.beansLabel)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        // 淡淡的描边：浅色模式下白玻璃和白底容易糊在一起，加一条边就知道这是能点的按钮
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
                    }
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.95))
    }

    private static func isAccountBackupKey(_ key: String) -> Bool {
        key == "beans.user"
            || key.hasPrefix("beans.netease.")
            || key.hasPrefix("beans.qqmusic.")
            || key.hasPrefix("beans.kugou.")
    }

    private static func isPrivacyBackupKey(_ key: String) -> Bool {
        key.hasPrefix("beans.search.")
            || key.hasPrefix("beans.log")
            || key.hasPrefix("beans.crash")
            || key == "beans.thirdPartyAPIKeys"
            || key == "beans.launchInProgress"
            || key == "beans.wallpapers.deleted"
    }

    private static func isWallpaperBackupKey(_ key: String) -> Bool {
        key == "beans.background.image"
            || key == "beans.background.image.light"
            || key == "beans.background.image.dark"
            || key == "beans.background.custom"
            || key == "beans.background.custom.light"
            || key == "beans.background.custom.dark"
            || key == "beans.wallpapers.list"
            || key == "beans.wallpapers.data"
            || key == "beans.lyricBackground.image"
            || key == "beans.lyricBackground.data"
    }

    private static func isSystemBackupKey(_ key: String) -> Bool {
        key.hasPrefix("Apple")
            || key.hasPrefix("NS")
            || key.hasPrefix("com.apple.")
            || key == "AddingEmojiKeybordHandled"
    }

    private static func isBackupCandidateKey(_ key: String) -> Bool {
        key.hasPrefix("beans.") && !isSystemBackupKey(key)
    }

    private static func isExcludedBackupKey(_ key: String, includeAccounts: Bool = false, includeWallpapers: Bool = true) -> Bool {
        (!includeAccounts && isAccountBackupKey(key))
            || (!includeWallpapers && isWallpaperBackupKey(key))
            || isPrivacyBackupKey(key)
            || key == "beans.backup.meta"
            || key.hasPrefix("beans.backup.files.")
            || key == "beans.font.restore"
    }

    /// 导出：收集本 App 设置，排除账号、搜索记录和日志，交给系统原生导出面板
    /// 备份：先让界面把「正在导出」画出来，再干重活。
    /// 以前是点完直接在主线程里干活，写真/封面多的时候要卡好几秒，看着像没点上。
    private func exportBackup(includeAccounts: Bool, includeWallpapers: Bool, includePhotos: Bool = true) {
        guard backupBusyText == nil else { return }
        exportStatus.begin("整理设置项")
        Task { @MainActor in
            // 先让「正在导出…」画到屏幕上，再开始收拾壁纸和写真，
            // 不然第一下同步操作就把界面顶住，看起来还是没点上
            await Task.yield()
            if includeWallpapers {
                theme.refreshWallpaperBackupForExport()
                LyricBackgroundStore.refreshForExport()
            }
            exportStatus.update(includePhotos ? "打包写真与封面" : "写入文件")
            await Task.yield()
            // 打包要在后台跑：写真和封面多的时候这活儿要好几秒，
            // 留在主线程就成了「界面冻住、转圈不动」，进度文字也就白设了
            let snapshot = Self.captureBackupFiles(includePhotos: includePhotos)
            exportStatus.update("写入文件")
            await Task.yield()
            let data = await Task.detached(priority: .userInitiated) {
                Self.buildBackupData(
                    includeAccounts: includeAccounts,
                    includeWallpapers: includeWallpapers,
                    includePhotos: includePhotos,
                    snapshot: snapshot
                )
            }.value
            exportStatus.finish()
            guard let data else {
                backupMessage = "备份生成失败：存在无法序列化的设置项"
                ToastCenter.shared.show("备份生成失败")
                return
            }
            backupDoc = BackupDocument(data: data)
            backupMessage = "备份已生成，正在打开保存面板…"
            BeansLogger.shared.log("导出配置备份（账号=\(includeAccounts ? "包含" : "排除") 壁纸=\(includeWallpapers ? "包含" : "排除")）", level: .info)
            showExportBackup = true
        }
    }

    /// 备份里那些「文件型」内容（字体、写真、自选封面）先在主线程取出来，
    /// 打包的活儿再拿到后台去干：这些 store 只在主线程写过，直接扔后台读不安全。
    private struct BackupFileSnapshot: Sendable {
        var fontName: String?
        var fontData: Data?
        var artistPhotos: [String: [String]] = [:]
        var customCovers: [[String: String]] = []
    }

    private static func captureBackupFiles(includePhotos: Bool) -> BackupFileSnapshot {
        var snapshot = BackupFileSnapshot()
        if let font = FontManager.exportFontData() {
            snapshot.fontName = font.name
            snapshot.fontData = font.data
        }
        guard includePhotos else { return snapshot }
        snapshot.artistPhotos = ArtistPhotoLibrary.shared.exportForBackup()
        snapshot.customCovers = CustomSongCoverStore.shared.exportForBackup()
        return snapshot
    }

    private static func buildBackupData(
        includeAccounts: Bool,
        includeWallpapers: Bool,
        includePhotos: Bool,
        snapshot: BackupFileSnapshot
    ) -> Data? {
        let defaults = UserDefaults.standard
        var payload: [String: Any] = [:]
        for (key, value) in defaults.dictionaryRepresentation() {
            guard Self.isBackupCandidateKey(key) else { continue }
            guard !Self.isExcludedBackupKey(key, includeAccounts: includeAccounts, includeWallpapers: includeWallpapers) else { continue }
            // 超大原始 Data 直接跳过（壁纸 base64 已以字符串形式存于 beans.wallpapers.data，不受影响）
            // 本地歌单 / 关注歌手可能比较大，单独给到 8 MB；其余仍然 2 MB 上限。
            let bigKeys: Set<String> = [
                "beans.localLibrary.playlists",
                "beans.followedArtists.v1",
                "beans.unblock.presets",
                "beans.syncedPlaylistCache.playlists.v1",
                "beans.syncedPlaylistCache.songs.v1",
            ]
            let dataLimit = bigKeys.contains(key) ? 32 * 1024 * 1024 : 8 * 1024 * 1024
            if let data = value as? Data, data.count > dataLimit { continue }
            let safe = Self.backupJSONSafe(value)
            // 逐个校验可序列化，异常类型直接跳过，避免整份备份生成失败
            guard JSONSerialization.isValidJSONObject([key: safe]) else { continue }
            payload[key] = safe
        }
        // 字体文件（Documents/Fonts）随备份一起导出
        if let name = snapshot.fontName, let data = snapshot.fontData {
            payload["beans.font.restore"] = [
                "name": name,
                "data": data.base64EncodedString(),
            ] as [String: Any]
        }
        // 上传的写真和自选封面都是文件，单独打包成 base64 一起带走
        if includePhotos {
            if !snapshot.artistPhotos.isEmpty { payload["beans.backup.files.artistPhotos"] = snapshot.artistPhotos }
            if !snapshot.customCovers.isEmpty { payload["beans.backup.files.customCovers"] = snapshot.customCovers }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        payload["beans.backup.meta"] = [
            "app": "随身听",
            "created": ISO8601DateFormatter().string(from: Date()),
            "version": version,
            "includedAccounts": includeAccounts,
            "includedWallpapers": includeWallpapers,
            "excluded": [
                includeAccounts ? nil : "account",
                includeWallpapers ? nil : "wallpapers",
                "search history",
                "logs",
            ].compactMap { $0 }.joined(separator: ", "),
        ] as [String: Any]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    private static func backupDateString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// 读取用户选择的备份文件并解析，弹确认后恢复
    private func handleBackupImport(_ url: URL) {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            ToastCenter.shared.show("备份文件解析失败")
            return
        }
        pendingRestore = json
        showRestoreConfirm = true
    }

    /// 恢复：把 JSON 备份中除账号、搜索记录和日志外的本 App 设置写回 UserDefaults
    private func applyRestore(_ json: [String: Any]?) {
        guard let json else { return }
        let defaults = UserDefaults.standard
        var count = 0
        for (key, value) in json {
            guard Self.isBackupCandidateKey(key) else { continue }
            guard !Self.isExcludedBackupKey(key, includeAccounts: true, includeWallpapers: true) else { continue }
            guard let restored = backupPlistSafe(value) else { continue }
            defaults.set(restored, forKey: key)
            count += 1
        }
        // 兼容旧备份：旧版本只有一套背景，恢复后让浅色和深色都继承它。
        if json["beans.background.custom.light"] == nil,
           json["beans.background.custom.dark"] == nil,
           let legacy = json["beans.background.custom"] as? String {
            defaults.set(legacy, forKey: "beans.background.custom.light")
            defaults.set(legacy, forKey: "beans.background.custom.dark")
        }
        if json["beans.background.image.light"] == nil,
           json["beans.background.image.dark"] == nil,
           let legacy = json["beans.background.image"] as? String {
            defaults.set(legacy, forKey: "beans.background.image.light")
            defaults.set(legacy, forKey: "beans.background.image.dark")
        }
        theme.reloadBackgroundSettings()
        defaults.removeObject(forKey: "beans.wallpapers.deleted")
        // 恢复壁纸：写回 beans.wallpapers.* 后重建文件（沙盒路径变化也能恢复）
        theme.reloadWallpapersFromBackup()
        // 恢复歌词背景图片：路径变化时按备份的 base64 重建文件
        LyricBackgroundStore.restoreFromBackup()
        // 恢复上传的写真和自选封面（文件不在 UserDefaults 里，要单独写盘）
        if let photos = json["beans.backup.files.artistPhotos"] as? [String: Any], !photos.isEmpty {
            ArtistPhotoLibrary.shared.restoreFromBackup(photos)
            count += 1
        }
        if let covers = json["beans.backup.files.customCovers"] as? [[String: Any]], !covers.isEmpty {
            CustomSongCoverStore.shared.restoreFromBackup(covers)
            count += 1
        }
        // 恢复字体文件
        if let fontPayload = json["beans.font.restore"] as? [String: Any],
           let name = fontPayload["name"] as? String,
           let b64 = fontPayload["data"] as? String,
           let fontData = Data(base64Encoded: b64) {
            if FontManager.restoreFont(name: name, data: fontData) {
                count += 1
            }
        }
        // 备份里带着本机歌单、关注歌手和已导入音源，恢复后让内存里的数据立刻跟上。
        LocalLibraryStore.shared.reloadFromDefaults()
        FollowedArtistStore.shared.reloadFromDefaults()
        UnblockSourceStore.shared.reloadFromDefaults()
        // 云端歌单缓存、登录信息、关注歌手这些之前只写了盘没刷新内存，看起来像没恢复。
        SyncedPlaylistCache.shared.reloadFromDefaults()
        auth.reloadFromDefaults()
        QQMusicAuth.shared.reloadFromDefaults()
        KugouMusicAuth.shared.reloadFromDefaults()
        NotificationCenter.default.post(name: .beansNeteaseLoginDidUpdate, object: nil)
        NotificationCenter.default.post(name: .beansQQLoginDidUpdate, object: nil)
        NotificationCenter.default.post(name: .beansKugouLoginDidUpdate, object: nil)
        NotificationCenter.default.post(name: .beansBackupRestored, object: nil)
        BeansLogger.shared.log("恢复配置备份：\(count) 项设置", level: .info)
        if count > 0 {
            BeansHaptics.success()
            backupMessage = "已恢复 \(count) 项设置，部分设置需重启应用后完全生效"
            ToastCenter.shared.show("已恢复 \(count) 项设置")
        } else {
            backupMessage = "备份中未找到可恢复的设置"
        }
    }

    private var legacyTabBarSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "iphone.gen3")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("低系统悬浮底栏")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Text("仅 iOS 26 以下生效，用来模拟高系统悬浮底栏")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Button("默认") {
                    resetLegacyTabBar()
                    BeansHaptics.select()
                }
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(Color.beansAmber)
                .buttonStyle(.plain)
            }
            settingsSlider("圆润度", valueText: "\(Int(legacyTabCornerRadius))") {
                Slider(value: $legacyTabCornerRadius, in: 18...42, step: 1)
                    .tint(Color.beansAmber)
            }
            settingsSlider("长度", valueText: "\(Int(legacyTabWidth))") {
                Slider(value: $legacyTabWidth, in: 300...420, step: 1)
                    .tint(Color.beansAmber)
            }
            settingsSlider("X 位置", valueText: signedIntText(legacyTabOffsetX)) {
                Slider(value: $legacyTabOffsetX, in: -40...40, step: 1)
                    .tint(Color.beansAmber)
            }
            settingsSlider("Y 位置", valueText: signedIntText(legacyTabOffsetY)) {
                Slider(value: $legacyTabOffsetY, in: -36...36, step: 1)
                    .tint(Color.beansAmber)
            }
        }
        .padding(14)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func resetLegacyTabBar() {
        legacyTabCornerRadius = 32
        legacyTabWidth = 356
        legacyTabOffsetX = 0
        legacyTabOffsetY = 0
    }

    private func signedIntText(_ value: Double) -> String {
        let intValue = Int(value.rounded())
        if intValue == 0 { return "0" }
        return intValue > 0 ? "+\(intValue)" : "\(intValue)"
    }

    private func layoutSettingSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        settingsSlider(title, valueText: String(format: format, value.wrappedValue)) {
            Slider(value: value, in: range, step: step)
                .tint(Color.beansAmber)
        }
    }

    private func settingsSlider<Content: View>(_ title: String, valueText: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(LocalizedStringKey(title))
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text(valueText)
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansAmber)
            }
            content()
                .transaction { transaction in transaction.animation = nil }
        }
    }

    /// 任意 UserDefaults 值 → JSON 可序列化（Data 转 base64、Date 转时间戳）
    private static func backupJSONSafe(_ value: Any) -> Any {
        if let data = value as? Data {
            return ["__beansData__": data.base64EncodedString()]
        }
        if let date = value as? Date { return date.timeIntervalSince1970 }
        if let dict = value as? [String: Any] { return dict.mapValues { backupJSONSafe($0) } }
        if let array = value as? [Any] { return array.map { backupJSONSafe($0) } }
        if let dict = value as? [String: String] { return dict }
        if let array = value as? [String] { return array }
        return value
    }

    /// JSON 值 → UserDefaults 可存类型（只保留 plist 兼容类型）
    private func backupPlistSafe(_ value: Any) -> Any? {
        if let dict = value as? [String: Any], dict.count == 1,
           let b64 = dict["__beansData__"] as? String,
           let data = Data(base64Encoded: b64) {
            return data
        }
        if value is String || value is NSNumber { return value }
        if let array = value as? [Any] {
            let mapped = array.compactMap { backupPlistSafe($0) }
            return mapped.count == array.count ? mapped : nil
        }
        if let dict = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (k, v) in dict {
                guard let mv = backupPlistSafe(v) else { return nil }
                result[k] = mv
            }
            return result
        }
        return nil
    }

    private var runtimeEnvironmentFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    runtimeEnvironmentExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 28)
                    Text("运行环境")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Spacer(minLength: 0)
                    Image(systemName: runtimeEnvironmentExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansComment)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if runtimeEnvironmentExpanded {
                runtimeEnvironmentRow("设备", value: "\(UIDevice.current.model) · \(DeviceIdentity.hardwareModel)")
                runtimeEnvironmentRow("系统", value: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
                runtimeEnvironmentRow("版本", value: runtimeVersionText)
                runtimeEnvironmentRow("界面尺寸", value: runtimeScreenDimensions)
                Button {
                    UIPasteboard.general.string = DeviceIdentity.userID
                    ToastCenter.shared.show("设备标识已复制")
                } label: {
                    runtimeEnvironmentRow("设备标识", value: DeviceIdentity.userID, monospaced: true)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 14)
    }

    private func runtimeEnvironmentRow(_ title: String, value: String, monospaced: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansSecondary)
            Spacer(minLength: 12)
            Text(value)
                .font(monospaced ? .system(size: 11, design: .monospaced) : BeansFont.appFont(12, .medium))
                .foregroundStyle(Color.beansComment)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var runtimeVersionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "Beans \(version) (Build \(build))"
    }

    private var runtimeScreenDimensions: String {
        let bounds = UIScreen.main.bounds
        return "\(Int(bounds.width)) × \(Int(bounds.height)) @\(Int(UIScreen.main.scale.rounded()))x"
    }

    private func disclaimerRow(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text("\(index)")
                .font(BeansFont.appFont(11, .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.beansAmber, Color.beansHighlight],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
            Text(text)
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansAmber)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.beansAmber.opacity(0.075))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.beansAmber.opacity(0.22), lineWidth: 0.8)
                }
        )
    }

    private func normalizedFloatingImageBase64(from data: Data) -> String? {
        guard let image = UIImage(data: data) else { return nil }
        let maxDimension: CGFloat = 240
        let longestSide = max(image.size.width, image.size.height)
        let scale = longestSide > maxDimension ? maxDimension / longestSide : 1
        let size = CGSize(
            width: max(1, image.size.width * scale),
            height: max(1, image.size.height * scale)
        )
        let renderer = UIGraphicsImageRenderer(size: size)
        let normalized = renderer.jpegData(withCompressionQuality: 0.82) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return normalized.base64EncodedString()
    }

    /// 壁纸格子：点击应用到所选外观；使用中的壁纸显示主题色边框+勾选；右上角删除
    private func wallpaperCell(path: String, appearance: BeansWallpaperAppearance) -> some View {
        let isActive = path == theme.backgroundImagePath(for: appearance.colorScheme)
        return ZStack(alignment: .topTrailing) {
            Button {
                BeansHaptics.tap()
                theme.applyWallpaper(at: path, for: appearance.colorScheme)
            } label: {
                Group {
                    if let img = BeansImageFileCache.image(at: path) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.beansGlassFill
                    }
                }
                .frame(height: 108)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.beansAmber)
                            .background { BeansSurface(shape: Circle()) }
                            .padding(5)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                BeansHaptics.medium()
                theme.deleteWallpaper(at: path)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 28, height: 28)
                    .background { BeansSurface(shape: Circle()) }
                    .clipShape(Circle())
                    .contentShape(Circle())
                    .padding(6)
            }
            .buttonStyle(.plain)
            .zIndex(2)
        }
    }
}

// MARK: - 均衡器

private struct SettingsCatalogGroup<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
            .padding(.horizontal, 16)
            .background {
                let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
                BeansGlass(shape: shape)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.055), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct SettingsLiquidSheetPresentation: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content
                .presentationBackground(.clear)
                .presentationCornerRadius(28)
        } else {
            content
        }
    }
}

/// The iOS 26 sheet host can drop its glass sampling layer at the compact
/// detent. Keep a single transparent glass surface only while compact, rather
/// than stacking another glass layer after the sheet has expanded.
private struct SettingsCompactGlassSurface: View {
    @AppStorage("beans.disableLiquidGlass") private var disableLiquidGlass = false
    @ObservedObject private var theme = ThemeStore.shared

    private var usesNativeLiquidSurface: Bool {
        guard !disableLiquidGlass else { return false }
        return theme.uiStyle == .liquid || theme.uiStyle == .nativeClean
    }

    var body: some View {
        GeometryReader { proxy in
            if #available(iOS 26, *), usesNativeLiquidSurface,
               proxy.size.height < UIScreen.main.bounds.height * 0.82 {
                GlassEffectContainer {
                    ZStack {
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .fill(Color.beansGlassFill.opacity(0.26))
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .fill(.clear)
                            .glassEffect(.clear, in: .rect(cornerRadius: 28))
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .fill(theme.liquidGlassTint.opacity(0.12))
                    }
                }
                .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
    }
}

/// 单独呈现底栏可见项编辑，避免首次打开设置时同时创建多组 Tab 状态绑定。
private struct TabVisibilitySettingsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @State private var visibility = BeansTabVisibility.load()
    @AppStorage("beans.headerAccessoryMode") private var headerAccessoryModeRaw = BeansHeaderAccessoryMode.avatar.rawValue

    private var visibleTabCount: Int {
        RootTab.bottomTabs.filter { visibility.isVisible($0) }.count
    }

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                SettingsCatalogGroup {
                    tabToggle("主页", systemName: "house.fill", tab: .discover)
                    Divider().overlay(Color.beansComment.opacity(0.15))
                    tabToggle("精选", systemName: "dot.radiowaves.left.and.right", tab: .playlists)
                    Divider().overlay(Color.beansComment.opacity(0.15))
                    tabToggle("歌单", systemName: "music.note.list", tab: .library)
                    Divider().overlay(Color.beansComment.opacity(0.15))
                    tabToggle("直播", systemName: "tv", tab: .live)
                    Divider().overlay(Color.beansComment.opacity(0.15))
                    tabToggle("我的", systemName: "person.crop.circle", tab: .profile)
                    Divider().overlay(Color.beansComment.opacity(0.15))
                    tabToggle("搜索", systemName: "magnifyingglass", tab: .search)
                    Divider().overlay(Color.beansComment.opacity(0.15))
                    Picker("右上角入口", selection: $headerAccessoryModeRaw) {
                        ForEach(BeansHeaderAccessoryMode.allCases) { item in
                            Text(item.title).tag(item.rawValue)
                        }
                    }
                    .font(BeansFont.appFont(15))
                    .tint(Color.beansAmber)
                    .padding(.vertical, 8)
                }
                .padding(16)
            }
            .navigationTitle("底部栏显示")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .foregroundStyle(Color.beansAmber)
                }
            }
        }
        .modifier(BeansSheetModifier(detents: [.fraction(0.5)], dragIndicator: true))
    }

    private func tabToggle(_ title: String, systemName: String, tab: RootTab) -> some View {
        Toggle(isOn: visibilityBinding(for: tab)) {
            Label(title, systemImage: systemName)
                .font(BeansFont.appFont(15))
                .foregroundStyle(Color.beansLabel)
        }
        .toggleStyle(.switch)
        .tint(Color.beansAmber)
        .padding(.vertical, 10)
        .disabled(visibility.isVisible(tab) && visibleTabCount <= 1)
    }

    private func visibilityBinding(for tab: RootTab) -> Binding<Bool> {
        Binding(
            get: { visibility.isVisible(tab) },
            set: { isVisible in
                guard !(visibility.isVisible(tab) && !isVisible && visibleTabCount <= 1) else { return }
                visibility.setVisible(isVisible, for: tab)
                visibility.save()
            }
        )
    }
}

struct EqualizerSettingsView: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var equalizer = BeansEqualizer.shared
    @State private var newPresetName = ""
    @State private var showPresetNamePrompt = false

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { equalizer.isEnabled },
            set: { equalizer.setEnabled($0) }
        )
    }

    private func gainBinding(_ index: Int) -> Binding<Double> {
        Binding(
            get: { equalizer.bandGains.indices.contains(index) ? equalizer.bandGains[index] : 0 },
            set: { equalizer.setBandGain(at: index, to: $0) }
        )
    }

    private var preampBinding: Binding<Double> {
        Binding(
            get: { equalizer.preampGain },
            set: { equalizer.setPreampGain($0) }
        )
    }

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        EqualizerResponseView(
                            gains: equalizer.bandGains,
                            preampGain: equalizer.preampGain
                        )
                        controlCard
                        presetCard
                        bandsCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                    .beansAdaptiveContentWidth(compact: 680, regular: 980)
                }
                .beansScrollIndicatorsHidden()
            }
            .navigationTitle(beansLocalized("均衡器", "Equalizer"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(beansLocalized("完成", "Done")) { dismiss() }
                }
            }
            .alert(
                beansLocalized("保存自定义预设", "Save custom preset"),
                isPresented: $showPresetNamePrompt
            ) {
                TextField(
                    beansLocalized("预设名称", "Preset name"),
                    text: $newPresetName
                )
                Button(beansLocalized("保存", "Save")) {
                    if equalizer.saveCustomPreset(name: newPresetName) {
                        BeansHaptics.select()
                    }
                    newPresetName = ""
                }
                Button(beansLocalized("取消", "Cancel"), role: .cancel) {
                    newPresetName = ""
                }
            } message: {
                Text(beansLocalized("保存当前频段和前级增益，之后可以一键恢复。", "Save the current bands and preamp for one-tap recall later."))
            }
        }
    }

    private var controlCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: enabledBinding) {
                HStack(spacing: 11) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(beansLocalized("启用均衡器", "Enable Equalizer"))
                            .font(BeansFont.appFont(15, .semibold))
                            .foregroundStyle(Color.beansLabel)
                    }
                }
            }
            .toggleStyle(.switch)
            .tint(Color.beansAmber)

            Divider().overlay(Color.beansComment.opacity(0.14))

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(beansLocalized("前级增益", "Preamp"))
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(String(format: "%+.1f dB", equalizer.preampGain))
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(abs(equalizer.preampGain) > 0.01 ? Color.beansAmber : Color.beansComment)
                        .monospacedDigit()
                }
                Slider(value: preampBinding, in: -BeansEqualizer.maximumGain...BeansEqualizer.maximumGain, step: 0.5)
                    .tint(Color.beansAmber)
                    .transaction { transaction in transaction.animation = nil }
                HStack {
                    Text("-12")
                    Spacer()
                    Text(beansLocalized("不增益", "Unity"))
                    Spacer()
                    Text("+12")
                }
                .font(BeansFont.appFont(10))
                .foregroundStyle(Color.beansComment.opacity(0.75))
            }
        }
        .padding(14)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)) }
    }

    private var presetCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(beansLocalized("预设", "Preset"))
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Menu {
                    ForEach(BeansEqualizerPreset.allCases.filter { $0 != .custom }) { preset in
                        Button(preset.displayName) {
                            equalizer.applyPreset(preset)
                            BeansHaptics.select()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(equalizer.selectedCustomPresetName ?? equalizer.selectedPreset.displayName)
                            .font(BeansFont.appFont(13, .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 11)
                    .frame(height: 31)
                    .background { BeansSurface(shape: Capsule()) }
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(BeansEqualizerPreset.allCases.filter { $0 != .custom }) { preset in
                    let selected = equalizer.selectedPreset == preset
                    Button {
                        equalizer.applyPreset(preset)
                        BeansHaptics.select()
                    } label: {
                        Text(preset.displayName)
                            .font(BeansFont.appFont(11.5, selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.beansAmber : Color.beansLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background {
                                Capsule().fill(selected ? Color.beansAmber.opacity(0.14) : Color.primary.opacity(0.035))
                            }
                            .overlay {
                                Capsule().strokeBorder(selected ? Color.beansAmber.opacity(0.42) : Color.primary.opacity(0.06), lineWidth: 0.8)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }

            if !equalizer.customPresets.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text(beansLocalized("我的预设", "My presets"))
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansComment)
                    ForEach(equalizer.customPresets) { preset in
                        HStack(spacing: 8) {
                            Button {
                                equalizer.applyCustomPreset(preset)
                                BeansHaptics.select()
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: equalizer.selectedCustomPresetName == preset.name ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(equalizer.selectedCustomPresetName == preset.name ? Color.beansAmber : Color.beansComment)
                                    Text(preset.name)
                                        .font(BeansFont.appFont(12.5, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                            Button {
                                equalizer.deleteCustomPreset(preset)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.beansComment)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    newPresetName = equalizer.selectedCustomPresetName ?? ""
                    showPresetNamePrompt = true
                } label: {
                    Label(beansLocalized("保存当前预设", "Save current preset"), systemImage: "square.and.arrow.down")
                        .font(BeansFont.appFont(12.5, .medium))
                        .foregroundStyle(Color.beansAmber)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 10, style: .continuous)) }
                }
                .buttonStyle(.plain)

                Button {
                    equalizer.reset()
                    BeansHaptics.select()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 42, height: 34)
                        .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 10, style: .continuous)) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(beansLocalized("重置调节", "Reset adjustments"))
            }
        }
        .padding(14)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)) }
    }

    private var bandsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(beansLocalized("自定义调节", "Custom tuning"))
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text(beansLocalized("范围 -12 dB 至 +12 dB", "Range: -12 dB to +12 dB"))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
            }

            ForEach(Array(BeansEqualizer.bandFrequencies.enumerated()), id: \.offset) { index, frequency in
                equalizerBandRow(index: index, frequency: frequency)
                if index < BeansEqualizer.bandFrequencies.count - 1 {
                    Divider().overlay(Color.beansComment.opacity(0.14))
                }
            }
        }
        .padding(14)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)) }
    }

    private func equalizerBandRow(index: Int, frequency: Double) -> some View {
        let gain = equalizer.bandGains.indices.contains(index) ? equalizer.bandGains[index] : 0
        return VStack(spacing: 6) {
            HStack {
                Text(frequencyLabel(frequency))
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text(String(format: "%+.1f dB", gain))
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(abs(gain) > 0.01 ? Color.beansAmber : Color.beansComment)
                    .monospacedDigit()
            }
            Slider(value: gainBinding(index), in: -BeansEqualizer.maximumGain...BeansEqualizer.maximumGain, step: 0.5)
                .tint(Color.beansAmber)
                .transaction { transaction in transaction.animation = nil }
            HStack {
                Text("-12")
                Spacer()
                Text("0")
                Spacer()
                Text("+12")
            }
            .font(BeansFont.appFont(10))
            .foregroundStyle(Color.beansComment.opacity(0.75))
        }
    }

    private func frequencyLabel(_ frequency: Double) -> String {
        if frequency >= 1_000 {
            let value = frequency / 1_000
            return value.rounded() == value ? "\(Int(value)) kHz" : String(format: "%.1f kHz", value)
        }
        return "\(Int(frequency)) Hz"
    }
}

private struct EqualizerResponseView: View {
    let gains: [Double]
    let preampGain: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(beansLocalized("频响预览", "Response preview"))
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text(beansLocalized("拖动下方频段，实时塑造声音", "Shape the sound in real time by tuning each band below"))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "waveform.path")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color.beansAmber)
            }

            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                let values = responseValues
                ZStack {
                    VStack(spacing: 0) {
                        ForEach(0..<5, id: \.self) { _ in
                            Divider().overlay(Color.beansComment.opacity(0.12))
                            Spacer()
                        }
                    }
                    Path { path in
                        guard let first = values.first else { return }
                        path.move(to: CGPoint(x: 0, y: yPosition(first, height: height)))
                        for index in values.indices.dropFirst() {
                            let x = width * CGFloat(index) / CGFloat(max(values.count - 1, 1))
                            path.addLine(to: CGPoint(x: x, y: yPosition(values[index], height: height)))
                        }
                    }
                    .stroke(
                        LinearGradient(
                            colors: [Color.beansAmber.opacity(0.65), Color.beansAmber, Color.beansHighlight],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                    )
                    Path { path in
                        guard let first = values.first else { return }
                        path.move(to: CGPoint(x: 0, y: height))
                        path.addLine(to: CGPoint(x: 0, y: yPosition(first, height: height)))
                        for index in values.indices.dropFirst() {
                            let x = width * CGFloat(index) / CGFloat(max(values.count - 1, 1))
                            path.addLine(to: CGPoint(x: x, y: yPosition(values[index], height: height)))
                        }
                        path.addLine(to: CGPoint(x: width, y: height))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [Color.beansAmber.opacity(0.22), Color.beansAmber.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .frame(height: 108)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7)
            }

            HStack {
                Text("31 Hz")
                Spacer()
                Text("1 kHz")
                Spacer()
                Text("16 kHz")
            }
            .font(BeansFont.appFont(10))
            .foregroundStyle(Color.beansComment)
        }
        .padding(14)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)) }
    }

    private var responseValues: [Double] {
        guard !gains.isEmpty else { return [preampGain] }
        return gains.map { min(max($0 + preampGain * 0.35, -12), 12) }
    }

    private func yPosition(_ value: Double, height: CGFloat) -> CGFloat {
        let normalized = (value + 12) / 24
        return height * CGFloat(1 - normalized)
    }
}

// MARK: - 壁纸照片选择器（PHPicker 封装：iOS 14+ 兼容，支持多选图片）

struct WallpaperPhotoPicker: UIViewControllerRepresentable {
    var allowsMultiple = true
    let onPicked: (Data) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        // Explicitly use a generous finite limit. `0` means unlimited on most
        // systems, but some older Photos pickers silently cap that mode.
        config.selectionLimit = allowsMultiple ? 100 : 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: WallpaperPhotoPicker
        init(_ parent: WallpaperPhotoPicker) { self.parent = parent }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            for result in results {
                let provider = result.itemProvider
                if provider.canLoadObject(ofClass: UIImage.self) {
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                        guard let data, !data.isEmpty else { return }
                        DispatchQueue.main.async {
                            self.parent.onPicked(data)
                        }
                    }
                }
            }
        }
    }
}

struct AvatarMediaSelection {
    let data: Data
    let fileExtension: String
    let isVideo: Bool
}

/// 头像可从相册选择静态图片或视频；视频保留为本地文件供头像循环播放。
struct AvatarMediaPicker: UIViewControllerRepresentable {
    let onPicked: (AvatarMediaSelection) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: AvatarMediaPicker

        init(_ parent: AvatarMediaPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider else { return }

            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                    guard let url, let data = try? Data(contentsOf: url), !data.isEmpty else { return }
                    let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
                    DispatchQueue.main.async {
                        self.parent.onPicked(AvatarMediaSelection(data: data, fileExtension: ext, isVideo: true))
                    }
                }
            } else {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, !data.isEmpty else { return }
                    let imageExtension = provider.registeredTypeIdentifiers
                        .compactMap { UTType($0)?.preferredFilenameExtension }
                        .first ?? "jpg"
                    DispatchQueue.main.async {
                        self.parent.onPicked(AvatarMediaSelection(data: data, fileExtension: imageExtension, isVideo: false))
                    }
                }
            }
        }
    }
}

// MARK: - 字体文件选择器（UIDocumentPicker 包装，比 SwiftUI fileImporter 稳定：所有文件可选，系统 asCopy 复制到沙盒）

struct FontDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: FontDocumentPicker
        init(_ parent: FontDocumentPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            parent.onPick(url)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}
    }
}
// MARK: - 配置备份文档（SwiftUI 原生 fileExporter 导出，稳定可靠）

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
// MARK: - 配置备份文件选择器（UIDocumentPicker 封装：比 SwiftUI fileImporter 稳定，所有文件可选）

struct BackupDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .plainText, .item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: BackupDocumentPicker
        init(_ parent: BackupDocumentPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            parent.onPick(url)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}
    }
}

// MARK: - 「我的」页里点开某一组设置的独立页面

private struct FocusedSettingsSheet: View {
    let group: SettingsGroupFocus
    var onClose: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @ObservedObject private var exportStatus = BackupExportStatus.shared

    var body: some View {
        // 原来外面套了一层 NavigationStack，iOS 26 上在 sheet 里重建导航列时
        // 会在 SwiftUI 内部的 NavigationColumnState 抛错直接闪退（播放设置、
        // 账号登录、备份清理三处都走这个面板）。这里改成自绘顶栏，不再经过
        // 导航栈，样式和系统导航栏基本一致：左边「关闭」，中间标题。
        VStack(spacing: 0) {
            ZStack {
                if exportStatus.isBusy {
                    // 导出/打包的时候标题整个换成进度：原来放在按钮底下那行小字，
                    // 字太小又不显眼，眼神不好根本看不见
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在导出：\(exportStatus.text ?? "")·\(exportStatus.elapsedText(at: context.date))")
                                .font(BeansFont.appFont(14, .semibold))
                                .foregroundStyle(Color.beansLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                } else {
                    Text(group.title)
                        .font(BeansFont.appFont(16, .semibold))
                        .foregroundStyle(Color.beansLabel)
                }
                HStack {
                    Button("关闭") {
                        BeansHaptics.tap()
                        onClose()
                        dismiss()
                    }
                    .font(BeansFont.appFont(15))
                    .foregroundStyle(Color.beansAmber)
                    Spacer()
                    // 右侧留白，保证标题真正居中
                    Text("关闭")
                        .font(BeansFont.appFont(15))
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 6)

            SettingsView(focus: group)
        }
        .background(Color.beansBackground.ignoresSafeArea())
        // 埋点：万一还是闪退，下次启动的「崩溃诊断」里能看到最后停在哪个面板
        .onAppear { CrashReporter.shared.beginContext("focus-\(group.rawValue)") }
        .onDisappear { CrashReporter.shared.endContext("focus-\(group.rawValue)") }
    }
}


extension SettingsView {
    /// 歌手写真 + 歌词缓存：单独一块，和试听缓存分开，清理要过 3 秒确认
    var portraitAndLyricCacheSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.rectangle.stack.fill")
                    .foregroundStyle(Color.beansAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("歌手写真")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("自己传的 \(artistPhotoCount) 张 · \(artistPhotoSize) · 下载的 \(downloadedPortraitCount) 张")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                CountdownConfirmButton {
                    _ = ArtistPhotoLibrary.shared.clearAll()
                    _ = ArtistPortraitStore.shared.clearDownloadedPortraits()
                    artistPhotoCount = 0
                    artistPhotoSize = ArtistPhotoLibrary.shared.sizeText()
                    downloadedPortraitCount = 0
                    backupMessage = "已清空歌手写真"
                    ToastCenter.shared.show("已清空歌手写真")
                }
            }
            Divider().opacity(0.35)
            HStack(spacing: 10) {
                Image(systemName: "text.quote")
                    .foregroundStyle(Color.beansAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("搜索歌词")
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("已存 \(lyricCacheCount) 首的歌词")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                CountdownConfirmButton {
                    let removed = LyricsCache.shared.clearAll()
                    lyricCacheCount = 0
                    backupMessage = "已清除 \(removed) 首歌词缓存"
                    ToastCenter.shared.show("已清除歌词缓存")
                }
            }
            Text("这两项单独清，点一下先等 3 秒再确认，免得手滑；上面的试听缓存不会动到它们。")
                .font(BeansFont.appFont(10))
                .foregroundStyle(Color.beansComment)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .onAppear {
            artistPhotoCount = ArtistPhotoLibrary.shared.totalCount()
            artistPhotoSize = ArtistPhotoLibrary.shared.sizeText()
            downloadedPortraitCount = ArtistPortraitStore.shared.downloadedPortraitCount()
            lyricCacheCount = LyricsCache.shared.count()
        }
    }
}
