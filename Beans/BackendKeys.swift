import Foundation

/// 后端相关的存储键。
/// 这些键原来和上报模块放在一起，上报模块已经删掉，但下载解锁、
/// 专属 ID 这些都是本地设置项、还在用，所以单独留在这里。
/// 键名一个字都不改，老版本存下的值能直接读到。
enum BeansBackendSettings {
    static let downloadUnlockKey = "beans.downloadFeatureUnlocked"
    static let downloadGlobalUnlockKey = "beans.downloadGlobalFeatureEnabled"
    static let blockedKey = "beans.backend.userBlocked"
    static let exclusiveIDKey = "beans.backend.exclusiveID"
    static let exclusiveIDBadgeStyleKey = "beans.backend.exclusiveIDBadgeStyle"
    static let publicIDRevisionKey = "beans.backend.publicIDRevision"
}

/// 专属 ID 徽章的样式
enum BeansExclusiveIDBadgeStyle: String, CaseIterable, Codable {
    case blackPurpleGold = "black_purple_gold"
    case classicGold = "classic_gold"

    var displayName: String {
        switch self {
        case .blackPurpleGold: return "黑紫金"
        case .classicGold: return "经典金色"
        }
    }
}