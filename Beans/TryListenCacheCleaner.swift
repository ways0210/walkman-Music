import Foundation

/// 试听缓存清理：只动 Library/Caches 里的临时数据（封面、试听音频、头像等），
/// 不碰 Documents/BeansDownloads 里已经下载好的歌曲，也不动任何设置和登录状态。
enum TryListenCacheCleaner {
    /// 0 = 不自动清理；1/3/7 = 每隔多少天清一次；-1 = 每次打开 App 都清。
    static let autoCleanDefaultsKey = "beans.cache.autoCleanDays"
    static let lastCleanDefaultsKey = "beans.cache.lastCleanAt"

    static var autoCleanDays: Int {
        get {
            if UserDefaults.standard.object(forKey: autoCleanDefaultsKey) == nil { return 7 }
            return UserDefaults.standard.integer(forKey: autoCleanDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: autoCleanDefaultsKey) }
    }

    static var lastCleanAt: Date? {
        UserDefaults.standard.object(forKey: lastCleanDefaultsKey) as? Date
    }

    private static var cachesDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    /// 缓存目录当前占用（字节）。
    static func currentSize() -> Int64 {
        directorySize(at: cachesDirectory)
    }

    static func sizeText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// 清空试听缓存，返回释放掉的字节数。
    /// includingAudioCache：手动点「清理」时连听歌缓存一起清；
    /// 自动清理只清临时文件，听歌缓存交给「缓存上限」自己按大小收。
    @discardableResult
    static func clearAll(includingAudioCache: Bool = true) -> Int64 {
        let before = currentSize()
        URLCache.shared.removeAllCachedResponses()
        BeansImageFileCache.removeAll()
        BeansCoverImageStore.memoryCache.removeAllObjects()
        let manager = FileManager.default
        if let items = try? manager.contentsOfDirectory(
            at: cachesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for item in items {
                try? manager.removeItem(at: item)
            }
        }
        try? manager.createDirectory(at: cachesDirectory, withIntermediateDirectories: true)
        // 播放音频缓存放在 Application Support 里，手动清理时一起清掉
        if includingAudioCache {
            try? manager.removeItem(at: AudioPlaybackCache.directory)
        }
        UserDefaults.standard.set(Date(), forKey: lastCleanDefaultsKey)
        let after = currentSize()
        return max(0, before - after)
    }

    /// App 启动时按用户的自动清理策略决定要不要清。
    static func runAutoCleanIfNeeded() {
        let policy = autoCleanDays
        guard policy != 0 else { return }
        if policy < 0 {
            clearAll(includingAudioCache: false)
            return
        }
        let interval = TimeInterval(policy) * 24 * 60 * 60
        if let last = lastCleanAt, Date().timeIntervalSince(last) < interval { return }
        clearAll(includingAudioCache: false)
    }

    private static func directorySize(at url: URL) -> Int64 {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.fileSize ?? 0)
        }
        return total
    }
}