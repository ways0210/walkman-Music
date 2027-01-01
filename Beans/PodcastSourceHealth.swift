import Foundation

/// 播客源体检结果（落盘）。
///
/// 目的只有一个：列表里那些「点进去一集都没有」的源，别一直挂在外面让人一个个去猜。
/// 但不能每次进分类都现拉一遍——之前那版就是这么干的，一口气几十路请求，
/// 源站当场限流，看着有列表点进去全空，比混几个空源更糟。
///
/// 所以这里把「探过的结论」记住：探过一次是空，就按空处理，短期内不再重复打；
/// 网络失败不算空（那是「这次没连上」，不是「没内容」），照样显示。
final class PodcastSourceHealth {
    static let shared = PodcastSourceHealth()

    enum State: String, Codable {
        case ok
        /// 拉得到、但一集都没有（源本身空了）
        case empty
        /// 源站不给（返回网页/403，常见于只让 App 自己客户端拉的那种），跟没网不是一回事
        case unavailable
        case failed
    }

    struct Record: Codable {
        var state: State
        var at: TimeInterval
        var episodes: Int
    }

    /// 空源 / 被挡住的源记住多久：7 天内先按空处理，点「刷新」可以立刻复查
    private let emptyTTL: TimeInterval = 7 * 24 * 3600
    /// 网络失败的记录同样有寿命，过一会儿允许再试
    private let failedTTL: TimeInterval = 6 * 3600
    /// 没记录 / 记录超期的源，第一次进分类最多体检这么多条，避免一口气几十路
    /// （并发压在 3，一条大约 0.3~1 秒，20 条十来秒跑完，且列表早就先出来了）
    static let freshCheckLimit = 20

    private let storageKey = "beans.podcast.health.v1"
    private let lock = NSLock()
    private var cache: [String: Record]?

    private func load() -> [String: Record] {
        if let cache { return cache }
        var map: [String: Record] = [:]
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: Record].self, from: data) {
            map = decoded
        }
        cache = map
        return map
    }

    private func save(_ map: [String: Record]) {
        cache = map
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    static func key(for pick: PodcastPick) -> String {
        "\(pick.source ?? "rss")|\(pick.id)"
    }

    func record(for pick: PodcastPick) -> Record? {
        lock.lock(); defer { lock.unlock() }
        return load()[Self.key(for: pick)]
    }

    func mark(_ pick: PodcastPick, state: State, episodes: Int) {
        lock.lock(); defer { lock.unlock() }
        var map = load()
        map[Self.key(for: pick)] = Record(state: state, at: Date().timeIntervalSince1970, episodes: episodes)
        save(map)
    }

    /// 列表里要不要藏起来：只有「确认是空」才藏，网络失败不藏。
    func isHidden(_ pick: PodcastPick) -> Bool {
        guard let rec = record(for: pick) else { return false }
        let age = Date().timeIntervalSince1970 - rec.at
        switch rec.state {
        case .empty:       return age < emptyTTL
        case .unavailable: return age < emptyTTL
        case .failed:      return false
        case .ok:          return false
        }
    }

    /// 还没探过的（或记录过期了），可以放进这一轮的体检队列
    func needsCheck(_ pick: PodcastPick) -> Bool {
        guard let rec = record(for: pick) else { return true }
        let age = Date().timeIntervalSince1970 - rec.at
        switch rec.state {
        case .empty:       return age >= emptyTTL
        case .unavailable: return age >= emptyTTL
        case .failed:      return age >= failedTTL
        case .ok:          return false
        }
    }

    /// 这个源是不是「源站挡了」
    func isUnavailable(_ pick: PodcastPick) -> Bool {
        guard let rec = record(for: pick) else { return false }
        return rec.state == .unavailable
    }

    /// 手动重拉单个源之前，把它那条记录清掉
    func clear(_ pick: PodcastPick) {
        lock.lock(); defer { lock.unlock() }
        var map = load()
        map.removeValue(forKey: Self.key(for: pick))
        save(map)
    }

    func hiddenCount(_ picks: [PodcastPick]) -> Int {
        picks.filter { isHidden($0) }.count
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        save([:])
    }
}

/// 平台源（网易云 / 蜻蜓 / 酷狗）的临时熔断：
/// 接口抽风的时候别每次进分类都去撞一遍，冷却期内直接跳过，省得白等十几秒。
enum PodcastSourceBreaker {
    private static let prefix = "beans.podcast.breaker."
    private static let cooldown: TimeInterval = 3 * 3600

    static func isDown(_ source: String) -> Bool {
        let at = UserDefaults.standard.double(forKey: prefix + source)
        guard at > 0 else { return false }
        return Date().timeIntervalSince1970 - at < cooldown
    }

    static func markDown(_ source: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: prefix + source)
    }

    static func markAlive(_ source: String) {
        UserDefaults.standard.removeObject(forKey: prefix + source)
    }
}
