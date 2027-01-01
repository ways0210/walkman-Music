import SwiftUI

/// 电台／播客这一块自己的显示设置，和音乐那边完全分开：
/// 常亮一个开关，外观一套三档，都存在自己的 key 里。
enum RadioDisplaySettings {
    /// 播放界面常亮（默认开）
    static let keepScreenOnKey = "beans.radio.keepScreenOn"
    /// 外观：跟随系统 / 浅色 / 深色（默认跟随系统）
    static let themeModeKey = "beans.radio.themeMode"
}

/// 电台／播客全部界面的外观。
///
/// 挂在电台入口那一层（RadioHomeView）上，里面所有页面、弹层都跟着走；
/// 和音乐那边的 beans.themeMode 互不影响。
extension BeansThemeMode {
    static var radioStored: BeansThemeMode {
        let raw = UserDefaults.standard.string(forKey: RadioDisplaySettings.themeModeKey)
        return BeansThemeMode(rawValue: raw ?? "") ?? .system
    }
}

/// 电台播放页常亮。
///
/// 条件就三条：设置里开着、停在播放界面、而且真的在播。
/// 定时到点停了或者手动暂停，isPlaying 变 false，这里自动把常亮撤掉，
/// 交回系统按自动锁屏时间黑屏。
struct RadioScreenAwakeModifier: ViewModifier {
    @AppStorage(RadioDisplaySettings.keepScreenOnKey) private var keepOn = true
    @Environment(\.scenePhase) private var scenePhase

    /// 当前是不是真的在出声
    let isPlaying: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { sync() }
            .onDisappear { PlayerScreenAwakeCenter.shared.setActive(false) }
            .onChange(of: keepOn) { _ in sync() }
            .onChange(of: isPlaying) { _ in sync() }
            .onChange(of: scenePhase) { phase in
                // 从后台回来系统会把 idleTimer 复位，回来要重新打开
                if phase == .active, keepOn, isPlaying {
                    PlayerScreenAwakeCenter.shared.setActive(true)
                    PlayerScreenAwakeCenter.shared.refresh()
                }
            }
    }

    private func sync() {
        PlayerScreenAwakeCenter.shared.setActive(keepOn && isPlaying)
    }
}

/// 音乐和电台各有一套外观，但同一个窗口同一时间只能有一种。
///
/// 电台是全屏盖在最上面的，所以它一打开就把整个窗口换成电台那套，退出来再还原音乐那套。
/// 只在内层设 preferredColorScheme 压不过外层已经写了非空值的情况（外层赢），
/// 所以必须在这一层做让路。
struct BeansRadioAwareAppearance: ViewModifier {
    /// 音乐那边当前选的外观
    let musicMode: BeansThemeMode

    @AppStorage(RadioDisplaySettings.themeModeKey) private var radioThemeRaw = BeansThemeMode.system.rawValue
    @State private var radioOpen = RadioManager.shared.isPresented

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(activeMode.colorScheme)
            .onReceive(RadioManager.shared.$isPresented) { radioOpen = $0 }
    }

    private var activeMode: BeansThemeMode {
        guard radioOpen else { return musicMode }
        return BeansThemeMode(rawValue: radioThemeRaw) ?? .system
    }
}
