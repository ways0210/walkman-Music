import Foundation

/// 记下取到的播放地址：播过的文件下次直接走本地记下的地址，不再重新请求。
/// 微云的地址带有效期，所以只留 6 小时；真过期了播放会失败，
/// 播放器发现失败会把这条清掉、重新要一次地址，用户不会有感觉。
final class NetdiskPlaybackCache {
    static let shared = NetdiskPlaybackCache()

    struct Item {
        let url: URL
        let cookie: String?
        let savedAt: Date
    }

    private struct Stored: Codable {
        var url: String
        var cookie: String?
        var savedAt: Date
    }

    private static let storageKey = "beans.netdisk.playback.addresses"

    private let lock = NSLock()
    private var items: [String: Item] = [:]
    /// 地址记多久由远程配置决定（默认 6 小时）
    private var ttl: TimeInterval { NetdiskConfigStore.shared.snapshot.addressTTL }

    init() {
        load()
    }

    func store(_ url: URL, cookie: String?, for fileID: String) {
        lock.lock()
        if items.count > 3000 { items.removeAll() }
        items[fileID] = Item(url: url, cookie: cookie, savedAt: Date())
        lock.unlock()
        persist()
    }

    func cached(_ fileID: String) -> Item? {
        lock.lock()
        defer { lock.unlock() }
        guard let item = items[fileID] else { return nil }
        guard Date().timeIntervalSince(item.savedAt) < ttl else {
            items.removeValue(forKey: fileID)
            return nil
        }
        return item
    }

    /// 地址失效时清掉这一条，下次会重新向网盘要
    func clear(_ fileID: String) {
        lock.lock()
        items.removeValue(forKey: fileID)
        lock.unlock()
        persist()
    }

    func clearAll() {
        lock.lock()
        items.removeAll()
        lock.unlock()
        persist()
    }

    // MARK: - 存盘

    private func persist() {
        lock.lock()
        let snapshot = items
        lock.unlock()
        let stored = snapshot.mapValues { Stored(url: $0.url.absoluteString, cookie: $0.cookie, savedAt: $0.savedAt) }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let stored = try? JSONDecoder().decode([String: Stored].self, from: data) else { return }
        let now = Date()
        var restored: [String: Item] = [:]
        for (id, item) in stored {
            guard now.timeIntervalSince(item.savedAt) < ttl,
                  let url = URL(string: item.url) else { continue }
            restored[id] = Item(url: url, cookie: item.cookie, savedAt: item.savedAt)
        }
        items = restored
    }
}
