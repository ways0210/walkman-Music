import SwiftUI
import UIKit

@main
struct BeansApp: App {
    /// 长按图标的快捷项：冷启动要在这里接住 launchOptions
    @UIApplicationDelegateAdaptor(BeansAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var auth = AuthStore()
    @StateObject private var player = PlayerManager()
    @StateObject private var theme = ThemeStore.shared
    @StateObject private var favorites = FavoritesStore.shared
    /// 电台：独立于音乐的播放器、收藏与播放状态
    @StateObject private var radio = RadioManager.shared
    /// 设备授权：没授权的设备挡在门口
    @StateObject private var licenseGate = LicenseGate.shared
    /// 前台定时校验授权（断网进来、之后续上网络也不至于一直放行）
    @State private var licenseHeartbeat: Task<Void, Never>?
    /// 免责声明确认状态：未确认前主界面在模糊层下方可见，确认后移除门禁
    @AppStorage("beans.disclaimerAccepted") private var disclaimerAccepted = false
    @AppStorage("beans.language") private var languageRaw = AppLanguage.chinese.rawValue
    @State private var showEasterEgg = false

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--beans-ui-smoke") {
            UserDefaults.standard.set(true, forKey: "beans.disclaimerAccepted")
            UserDefaults.standard.set(SearchProvider.bilibili.rawValue, forKey: "beans.homeSource")
        }
        #endif
        // 先用上次缓存的远程配置把各开关默认值铺上，别等网络
        RemoteDefaults.applyCached()
        // 本版本不接服务器开关：下载永久解锁、也不会被远程封禁。
        UserDefaults.standard.set(true, forKey: BeansBackendSettings.downloadUnlockKey)
        UserDefaults.standard.set(true, forKey: BeansBackendSettings.downloadGlobalUnlockKey)
        UserDefaults.standard.set(false, forKey: BeansBackendSettings.blockedKey)
        // 闪退检测：优先初始化，检测上次异常退出并安装崩溃捕获
        _ = CrashReporter.shared
        IssueDiagnostics.shared.start()
        CrashMetricCollector.shared.start()
        BeansDiagnostics.shared.start()
        // 主页暂停只应在设置页打开期间生效，避免异常退出后把暂停状态永久写入本地。，
        UserDefaults.standard.set(false, forKey: "beans.pauseHomeRendering")
        // 应用始终按设备能力请求最高刷新率，不再读取可导致重入的旧开关。
        HighRefreshKeeper.shared.startIfNeeded()
        UserDefaults.standard.register(defaults: [
            "beans.uiStyle": BeansUIStyle.nativeClean.rawValue,
            "beans.coverPlayerStyle": BeansCoverPlayerStyle.appleMusic.rawValue,
            "beans.appleMusic.showVolume": false,
            "beans.homeHideUsername": true,
            "beans.homeHeaderHideSort": true,
            "beans.homeHeaderHideRefresh": true,
            PlatformPreferenceStore.hidePickerKey: true,
            "beans.homeWallpaperBlur": 0.0,
            "beans.haptics.enabled": true,
            "beans.playback.autoResumeLast": false,
            "beans.playback.autoSkipOnFailure": true,
            "beans.nowPlaying.enabled.v1": true
        ])
        // 回听临时区只是「点过听一趟就走」的文件，冷启动清空，别占地方
        DispatchQueue.global(qos: .utility).async { RadioReplayTempCache.purge() }

