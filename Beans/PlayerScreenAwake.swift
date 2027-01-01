import SwiftUI
import UIKit

/// 播放页屏幕常亮：只在播放页出现时生效，搜索、歌单这些页面不受影响。
enum PlayerScreenAwake {
    static let storageKey = "beans.player.keepScreenOn"
}

/// 直接开关系统的自动锁屏计时器。
/// 之前用「引用计数 + 异步设置」的写法，偶尔会算错数导致没锁住，这里改成只记一个状态。
final class PlayerScreenAwakeCenter {
    static let shared = PlayerScreenAwakeCenter()

    private var active = false
    /// 强制亮屏层：直播这种「只要在播就必须亮着」的场景用，跟设置里的开关互不影响
    private var forced = false

    /// 立刻生效（调用方都在主线程）
    func setActive(_ enabled: Bool) {
        guard active != enabled else { return }
        active = enabled
        apply(active || forced)
    }

    /// 强制层：直播在播时打开、暂停或离开时关掉
    func setForced(_ enabled: Bool) {
        guard forced != enabled else { return }
        forced = enabled
        apply(active || forced)
    }

    /// 强制重设一次，用于回到前台等场景
    func refresh() {
        apply(active || forced)
    }

    private func apply(_ enabled: Bool) {
        let work = {
            if UIApplication.shared.isIdleTimerDisabled != enabled {
                UIApplication.shared.isIdleTimerDisabled = enabled
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}

/// 挂在播放页最外层即可，所有播放器风格通用。
struct PlayerScreenAwakeModifier: ViewModifier {
    @AppStorage(PlayerScreenAwake.storageKey) private var keepOn = true
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear { PlayerScreenAwakeCenter.shared.setActive(keepOn) }
            .onDisappear { PlayerScreenAwakeCenter.shared.setActive(false) }
            .onChange(of: keepOn) { value in
                PlayerScreenAwakeCenter.shared.setActive(value)
            }
            .onChange(of: scenePhase) { phase in
                // 从后台回来时系统会把 idleTimer 复位，回来要重新打开
                if phase == .active, keepOn {
                    PlayerScreenAwakeCenter.shared.setActive(true)
                    PlayerScreenAwakeCenter.shared.refresh()
                }
            }
    }
}