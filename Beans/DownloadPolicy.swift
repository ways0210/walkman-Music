import Foundation
import SwiftUI

/// 下载换源策略的一个环节。顺序可调，关掉的环节会跳过。
enum DownloadPolicyStep: String, CaseIterable, Identifiable, Codable {
    /// 同一个音源，换到别的平台（酷我/咪咕/QQ…）去要这个音质。
    case crossPlatform
    /// 同一个音源、同一个平台，把音质往下调一档。
    case downgradeQuality
    /// 换一个音源（洛雪、星海、全豆要…）去要。
    case crossSource
    /// 实在都没有，就拿刚刚播放的那条地址下载（当前播放音质）。
    case fallbackPlaying
    /// 换平台的同时也换音源，一次放宽到底。
    case crossAll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .crossPlatform: return "跨平台换源"
        case .downgradeQuality: return "降低音质"
        case .crossSource: return "更换音源"
        case .fallbackPlaying: return "保底当前播放音质"
        case .crossAll: return "平台音源一起换"
        }
    }

    var detail: String {
        switch self {
        case .crossPlatform: return "同一个音源，去别的平台找这个音质"
        case .downgradeQuality: return "同平台把音质往下调一档再试"
        case .crossSource: return "换一个音源，要求原音质"
        case .fallbackPlaying: return "前面的都不行，就下当前正在播的那条"
        case .crossAll: return "平台和音源都不限，谁有就用谁"
        }
    }

    var icon: String {
        switch self {
        case .crossPlatform: return "arrow.triangle.swap"
        case .downgradeQuality: return "arrow.down.circle"
        case .crossSource: return "square.stack.3d.up"
        case .fallbackPlaying: return "play.circle"
        case .crossAll: return "globe.asia.australia"
        }
    }

    static var defaultOrder: [DownloadPolicyStep] {
        [.crossPlatform, .downgradeQuality, .crossSource, .crossAll, .fallbackPlaying]
    }
}

/// 一次下载尝试：用哪一档音质 + 平台范围 + 音源范围。
struct DownloadAttempt: Equatable {
    enum PlatformScope: Equatable { case current, all }
    enum SourceScope: Equatable { case currentSource, allSources }

    let quality: DownloadQuality
    let platform: PlatformScope
    let source: SourceScope
    /// true 表示直接复用"最近一次播出来的地址"，不再去解析。
    var usesPlayingFallback: Bool = false

    static func == (lhs: DownloadAttempt, rhs: DownloadAttempt) -> Bool {
        lhs.quality == rhs.quality
            && lhs.platform == rhs.platform
            && lhs.source == rhs.source
            && lhs.usesPlayingFallback == rhs.usesPlayingFallback
    }
}

enum DownloadPolicyPlanner {
    /// 把"用户选的音质 + 设置里排好的策略顺序"展开成一串依次尝试的方案。
    static func attempts(
        requested: DownloadQuality,
        steps: [DownloadPolicyStep]
    ) -> [DownloadAttempt] {
        var result: [DownloadAttempt] = []
        func add(_ attempt: DownloadAttempt) {
            guard !result.contains(attempt) else { return }
            result.append(attempt)
        }

        // 0) 先按用户要的原样来一次：当前音源 + 当前平台。
        add(DownloadAttempt(quality: requested, platform: .current, source: .currentSource))

        var fallbackAdded = false
        for step in steps {
            switch step {
            case .crossPlatform:
                add(DownloadAttempt(quality: requested, platform: .all, source: .currentSource))
            case .downgradeQuality:
                for quality in requested.fallbackChain.dropFirst() {
                    add(DownloadAttempt(quality: quality, platform: .current, source: .currentSource))
                    add(DownloadAttempt(quality: quality, platform: .all, source: .currentSource))
                }
            case .crossSource:
                for quality in requested.fallbackChain {
                    add(DownloadAttempt(quality: quality, platform: .all, source: .allSources))
                }
            case .crossAll:
                add(DownloadAttempt(quality: requested, platform: .all, source: .allSources))
            case .fallbackPlaying:
                if !fallbackAdded {
                    fallbackAdded = true
                    add(DownloadAttempt(
                        quality: requested,
                        platform: .all,
                        source: .allSources,
                        usesPlayingFallback: true
                    ))
                }
            }
        }
        return result
    }
}

/// 保存用户在设置里排好的下载换源顺序。
final class DownloadPolicyStore: ObservableObject {
    static let shared = DownloadPolicyStore()

    private let stepsKey = "beans.downloadPolicySteps.v1"
    private let disabledKey = "beans.downloadPolicyDisabled.v1"

    @Published var steps: [DownloadPolicyStep] {
        didSet { saveSteps() }
    }

    /// 关掉的环节直接跳过，但顺序还留着，方便再打开。
    @Published var disabledSteps: Set<DownloadPolicyStep> {
        didSet {
            UserDefaults.standard.set(disabledSteps.map(\.rawValue), forKey: disabledKey)
        }
    }

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: "beans.downloadPolicySteps.v1") ?? []
        let parsed = saved.compactMap(DownloadPolicyStep.init(rawValue:))
        var merged = parsed
        for step in DownloadPolicyStep.defaultOrder where !merged.contains(step) {
            merged.append(step)
        }
        steps = merged
        let disabled = UserDefaults.standard.stringArray(forKey: "beans.downloadPolicyDisabled.v1") ?? []
        disabledSteps = Set(disabled.compactMap(DownloadPolicyStep.init(rawValue:)))
    }

    private func saveSteps() {
        UserDefaults.standard.set(steps.map(\.rawValue), forKey: stepsKey)
    }

    func isEnabled(_ step: DownloadPolicyStep) -> Bool {
        !disabledSteps.contains(step)
    }

    func setEnabled(_ enabled: Bool, for step: DownloadPolicyStep) {
        if enabled {
            disabledSteps.remove(step)
        } else {
            disabledSteps.insert(step)
        }
    }

    /// 真正生效的顺序：关掉的环节直接剔掉。
    var activeSteps: [DownloadPolicyStep] {
        steps.filter { isEnabled($0) }
    }

    func move(_ step: DownloadPolicyStep, offset: Int) {
        guard let index = steps.firstIndex(of: step) else { return }
        let target = index + offset
        guard steps.indices.contains(target) else { return }
        steps.swapAt(index, target)
    }
}