        // Restore wallpaper files before the first SwiftUI frame is created.
        // Doing this in the launch task made the root view render once with a
        // fallback background and then switch to the restored wallpaper,
        // which was visible as a brief flash on every launch.
        ThemeStore.shared.restoreWallpapersIfNeeded()
        Self.migrateLyricBlurDefaultsIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(auth)
                    .environmentObject(player)
                    .environmentObject(theme)
                    .environmentObject(favorites)
                    .environmentObject(radio)
                // 电台整屏覆盖：像切到另一个 App，不是弹窗，也不带底部滑入动画
                if radio.isPresented {
                    RadioHomeView()
                        .environmentObject(radio)
                        .environmentObject(theme)
                        .environmentObject(auth)
                        .transition(.opacity)
                        .zIndex(50)
                }
                // 未确认前展示首次使用引导页（分页引导 + 免责确认）
                if !disclaimerAccepted {
                    OnboardingView { disclaimerAccepted = true }
                }
                // 引导看完还没授权的设备，必须先过这一关
                if disclaimerAccepted, licenseGate.isBlocking {
                    LicenseGateView(gate: licenseGate)
                        .transition(.opacity)
                        .zIndex(200)
                }
                if showEasterEgg {
                    EasterEggOverlay {
                        showEasterEgg = false
                    }
                    .transition(.opacity)
                    .zIndex(100)
                }
            }
            .background(BeansScrollFadeProbe())
            .environment(\.locale, Locale(identifier: languageRaw))
            .onReceive(NotificationCenter.default.publisher(for: .beansAccentChanged)) { _ in
                // 系统底栏的选中色是启动时设的，换主题后要补一刀
                TabBarAppearanceConfigurator.refreshTintGlobally()
            }
            .onReceive(NotificationCenter.default.publisher(for: .beansEasterEggRequested)) { _ in
                guard !showEasterEgg else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    showEasterEgg = true
                }
            }
            .alert("24 小时试用说明", isPresented: $licenseGate.showTrialNotice) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("能用：全部歌曲、电台回听、播客随便听，歌词、换图标、备份导入都正常。\n\n不能用：所有下载都锁着——歌曲、歌单、主页推荐、网盘、电台回听、播客都不给下，也导不出文件。\n\n想解锁：点「我的」页右上角的图标，弹出授权状态卡片，在里面填卡密就行，试用没走完也能提前激活。")
            }
            .onAppear {
                BeansCarPlayCoordinator.shared.configure(player: player)
                radio.bind(player: player)
                // 开了「跟随歌曲封面」的话，启动先把当前这首的颜色铺上
                ThemeStore.shared.refreshCoverTheme(coverURL: player.currentSong?.coverURL)
            }
            .onChange(of: player.currentSong?.coverURL) { _, url in
                ThemeStore.shared.refreshCoverTheme(coverURL: url)
            }
            .task {
                // 直接进入主页，首帧完成后恢复已安装用户的数据与媒体偏好。
                await Task.yield()
                // 授权过的老用户不等网络，先把播放恢复起来；没授权的才等校验结果
                if licenseGate.hasLocalGrant {
                    player.restorePersistedPlayMode()
                    player.resumePersistedPlaybackIfEnabled()
                    Task { await licenseGate.start() }
                } else {
                    await licenseGate.start()
                    player.restorePersistedPlayMode()
                    player.resumePersistedPlaybackIfEnabled()
                }
                FontManager.reinstallIfNeeded()
                // 不再向作者的服务器注册设备和心跳：自签自用，没必要把机型、系统版本
                // 每分钟报给别人的服务器，本地功能（播放/下载）本来就已经完全不看服务器了
                // 试听缓存按用户设定的周期清（默认 7 天），只清临时文件。
                TryListenCacheCleaner.runAutoCleanIfNeeded()
                // 听歌缓存按用户设的上限收一遍（超了先删最久没听的）
                AudioPlaybackCache.enforceLimit()
                await SourceUpdateCenter.shared.automaticallyCheckIfNeeded()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else {
                    licenseHeartbeat?.cancel()
                    licenseHeartbeat = nil
                    return
                }
                // 每次回到前台顺手重新校验一次授权：作者把到期日改成过去之后，
                // 不需要用户重装或重启也能立刻拦住
                Task { await licenseGate.refresh() }
                startLicenseHeartbeat()
                HighRefreshKeeper.shared.startIfNeeded()
                // 后台待久了界面可能回到音乐播放器，但电台还在响。
                // 这时候把电台界面重新顶回来，别让人找不到正在播的台。
                if radio.isPlaying, !radio.isPresented {
                    radio.present()
                }
            }
        }
    }

    /// 前台每 5 分钟重新问一次服务器。
    /// 堵的是「断网启动 → 本地宽限放行 → 连上网也不退出」这条路：
    /// 只要还在前台用，最多 5 分钟就会被重新校验一次。
    private func startLicenseHeartbeat() {
        licenseHeartbeat?.cancel()
        licenseHeartbeat = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
                guard !Task.isCancelled else { break }
                await licenseGate.refresh()
            }
        }
    }

    /// 旧版本歌词模糊默认太重（起始 1 行、强度 1.1），升级后一次性换成轻一点的默认；
    /// 只改还是旧默认值的用户，自己调过的不动。
    private static func migrateLyricBlurDefaultsIfNeeded() {
        let flagKey = "beans.lyricBlurMigrated.v1"
        guard !UserDefaults.standard.bool(forKey: flagKey) else { return }
        let start = UserDefaults.standard.object(forKey: "beans.lyricBlurStart") as? Int
        let amount = UserDefaults.standard.object(forKey: "beans.lyricBlurAmount") as? Double
        if start == nil || start == 1 {
            UserDefaults.standard.set(2, forKey: "beans.lyricBlurStart")
        }
        if amount == nil || abs(amount! - 1.1) < 0.001 {
            UserDefaults.standard.set(0.8, forKey: "beans.lyricBlurAmount")
        }
        UserDefaults.standard.set(true, forKey: flagKey)
    }

}

