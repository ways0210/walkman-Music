import Foundation

struct KugouMVItem {
    let hash: String
    let title: String
    let singer: String
    let duration: Int
    let cover: String?
}

/// 酷狗 MV：网页版播放器给的是标准 mp4 直链，播放器能直接播，不用像 QQ 那样做代理。
/// 地址同样只存文本，不占空间，过期了重新取一次。
final class KugouMVService {
    static let shared = KugouMVService()

    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private var idCache: [String: Int] = [:]
    private var playCache: [String: (url: URL, time: Date)] = [:]
    private let lock = NSLock()

    // 官方库里标题本来就干净（歌手 + 歌名），只挡掉明确不是原唱的翻唱版
    private static let blockWords = ["翻唱"]

    // MARK: 搜索

    func search(keyword: String, limit: Int = 12) async -> [KugouMVItem] {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        guard var components = URLComponents(string: "https://mobiles.kugou.com/api/v3/search/mv") else { return [] }
        components.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "keyword", value: text),
            URLQueryItem(name: "page", value: "1"),
            URLQueryItem(name: "pagesize", value: String(max(limit, 1)))
        ]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let payload = object["data"] as? [String: Any],
              let list = payload["info"] as? [[String: Any]] else {
            BeansLogger.shared.log("酷狗 MV 搜索没返回：\(text)", level: .warn)
            return []
        }

        var result: [KugouMVItem] = []
        for raw in list {
            guard let hash = raw["hash"] as? String, !hash.isEmpty else { continue }
            let title = Self.plain(raw["filename"] as? String ?? "")
            guard !title.isEmpty else { continue }
            let lower = title.lowercased()
            if Self.blockWords.contains(where: { lower.contains($0) }) { continue }
            let singer = Self.plain(raw["singername"] as? String ?? "")
            let duration = (raw["duration"] as? Int) ?? Int((raw["duration"] as? Double) ?? 0)
            result.append(
                KugouMVItem(
                    hash: hash,
                    title: title,
                    singer: singer,
                    duration: duration,
                    cover: Self.cover(raw["imgurl"] as? String)
                )
            )
            if result.count >= limit { break }
        }
        return result
    }

    // MARK: 取 MV 编号

    func mvId(hash: String) async -> Int? {
        guard !hash.isEmpty else { return nil }
        lock.lock()
        let hit = idCache[hash]
        lock.unlock()
        if let hit { return hit }

        guard let url = URL(string: "https://m.kugou.com/app/i/mv.php?cmd=100&hash=\(hash)&ismp3=0") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let value = (object["id"] as? Int) ?? Int((object["id"] as? String) ?? "")
        guard let value, value > 0 else { return nil }
        lock.lock()
        if idCache.count > 200 { idCache.removeAll() }
        idCache[hash] = value
        lock.unlock()
        return value
    }

    // MARK: 取播放地址

    func playURL(hash: String, refresh: Bool = false) async -> URL? {
        guard !hash.isEmpty else { return nil }
        if !refresh {
            lock.lock()
            let hit = playCache[hash]
            lock.unlock()
            if let hit, Date().timeIntervalSince(hit.time) < 6 * 3600 { return hit.url }
            if let stored = storedURL(hash: hash) { return stored }
        }
        guard let id = await mvId(hash: hash),
              let page = URL(string: "https://www.kugou.com/mv/\(id).html") else { return nil }

        let entries = await HiddenWebHarvester.shared.harvest(url: page, waitSeconds: 14) { list in
            Self.pickMP4(from: list) != nil
        }
        guard let found = Self.pickMP4(from: entries) else {
            BeansLogger.shared.log("酷狗 MV 取址 \(hash.prefix(8))：线索 \(entries.count) 条，没取到", level: .warn)
            return nil
        }
        BeansLogger.shared.log("酷狗 MV 取址 \(hash.prefix(8))：拿到 \(found.absoluteString.prefix(60))", level: .info)

        lock.lock()
        if playCache.count > 12 { playCache.removeAll() }
        playCache[hash] = (found, Date())
        lock.unlock()
        storeURL(hash: hash, url: found)
        return found
    }

    func dropCached(hash: String) {
        lock.lock()
        playCache.removeValue(forKey: hash)
        lock.unlock()
        var store = loadStore()
        guard store.removeValue(forKey: hash) != nil else { return }
        saveStore(store)
    }

    // MARK: 地址存磁盘（只存地址）

    private static let storeMaxAge: TimeInterval = 6 * 3600

    private struct StoredURL: Codable {
        let url: String
        let savedAt: Date
    }

    private var storeFileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("kugou-mv-sources.json")
    }

    private func loadStore() -> [String: StoredURL] {
        guard let url = storeFileURL, let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: StoredURL].self, from: data)) ?? [:]
    }

    private func saveStore(_ store: [String: StoredURL]) {
        guard let url = storeFileURL, let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func storeURL(hash: String, url: URL) {
        var store = loadStore()
        let now = Date()
        store = store.filter { now.timeIntervalSince($0.value.savedAt) < Self.storeMaxAge * 3 }
        store[hash] = StoredURL(url: url.absoluteString, savedAt: now)
        if store.count > 80 {
            let keep = store.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(80)
            store = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        saveStore(store)
    }

    private func storedURL(hash: String) -> URL? {
        guard let item = loadStore()[hash],
              Date().timeIntervalSince(item.savedAt) < Self.storeMaxAge,
              let url = URL(string: item.url) else { return nil }
        return url
    }

    // MARK: 从网页线索里挑 mp4

    static func pickMP4(from entries: [NetEntry]) -> URL? {
        var candidates: [String] = []
        for entry in entries {
            if entry.url.hasPrefix("MEDIA:") {
                candidates.append(String(entry.url.dropFirst(6)))
            } else if entry.url.lowercased().contains(".mp4") {
                candidates.append(entry.url)
            }
            if !entry.body.isEmpty {
                candidates.append(contentsOf: mp4URLs(in: entry.body))
            }
        }
        var seen = Set<String>()
        for raw in candidates {
            let text = raw
                .replacingOccurrences(of: "\\/", with: "/")
                .replacingOccurrences(of: "&amp;", with: "&")
            let lower = text.lowercased()
            guard lower.contains(".mp4"), !lower.hasPrefix("blob:"), seen.insert(text).inserted else { continue }
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            return url
        }
        return nil
    }

    private static func mp4URLs(in text: String) -> [String] {
        let pattern = #"https?://[^"'\s<>\\]+?\.mp4[^"'\s<>\\]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    // MARK: 小工具

    private static func plain(_ text: String) -> String {
        var value = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: "&nbsp;", with: " ")
        value = value.replacingOccurrences(of: "&amp;", with: "&")
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cover(_ text: String?) -> String? {
        guard var value = text, !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: "{size}", with: "480")
        value = value.replacingOccurrences(of: "http://", with: "https://")
        return value
    }
}

/// 听歌时自动找酷狗上同一首的 MV：歌名、歌手都对得上，时长也贴近才算
enum KugouMVMatcher {
    static func score(item: KugouMVItem, song: Song) -> Int? {
        let songKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(song.name))
        let titleKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(item.title))
        guard songKey.count >= 2 else { return nil }
        guard titleKey == songKey || titleKey.contains(songKey) || songKey.contains(titleKey) else { return nil }

        let artistKey = BiliMVMatcher.normalize(BiliMVMatcher.primaryArtist(song.artists))
        let singerKey = BiliMVMatcher.normalize(item.singer)
        guard !artistKey.isEmpty, !singerKey.isEmpty else { return nil }
        guard singerKey.contains(artistKey) || artistKey.contains(singerKey) else { return nil }

        if item.title.lowercased().contains("翻唱") { return nil }

        var value = 40 + 33
        if song.duration > 30, item.duration > 0 {
            let diff = abs(Double(item.duration) - song.duration)
            if diff <= 5 {
                value += 25
            } else if diff <= 15 {
                value += 12
            } else if diff > 60 {
                return nil
            }
        }
        return value
    }

    static func find(song: Song) async -> BiliMV? {
        let artist = BiliMVMatcher.primaryArtist(song.artists)
        guard BiliMVMatcher.normalize(song.name).count >= 2,
              !BiliMVMatcher.normalize(artist).isEmpty else { return nil }
        let items = await KugouMVService.shared.search(keyword: "\(song.name) \(artist)", limit: 8)
        var best: (score: Int, item: KugouMVItem)?
        for item in items {
            guard let value = score(item: item, song: song) else { continue }
            if value > (best?.score ?? 0) { best = (value, item) }
        }
        guard let best, best.score >= 75 else { return nil }
        return BiliMV(
            bvid: "",
            title: best.item.title,
            author: best.item.singer,
            cover: best.item.cover,
            durationSeconds: best.item.duration,
            playCount: 0,
            score: best.score,
            neteaseId: nil,
            platform: "kugou",
            fallbackBvid: nil,
            kugouHash: best.item.hash
        )
    }
}