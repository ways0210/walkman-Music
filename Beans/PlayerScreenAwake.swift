import SwiftUI
import UIKit

/// 播放页屏幕常亮：只在播放页出现时生效，搜索、歌单这些页面不受影响。
enum PlayerScreenAwake {
    static let storageKey = "beans.player.keepScreenOn"
}

final class PlayerScreenAwakeCenter {
    static let shared = PlayerScreenAwakeCenter()

    private var holders = 0
    private let lock = NSLock()

    private func apply(_ disabled: Bool) {
        DispatchQueue.main.async {
            guard UIApplication.shared.isIdleTimerDisabled != disabled else { return }
            UIApplication.shared.isIdleTimerDisabled = disabled
        }
    }

    func begin() {
        lock.lock()
        holders += 1
        let active = holders > 0
        lock.unlock()
        if active { apply(true) }
    }

    func end() {
        lock.lock()
        holders = max(0, holders - 1)
        let active = holders > 0
        lock.unlock()
        if !active { apply(false) }
    }
}

/// 挂在播放页最外层即可，所有播放器风格通用。
struct PlayerScreenAwakeModifier: ViewModifier {
    @AppStorage(PlayerScreenAwake.storageKey) private var keepOn = true
    @State private var holding = false

    func body(content: Content) -> some View {
        content
            .onAppear { sync(keepOn) }
            .onDisappear { release() }
            .onChange(of: keepOn) { value in sync(value) }
    }

    private func sync(_ enabled: Bool) {
        if enabled, !holding {
            holding = true
            PlayerScreenAwakeCenter.shared.begin()
        } else if !enabled, holding {
            holding = false
            PlayerScreenAwakeCenter.shared.end()
        }
    }

    private func release() {
        guard holding else { return }
        holding = false
        PlayerScreenAwakeCenter.shared.end()
    }
}