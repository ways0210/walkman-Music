import QuartzCore
import SwiftUI
import UIKit

/// 全局高刷新率保持器，配合 Info.plist 请求设备支持的最高刷新率。
final class HighRefreshKeeper {
    static let shared = HighRefreshKeeper()

    private var displayLink: CADisplayLink?
    private var wasRunningBeforeTemporaryPause = false
    private var isStarting = false
    /// 当前 display link 实际请求的帧率，用来判断开关变化后要不要重建
    private var activeFrameRate: Float = 0
    private init() {}

    /// 始终按设备支持的最高刷新率创建一个共享 display link。
    /// 应用不再暴露“强制高刷新率”开关，避免旧开关状态导致启动重入或闪退。
    func startIfNeeded() {
        start()
    }

    func attach(to view: UIView) {
        _ = view
        start()
    }

    /// 设置页展开大量控件时暂停刷新率请求，避免额外占用主线程。
    func suspendTemporarily() {
        guard displayLink != nil else { return }
        wasRunningBeforeTemporaryPause = true
        stop()
    }

    func resumeAfterTemporaryPause() {
        guard wasRunningBeforeTemporaryPause else { return }
        wasRunningBeforeTemporaryPause = false
        start()
    }

    private func start() {
        guard displayLink == nil, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = preferredFrameRateRange
        link.add(to: .main, forMode: .common)
        displayLink = link
        activeFrameRate = preferredFrameRate
    }

    /// 高刷新率开关：默认开。不写死在代码里，换到没有高刷的机器、
    /// 或者觉得耗电发热，在「主题与壁纸」里关掉就回 60 帧。
    static let highRefreshKey = "beans.highRefreshRate"

    private var preferredFrameRate: Float {
        let enabled = (UserDefaults.standard.object(forKey: Self.highRefreshKey) as? Bool) ?? true
        return enabled ? 120 : 60
    }

    /// 开关变了就把 display link 重建一次，新的帧率立刻生效。
    /// 只有帧率真的变了才重建：这个方法挂在 updateUIView 上，每次布局都会调。
    func applyFrameRatePreference() {
        let fps = preferredFrameRate
        guard fps != activeFrameRate else {
            start()
            return
        }
        stop()
        start()
    }

    private var preferredFrameRateRange: CAFrameRateRange {
        let fps = preferredFrameRate
        return CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
    }

    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {}
}

struct HighRefreshConfigurator: UIViewRepresentable {
    @Environment(\.beansSettingsPerformanceMode) private var settingsPerformanceMode

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if settingsPerformanceMode || PlaybackRenderGate.shared.isSuppressed {
            HighRefreshKeeper.shared.suspendTemporarily()
        } else {
            HighRefreshKeeper.shared.applyFrameRatePreference()
            HighRefreshKeeper.shared.attach(to: uiView)
        }
    }
}

