import Foundation
import Combine

// MARK: - 顶栏临时公告（远程配置驱动）

/// 一条公告。`key` 不写就拿文字当指纹：文字改一个字，就算一条新通知。
struct NoticeItem: Codable, Identifiable, Hashable {
    /// 可选标识，不写就用 text
    var key: String?
    var text: String
    /// info / warn / tip，决定左边小点颜色
    var level: String?
    /// 滚动速度（pt/秒），不写默认 26
    var speed: Double?
    /// 可选：从什么时候开始显示
    var startAt: String?
    /// 可选：过这个时间就不再显示
    var endAt: String?

    var id: String { resolvedKey }

    var resolvedKey: String {
        if let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct NoticeConfig: Codable {
    var version: Int?
    var updatedAt: String?
    /// 总开关，false 就整条不出现
    var enabled: Bool?
    /// 这条横幅显示几分钟，不写默认 10
    var showMinutes: Double?
    /// 条高，不写默认 26
    var height: Double?
    var items: [NoticeItem]?
}

/// 平时完全静默：只有配置里放了「没弹过的内容」才会出现，弹够时间自己收回去。
/// 弹过的文字会记在本地，下次启动不再弹——所以发过的通知会自动作废，不用回头关开关。
/// 地址走 radio-config/notice.json，raw → ghfast → jsDelivr 三通道兜底，拉失败就用上一份缓存。
enum NoticeBannerStore {
    private static let remoteString = "https://raw.githubusercontent.com/ways0210/walkman-Music/beandev/opt/radio-config/notice.json"
    private static let cacheKey = "beans.notice.v1"
    private static let seenKey = "beans.notice.seen.v1"
    /// 已弹记录最多留这么多条，防止无限长
    private static let seenLimit = 40

    private static var didFetch = false
    private static var cachedConfig: NoticeConfig? = loadCache()

    // MARK: 对外

    static var config: NoticeConfig? { cachedConfig }

    /// 一次启动只拉一次，拉失败保持上一份，绝不影响使用
    @discardableResult
    static func refreshIfNeeded() async -> NoticeConfig? {
        if didFetch { return cachedConfig }
        didFetch = true
        if let remote = await fetch() {
            cachedConfig = remote
            saveCache(remote)
        }
        return cachedConfig
    }

    /// 当前该弹的那一条；没有就返回 nil
    static func activeItem(from config: NoticeConfig?, now: Date = Date()) -> NoticeItem? {
        guard let config, config.enabled != false,
              let items = config.items, !items.isEmpty
        else { return nil }

        let seen = seenKeys()
        for item in items {
            let key = item.resolvedKey
            guard !key.isEmpty, !seen.contains(key) else { continue }
            guard inWindow(item, now: now) else { continue }
            return item
        }
        return nil
    }

    /// 显示时长（分钟），兜在 1...60
    static func showMinutes(for config: NoticeConfig?) -> Double {
        let raw = config?.showMinutes ?? 10
        return min(max(raw, 1), 60)
    }

    /// 条高，兜在 22...44
    static func bannerHeight(for config: NoticeConfig?) -> CGFloat {
        let raw = CGFloat(config?.height ?? 26)
        return min(max(raw, 22), 44)
    }

    static func markSeen(_ key: String) {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var list = storedSeen()
        guard !list.contains(clean) else { return }
        list.append(clean)
        if list.count > seenLimit { list = Array(list.suffix(seenLimit)) }
        UserDefaults.standard.set(list, forKey: seenKey)
    }

    static func seenKeys() -> Set<String> {
        Set(storedSeen())
    }

    // MARK: 拉取

    private static func candidateURLs() -> [URL] {
        var list: [URL] = []
        // 先直连 raw：改完配置最快能看到
        if let direct = URL(string: remoteString) { list.append(direct) }
        // 加速镜像
        if let mirror = URL(string: "https://ghfast.top/" + remoteString) { list.append(mirror) }
        // jsDelivr 国内最通，但对分支有缓存，放最后
        if let cdn = URL(string: "https://cdn.jsdelivr.net/gh/ways0210/walkman-Music@beandev/opt/radio-config/notice.json") {
            list.append(cdn)
        }
        return list
    }

    private static func fetch() async -> NoticeConfig? {
        for url in candidateURLs() {
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let config = try? JSONDecoder().decode(NoticeConfig.self, from: data)
            else { continue }
            return config
        }
        return nil
    }

    // MARK: 缓存与时间

    private static func loadCache() -> NoticeConfig? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        return try? JSONDecoder().decode(NoticeConfig.self, from: data)
    }

    private static func saveCache(_ config: NoticeConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey)
    }

    private static func storedSeen() -> [String] {
        (UserDefaults.standard.array(forKey: seenKey) as? [String]) ?? []
    }

    private static func inWindow(_ item: NoticeItem, now: Date) -> Bool {
        if let start = parseDate(item.startAt), now < start { return false }
        if let end = parseDate(item.endAt), now > end { return false }
        return true
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        day.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return day.date(from: text)
    }
}
