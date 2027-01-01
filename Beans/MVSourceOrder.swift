import Foundation
import Combine

/// 歌曲视频（MV）的来源。顺序就是优先级：排在前面、并且开着的那个先上。
enum MVSourceKind: String, CaseIterable, Identifiable, Codable {
    case kugou
    case bilibili
    case qq
    case netease
    case netdisk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .kugou: return "酷狗"
        case .bilibili: return "B 站"
        case .qq: return "QQ 音乐"
        case .netease: return "网易云"
        case .netdisk: return "网盘"
        }
    }

    var detail: String {
        switch self {
        case .kugou: return "官方片源，标准 mp4，基本都能播"
        case .bilibili: return "覆盖最全，搬运的居多"
        case .qq: return "官方片源，有时取不到地址"
        case .netease: return "官方 MV 库，匹配最准"
        case .netdisk: return "你自己网盘里的视频"
        }
    }

    /// 默认顺序：跟以前实测出来的效果一致
    static var defaultOrder: [MVSourceKind] { [.kugou, .bilibili, .qq, .netease, .netdisk] }
}

/// 视频来源的排序和开关，存在本机，改完立刻生效（包括正在匹配的那首）
@MainActor
final class VideoSourceOrderStore: ObservableObject {
    static let shared = VideoSourceOrderStore()

    private static let orderKey = "beans.mv.sourceOrder"
    private static let disabledKey = "beans.mv.sourceDisabled"

    @Published private(set) var order: [MVSourceKind] = MVSourceKind.defaultOrder
    @Published private(set) var disabled: Set<MVSourceKind> = []

    private init() {
        load()
    }

    /// 实际去问的那些，按顺序，只留开着的
    var enabledOrder: [MVSourceKind] {
        order.filter { !disabled.contains($0) }
    }

    func isEnabled(_ kind: MVSourceKind) -> Bool {
        !disabled.contains(kind)
    }

    func setEnabled(_ kind: MVSourceKind, _ enabled: Bool) {
        if enabled {
            disabled.remove(kind)
        } else {
            // 至少留一个能用的，全关掉就搜不到视频了
            guard enabledOrder.count > 1 else {
                ToastCenter.shared.show("至少留一个来源")
                return
            }
            disabled.insert(kind)
        }
        persist()
    }

    func move(from source: IndexSet, to destination: Int) {
        order.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    func moveUp(_ kind: MVSourceKind) {
        guard let index = order.firstIndex(of: kind), index > 0 else { return }
        order.swapAt(index, index - 1)
        persist()
    }

    func moveDown(_ kind: MVSourceKind) {
        guard let index = order.firstIndex(of: kind), index < order.count - 1 else { return }
        order.swapAt(index, index + 1)
        persist()
    }

    /// 排序/开关变了，之前匹配出来的结果要作废，不然还是老来源
    private func persist() {
        UserDefaults.standard.set(order.map(\.rawValue), forKey: Self.orderKey)
        UserDefaults.standard.set(disabled.map(\.rawValue), forKey: Self.disabledKey)
        MVEntryCenter.shared.clearMatch()
    }

    /// 远程配置给的默认顺序/默认关掉的来源：只在用户从没动过时套用，套用后不写盘，
    /// 所以远程改了下次冷启动还能跟着变；用户自己排过的一律以本地为准。
    func applyRemoteDefaultsIfNeeded() {
        if UserDefaults.standard.array(forKey: Self.orderKey) == nil {
            let remote = MVSourceConfig.shared.value("order.default")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .compactMap(MVSourceKind.init(rawValue:))
            if !remote.isEmpty {
                var merged = remote
                for kind in MVSourceKind.defaultOrder where !merged.contains(kind) { merged.append(kind) }
                order = merged
            }
        }
        if UserDefaults.standard.array(forKey: Self.disabledKey) == nil {
            let off = MVSourceConfig.shared.value("disabled.default")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .compactMap(MVSourceKind.init(rawValue:))
            disabled = Set(off)
        }
    }

    private func load() {
        let stored = (UserDefaults.standard.array(forKey: Self.orderKey) as? [String] ?? [])
            .compactMap(MVSourceKind.init(rawValue:))
        var seen = Set<MVSourceKind>()
        var merged: [MVSourceKind] = []
        for kind in stored where !seen.contains(kind) {
            seen.insert(kind)
            merged.append(kind)
        }
        // 以后加了新来源，自动补在最后
        for kind in MVSourceKind.defaultOrder where !seen.contains(kind) {
            merged.append(kind)
        }
        order = merged
        let off = (UserDefaults.standard.array(forKey: Self.disabledKey) as? [String] ?? [])
            .compactMap(MVSourceKind.init(rawValue:))
        disabled = Set(off)
    }
}
