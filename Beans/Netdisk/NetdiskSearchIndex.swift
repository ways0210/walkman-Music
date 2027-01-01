import Foundation
import Combine

/// 网盘索引：把本地已经同步下来的所有分享文件合成一张表，给主搜索用。
/// 只在内存里缓存一分钟，分享列表一变就重算。
@MainActor
final class NetdiskSearchIndex {
    static let shared = NetdiskSearchIndex()

    private var cache: [NetdiskFile] = []
    private var builtAt = Date.distantPast
    private var cachedShareCount = -1

    func invalidate() {
        cache = []
        builtAt = .distantPast
        cachedShareCount = -1
    }

    var count: Int { all().count }

    func all() -> [NetdiskFile] {
        let shares = WeiyunShareStore.shared.shares
        if !cache.isEmpty,
           shares.count == cachedShareCount,
           Date().timeIntervalSince(builtAt) < 60 {
            return cache
        }
        var list: [NetdiskFile] = []
        var seen = Set<String>()
        // 网盘里同一个文件常被多条分享重复收录：名字完全一样、大小也一样的只留一个。
        // 大小为 0 的不参与这条判断（接口偶尔不给大小，硬合并会误伤不同的文件）。
        var seenContent = Set<String>()
        for share in shares {
            for item in WeiyunShareStore.shared.cachedFiles(share.key) {
                let file = item.netdiskFile
                guard file.isPlayable, !seen.contains(file.id) else { continue }
                if NetdiskConfigStore.shared.snapshot.dropBadNames, NetdiskNaming.isGarbage(file.name) { continue }
                if file.size > 0 {
                    let contentKey = "\(file.name.lowercased())#\(file.size)"
                    if !seenContent.insert(contentKey).inserted { continue }
                }
                seen.insert(file.id)
                list.append(file)
            }
        }
        cache = list
        cachedShareCount = shares.count
        builtAt = Date()
        return list
    }

    /// 按歌名 / 歌手 / 文件名找，返回最多 limit 条
    func search(_ keyword: String, limit: Int = 6) -> [NetdiskFile] {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return [] }
        let hits = all().filter { file in
            let name = NetdiskNaming.displayName(file.name)
            let artist = NetdiskNaming.artist(fileName: file.name, folderName: nil)
            return name.localizedCaseInsensitiveContains(key) || artist.localizedCaseInsensitiveContains(key)
        }
        return Array(hits.prefix(limit))
    }
}
