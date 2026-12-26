import Foundation
import Combine
import CoreMotion
import AudioToolbox
import SwiftUI
import UIKit

// MARK: - 摇一摇切歌
//
// 一根横向条同时当开关和灵敏度：关闭 — 低 — 中 — 高。
// 甩动检测只在「开了档位 + 正在播放 + App 在前台 + 不在设置页」时跑，
// 其余时候完全不读加速度，不额外耗电。

enum ShakeGear: Int, CaseIterable, Identifiable {
    case off = 0
    case low = 1
    case medium = 2
    case high = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }

    var hint: String {
        switch self {
        case .off: return "关掉之后摇手机不会切歌"
        case .low: return "得狠狠抡一下才切，拿起手机基本不可能触发"
        case .medium: return "像微信摇一摇那样，得来回甩两下才切"
        case .high: return "三档里最轻，但也要真摇了才切，拿起来不会触发"
        }
    }

    /// 触发一次切歌需要的加速度峰值（单位 g，含 1g 重力）。
    /// 走路、拿起手机的波动一般在 1.5–2.2 之间，真甩手能到 3g 以上。
    /// 三档整体上抬，参考微信摇一摇：不真摇不动。
    var threshold: Double {
        switch self {
        case .off: return .greatestFiniteMagnitude
        case .low: return 4.60
        case .medium: return 3.90
        case .high: return 3.30
        }
    }
}

final class ShakeToSkipStore: ObservableObject {
    static let shared = ShakeToSkipStore()
    private static let gearKey = "beans.shakeSkip.gear"

    @Published var gear: ShakeGear {
        didSet {
            guard gear != oldValue else { return }
            UserDefaults.standard.set(gear.rawValue, forKey: Self.gearKey)
            ShakeSkipMonitor.shared.apply(gear: gear)
        }
    }

    private init() {
        let raw = UserDefaults.standard.object(forKey: Self.gearKey) as? Int ?? 0
        gear = ShakeGear(rawValue: raw) ?? .off
    }
}

extension Notification.Name {
    /// 摇一摇真正甩够了：由根视图接住去切歌
    static let beansShakeToSkip = Notification.Name("beans.shakeToSkip")
}

/// 摇一摇的震动反馈：先用 Taptic Engine 的「重」一下，
/// 再补一个系统振动兜底——老机型、或者系统里关掉「触感反馈」时，
/// Taptic 可能一点反应都没有，两条一起上才保证手里能摸到。
enum ShakeHaptics {
    private static let engine = UIImpactFeedbackGenerator(style: .heavy)

    static func fire() {
        engine.prepare()
        engine.impactOccurred()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }
}

final class ShakeSkipMonitor {
    static let shared = ShakeSkipMonitor()

    private let manager = CMMotionManager()
    private var gear: ShakeGear = .off
    private var isPlaying = false
    private var isForeground = true
    private var settingsVisible = false
    private var armed = true
    private var lastFireAt = Date.distantPast
    /// 最近一小段时间里冲过阈值的次数：拿起手机的冲击只蹦一两下，真甩能连着蹦十几下
    private var hits: [Date] = []
    /// 要连续这么多次超过阈值才算真摇
    private let requiredHits = 3
    /// 超过这么久的记录就丢掉
    private let hitWindow: TimeInterval = 0.45

    /// 两次切歌至少隔这么久，不然一次晃动会连跳好几首
    private let minimumInterval: TimeInterval = 2.0
    /// 加速度回落到这个值以下，才算「这一下甩完了」，可以认下一次
    private let rearmLevel: Double = 1.70

    private init() {}

    var isRunning: Bool { manager.isAccelerometerActive }

    func apply(gear: ShakeGear) {
        self.gear = gear
        refresh()
    }

    func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        refresh()
    }

    func setForeground(_ foreground: Bool) {
        guard foreground != isForeground else { return }
        isForeground = foreground
        refresh()
    }

    /// 在设置页里不响应摇动，免得调档位的时候手一晃就切歌
    func setSettingsVisible(_ visible: Bool) {
        guard visible != settingsVisible else { return }
        settingsVisible = visible
        refresh()
    }

    private func refresh() {
        let shouldRun = gear != .off && isPlaying && isForeground && !settingsVisible
        if shouldRun { start() } else { stop() }
    }

    private func start() {
        guard manager.isAccelerometerAvailable, !manager.isAccelerometerActive else { return }
        armed = true
        manager.accelerometerUpdateInterval = 0.02
        manager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let data else { return }
            self.handle(data.acceleration)
        }
    }

    private func stop() {
        guard manager.isAccelerometerActive else { return }
        manager.stopAccelerometerUpdates()
        armed = true
    }

    private func handle(_ acceleration: CMAcceleration) {
        let magnitude = (acceleration.x * acceleration.x
                         + acceleration.y * acceleration.y
                         + acceleration.z * acceleration.z).squareRoot()
        let now = Date()

        if magnitude < rearmLevel {
            // 回落了，这一下结束，重新计数
            armed = true
            hits.removeAll()
            return
        }
        guard armed, magnitude >= gear.threshold else { return }

        hits.append(now)
        hits.removeAll { now.timeIntervalSince($0) > hitWindow }
        guard hits.count >= requiredHits else { return }
        guard now.timeIntervalSince(lastFireAt) >= minimumInterval else { return }

        armed = false
        hits.removeAll()
        lastFireAt = now
        ShakeHaptics.fire()
        NotificationCenter.default.post(name: .beansShakeToSkip, object: nil)
    }
}
// MARK: - 四档横条

/// 「关闭 — 低 — 中 — 高」：一根条同时当开关和灵敏度。
/// 拖动时高亮跟着手指走，松手才真正落位生效，避免中途划过某档就触发。
struct ShakeGearBar: View {
    @Binding var gear: ShakeGear
    @State private var dragIndex: Int?

    private var count: Int { ShakeGear.allCases.count }

    var body: some View {
        GeometryReader { geo in
            let step = geo.size.width / CGFloat(count)
            let selectedIndex = dragIndex ?? gear.rawValue
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.beansComment.opacity(0.12))
                Capsule()
                    .fill(Color.beansAmber.opacity(dragIndex == nil ? 0.20 : 0.30))
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.beansAmber.opacity(dragIndex == nil ? 0.30 : 0.65), lineWidth: 1)
                    }
                    .frame(width: step)
                    .offset(x: CGFloat(selectedIndex) * step)
                HStack(spacing: 0) {
                    ForEach(ShakeGear.allCases) { item in
                        Text(item.title)
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(item.rawValue == selectedIndex ? Color.beansLabel : Color.beansComment)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                }
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragIndex = index(at: value.location.x, step: step)
                    }
                    .onEnded { value in
                        let target = index(at: value.location.x, step: step)
                        dragIndex = nil
                        guard let next = ShakeGear(rawValue: target), next != gear else { return }
                        BeansHaptics.select()
                        gear = next
                    }
            )
        }
    }

    private func index(at x: CGFloat, step: CGFloat) -> Int {
        guard step > 0 else { return 0 }
        let raw = Int((x / step).rounded(.down))
        return min(count - 1, max(0, raw))
    }
}
