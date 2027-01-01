import Foundation

/// 网盘文件名的处理：过滤乱码、猜歌手、排序
enum NetdiskNaming {

    /// 连名字都不像东西的（纯符号、纯数字、没有任何文字）直接不收
    static func isGarbage(_ name: String) -> Bool {
        let base = (name as NSString).deletingPathExtension
        let kept = base.filter { $0.isLetter || $0.isNumber }
        guard !kept.isEmpty else { return true }
        // 一个字母都没有（全是数字和符号）
        guard kept.contains(where: { $0.isLetter }) else { return true }
        return false
    }

    /// 去掉扩展名的名字
    static func displayName(_ name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    /// 文件夹名看着像「一堆歌」而不是某个歌手时，不当歌手用
    private static let collectionWords = ["歌曲", "mv", "视频", "音乐", "合集", "精选", "我的", "新建", "分享", "收费"]
    private static let tagWords = ["mv", "dsd", "修复", "高清", "官方", "现场", "演唱会", "live", "4k", "1080p", "hd", "完整版", "字幕", "翻唱"]

    private static func isCollectionFolder(_ name: String) -> Bool {
        let lower = name.lowercased()
        if collectionWords.contains(where: { lower.contains($0) }) { return true }
        // 纯数字/纯符号的文件夹
        let kept = name.filter { $0.isLetter }
        return kept.isEmpty
    }

    private static func looksLikeTag(_ text: String) -> Bool {
        let lower = text.lowercased()
        if tagWords.contains(where: { lower == $0 || lower.contains($0) }) { return true }
        if text.contains(where: { $0.isNumber }) { return true }
        return false
    }

    /// 歌手：优先用文件所在文件夹的名字，取不到再从文件名里猜
    static func artist(fileName: String, folderName: String?) -> String {
        if let folder = folderName?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty,
           !isCollectionFolder(folder) {
            return folder
        }
        return artistFromName(fileName)
    }

    /// 从文件名猜歌手
    static func artistFromName(_ fileName: String) -> String {
        let base = displayName(fileName)
        // 「歌手、歌名」这种最常见，歌手在前
        if let range = base.range(of: "、") {
            let head = String(base[base.startIndex..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty && head.count <= 12 && !looksLikeTag(head) { return head }
        }
        // 「1991_情未了_环球DSD_MV修复_黄凯芹_周慧敏」这种：去掉年份和标签，剩下靠后的两个当歌手
        if base.contains("_") {
            let parts = base.components(separatedBy: "_")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !looksLikeTag($0) }
            let tail = parts.suffix(2).filter { $0.count <= 12 }
            if !tail.isEmpty, tail.count < parts.count {
                return tail.joined(separator: "、")
            }
            return ""
        }
        // 「歌手-歌名」
        if base.contains("-") {
            let parts = base.components(separatedBy: "-")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if let first = parts.first, first.count <= 12, !looksLikeTag(first), parts.count > 1 {
                return first
            }
        }
        return ""
    }

    /// 歌名：把歌手前缀去掉，剩下就是歌名
    static func title(_ fileName: String, artist: String) -> String {
        var base = displayName(fileName)
        guard !artist.isEmpty else { return base }
        for separator in ["、", " - ", "-", "_"] {
            if base.hasPrefix(artist + separator) {
                base = String(base.dropFirst(artist.count + separator.count))
                break
            }
        }
        return base.trimmingCharacters(in: .whitespaces)
    }

    /// 排序：先按给的 key，再按名字。中文按拼音、数字按大小，跟本地播放列表一致
    static func isOrderedBefore(_ lhs: (key: String, name: String), _ rhs: (key: String, name: String)) -> Bool {
        let keyResult = lhs.key.localizedStandardCompare(rhs.key)
        if keyResult != .orderedSame { return keyResult == .orderedAscending }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}
