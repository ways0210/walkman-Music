import SwiftUI
import ImageIO
import Vision
import UIKit

/// 播放页背景：专辑封面（原来的模糊封面渐变）或歌手写真（整屏人像）
enum PlayerBackdropMode: String, CaseIterable, Identifiable {
    case cover
    case artist

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cover: return "专辑封面"
        case .artist: return "歌手写真"
        }
    }

    var menuTitle: String {
        switch self {
        case .cover: return "背景：专辑封面"
        case .artist: return "背景：歌手写真"
        }
    }

    var icon: String {
        switch self {
        case .cover: return "square.stack.fill"
        case .artist: return "person.crop.rectangle.fill"
        }
    }
}

enum PlayerBackdropSettings {
    static let key = "beans.playerBackdropMode"

    static var mode: PlayerBackdropMode {
        get { PlayerBackdropMode(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .cover }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    static func set(_ mode: PlayerBackdropMode) {
        self.mode = mode
    }
}

/// 按歌手名找写真：先走必应图搜抓一批 900px 以上的真人图（本地人脸检测筛掉合影、
/// 海报和没人的图），凑不够再退回网易云 / QQ / 酷狗的官方歌手图。
/// 同一歌手能拿到多张就轮流用，每次进播放页重新摇一张；解析结果写进 UserDefaults，
/// 换歌回来不用重搜。
final class ArtistPortraitStore {
    static let shared = ArtistPortraitStore()

    private let mapKey = "beans.artistPortraitList.v2"
    private let legacyKey = "beans.artistPortraitMap.v1"
    private let pinKey = "beans.artistPortraitPins.v1"
    /// 本地照片 + 手动选中的网络图混在一起用的池子（点「应用」才写进来），key 用归一化歌手名
    private let mixKey = "beans.artistPortraitMix.v1"
    private var map: [String: [String]]
    private var mixMap: [String: [String]]
    /// 手动搜索并选定的写真：key 同 map，值是固定那张，轮换时优先用它
    private var pins: [String: String]
    private var inFlight: [String: Task<[URL], Never>] = [:]
    /// 写真池的内存缓存（键里带相册 revision，删/加图会自动失效）
    private var poolMemo: [String: [URL]] = [:]

    private init() {
        if let stored = UserDefaults.standard.dictionary(forKey: mapKey) as? [String: [String]] {
            map = stored
        } else if let legacy = UserDefaults.standard.dictionary(forKey: legacyKey) as? [String: String] {
            map = legacy.mapValues { [$0] }
        } else {
            map = [:]
        }
        pins = (UserDefaults.standard.dictionary(forKey: pinKey) as? [String: String]) ?? [:]
        mixMap = (UserDefaults.standard.dictionary(forKey: mixKey) as? [String: [String]]) ?? [:]
    }

    // MARK: - 本地 + 网络混用（写真面板的「应用」）

    /// 歌手名归一化：去掉空格、括号内容和后缀，只留主名字
    private static func mixKeyName(_ name: String) -> String {
        var text = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for pair in [("（", "）"), ("(", ")"), ("【", "】"), ("[", "]")] {
            while let start = text.range(of: pair.0), let end = text.range(of: pair.1, range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        return text.replacingOccurrences(of: " ", with: "")
    }

    func hasMixed(name: String) -> Bool {
        !(mixMap[Self.mixKeyName(name)] ?? []).isEmpty
    }

    /// 点「应用」：把本地照片和选中的网络图合成一组，之后这个歌手所有歌都用这一组
    func setMixed(urls: [URL], name: String) {
        guard !urls.isEmpty else { return }
        poolMemo.removeAll()
        mixMap[Self.mixKeyName(name)] = urls.map(\.absoluteString)
        UserDefaults.standard.set(mixMap, forKey: mixKey)
    }

    func clearMixed(name: String) {
        poolMemo.removeAll()
        mixMap.removeValue(forKey: Self.mixKeyName(name))
        UserDefaults.standard.set(mixMap, forKey: mixKey)
    }

    /// 混用池：只返回真的还在本机的文件，图被删了自动忽略
    func mixedURLs(name: String) -> [URL] {
        guard let raws = mixMap[Self.mixKeyName(name)], !raws.isEmpty else { return [] }
        let urls = raws.compactMap { URL(string: $0) }
        let alive = urls.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
        if alive.isEmpty {
            mixMap.removeValue(forKey: Self.mixKeyName(name))
            UserDefaults.standard.set(mixMap, forKey: mixKey)
            return []
        }
        return alive
    }

    /// 手动搜索写真：走和自动流程同一套筛选（900px 以上、一张脸），最多返回 12 张
    func searchPortraits(keyword: String) async -> [URL] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return await Self.bingPortraits(keyword: trimmed, limit: 12, probes: 20)
    }

    /// 官方歌手图（登录过的平台排最前），用来做写真首选
    func officialPortraits(name: String, source: SongSource, limit: Int = 8) async -> [URL] {
        // 这些接口都公开，跟登不登录无关，只按「歌来自哪个平台」排先后
        var order: [SongSource] = []
        for candidate in [source, .netease, .qq, .kugou] where !order.contains(candidate) {
            order.append(candidate)
        }
        var found: [URL] = []
        var seen = Set<String>()
        let queries = Self.nameVariants(name)
        outer: for candidate in order {
            for query in queries {
                var url: URL?
                switch candidate {
                case .netease:
                    if let artists = try? await NetEaseAPI.shared.searchArtists(keyword: query, limit: 6) {
                        url = Self.pick(artists, name: query)
                    }
                case .qq:
                    if let artists = try? await QQMusicAPI.shared.searchArtists(keyword: query, limit: 6) {
                        url = Self.qqOriginal(Self.pick(artists, name: query))
                    }
                case .kugou:
                    if let artists = try? await KugouMusicAPI.shared.searchArtists(keyword: query, limit: 6) {
                        url = Self.pick(artists, name: query)
                    }
                default:
                    break outer
                }
                if let url, seen.insert(url.absoluteString).inserted { found.append(url) }
                if found.count >= limit { break outer }
            }
        }
        return found
    }

    /// 「七叔（叶泽皓）」这类带括号的艺名，官方搜索经常搜不到，去掉括号再来一遍
    private static func nameVariants(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var variants = [trimmed]
        for pair in [("（", "）"), ("(", ")"), ("【", "】"), ("[", "]")] {
            guard let start = trimmed.range(of: pair.0),
                  let end = trimmed.range(of: pair.1, range: start.upperBound..<trimmed.endIndex) else { continue }
            let head = String(trimmed[trimmed.startIndex..<start.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = String(trimmed[end.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let merged = (head + tail).trimmingCharacters(in: .whitespacesAndNewlines)
            for value in [head, merged] where !value.isEmpty && !variants.contains(value) {
                variants.append(value)
            }
        }
        return variants
    }

    /// QQ 的歌手图有原图地址（T001M000），比默认的 300/800 缩略图清楚得多
    private static func qqOriginal(_ url: URL?) -> URL? {
        guard let url else { return nil }
        var text = url.absoluteString
        for tag in ["T001R800x800M000", "T001R500x500M000", "T001R300x300M000", "T001R150x150M000"] {
            text = text.replacingOccurrences(of: tag, with: "T001M000")
        }
        return URL(string: text)
    }

    /// 手动搜索：官方写真优先，官方一张都没有才去必应图搜
    func searchPortraits(keyword: String, source: SongSource) async -> [URL] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let official = await officialPortraits(name: trimmed, source: source, limit: 8)
        if !official.isEmpty { return official }
        return await Self.bingPortraits(keyword: trimmed, limit: 12, probes: 20)
    }

    /// 多张写真设为轮换池（把图下到本机，没网也能用，而且不会自动清除）
    func setRotation(urls: [URL], name: String, source: SongSource) {
        guard !urls.isEmpty else { return }
        let key = cacheKey(name, source)
        pins.removeValue(forKey: key)
        UserDefaults.standard.set(pins, forKey: pinKey)
        map[key] = urls.map(\.absoluteString)
        UserDefaults.standard.set(map, forKey: mapKey)
    }

    /// 把选中的写真下载到沙盒，返回本地文件地址（失败的原样返回远程地址）
    func downloadPortraits(_ urls: [URL], name: String) async -> [URL] {
        guard !urls.isEmpty else { return [] }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ArtistPortraits", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var result: [URL] = []
        for url in urls {
            if url.isFileURL {
                result.append(url)
                continue
            }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("https://cn.bing.com/", forHTTPHeaderField: "Referer")
            if let (data, _) = try? await BeansCoverImageStore.session.data(for: request), !data.isEmpty {
                let fileName = "portrait-" + String(abs(url.absoluteString.hashValue)) + ".jpg"
                let target = folder.appendingPathComponent(fileName)
                if (try? data.write(to: target)) != nil {
                    result.append(target)
                    continue
                }
            }
            result.append(url)
        }
        return result
    }

    /// 下载到沙盒的写真目录
    static var downloadedFolder: URL {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ArtistPortraits", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 已经下载到本机的写真数量
    func downloadedPortraitCount() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.downloadedFolder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.count
    }

    /// 单独清「下载下来的写真」：记录和文件一起清掉，和试听缓存互不影响
    @discardableResult
    func clearDownloadedPortraits() -> Int {
        let folder = Self.downloadedFolder
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where !name.hasPrefix(".") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        map.removeAll()
        pins.removeAll()
        mixMap.removeAll()
        UserDefaults.standard.set(map, forKey: mapKey)
        UserDefaults.standard.set(pins, forKey: pinKey)
        UserDefaults.standard.set(mixMap, forKey: mixKey)
        inFlight.removeAll()
        return names.count
    }

    /// 这个歌手是不是已经手动固定过写真
    func isPinned(name: String, source: SongSource) -> Bool {
        pins[cacheKey(name, source)] != nil
    }

    /// 取消固定，回到自动轮换
    func unpin(name: String, source: SongSource) {
        guard pins.removeValue(forKey: cacheKey(name, source)) != nil else { return }
        UserDefaults.standard.set(pins, forKey: pinKey)
    }

    /// 把用户挑中的写真固定下来
    func pin(url: URL, name: String, source: SongSource) {
        let key = cacheKey(name, source)
        pins[key] = url.absoluteString
        UserDefaults.standard.set(pins, forKey: pinKey)
        map[key] = [url.absoluteString]
        UserDefaults.standard.set(map, forKey: mapKey)
    }

    private func cacheKey(_ name: String, _ source: SongSource) -> String {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(source.rawValue)|\(normalized)"
    }

    private static func normalized(_ value: String) -> String {
        value
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
            .lowercased()
    }

    // MARK: - 清晰度改写

    /// 把各家的小图地址改写成大图：网易云走 param 参数，QQ 走文件名里的尺寸段，
    /// 酷狗 / 咪咕把常见的缩略尺寸段换掉。改不动就原样返回。
    static func hd(_ url: URL?) -> URL? {
        guard let url else { return nil }
        let raw = url.absoluteString
        if raw.contains("126.net") {
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            comps?.query = "param=1080y1080"
            return comps?.url ?? url
        }
        if raw.contains("gtimg.cn") || raw.contains("qq.com") {
            var text = raw
            for small in ["R300x300", "R500x500", "R150x150", "R800x800"] where small != "R800x800" {
                text = text.replacingOccurrences(of: small, with: "R800x800")
            }
            text = text.replacingOccurrences(of: "/300x300/", with: "/800x800/")
            text = text.replacingOccurrences(of: "/500x500/", with: "/800x800/")
            return URL(string: text) ?? url
        }
        if raw.contains("kugou.com") || raw.contains("kgimg") {
            let text = raw
                .replacingOccurrences(of: "_120.", with: "_1200.")
                .replacingOccurrences(of: "_240.", with: "_1200.")
                .replacingOccurrences(of: "_480.", with: "_1200.")
                .replacingOccurrences(of: "/120/", with: "/1200/")
                .replacingOccurrences(of: "/240/", with: "/1200/")
            return URL(string: text) ?? url
        }
        return url
    }

    // MARK: - 缓存读取

    /// 只在本地缓存里找（不发请求），拿到的是这个歌手已经解析过的全部写真。
    func cachedURLs(name: String, source: SongSource) -> [URL] {
        // 列表里每一行都会问一次这天池，不缓存的话滚动时全是磁盘 stat，必然卡
        let memoKey = "\(source.rawValue)|\(name.lowercased())|\(ArtistPhotoLibrary.shared.revision)"
        if let hit = poolMemo[memoKey] { return hit }
        let pool = buildCachedURLs(name: name, source: source)
        if poolMemo.count > 240 { poolMemo.removeAll() }
        poolMemo[memoKey] = pool
        return pool
    }

    private func buildCachedURLs(name: String, source: SongSource) -> [URL] {
        var pool: [URL] = []
        var seen = Set<String>()
        func collect(_ urls: [URL]) {
            for url in urls {
                let id = url.absoluteString
                guard !id.isEmpty, seen.insert(id).inserted else { continue }
                pool.append(url)
            }
        }

        // 自己上传过写真（或手动应用过一组）的歌手：只用自己这些，绝不掺网络图。
        // 以前是本地和网络混成一个池轮换，用户「取消了」也没用，因为网络那几张一直在池子里。
        let ownPhotos = ArtistPhotoLibrary.shared.photos(for: name)
        let ownMixed = mixedURLs(name: name)
        if !ownPhotos.isEmpty || !ownMixed.isEmpty {
            collect(ownMixed)
            collect(ownPhotos)
            return pool
        }

        // 手上没有本地写真：才轮到联网缓存下来的那些
        collect(mixedURLs(name: name))
        collect(ArtistPhotoLibrary.shared.photos(for: name))
        if let pinned = pins[cacheKey(name, source)], let url = URL(string: pinned) {
            collect([url])
        }
        if let raws = map[cacheKey(name, source)] {
            collect(raws.compactMap { URL(string: $0) })
        }
        let identity = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let entry = ArtistHomeCache.shared.cached(for: "\(source.rawValue):\(identity)"),
           let cover = Self.hd(entry.artist?.coverURL) {
            collect([cover])
        }
        return pool
    }

    /// 兼容旧调用：只取第一张。
    func cachedURL(name: String, source: SongSource) -> URL? {
        cachedURLs(name: name, source: source).first
    }

    /// 按 seed 在已解析的写真里挑一张，同一首歌每次挑到的都一样，不同歌会换脸。
    func portraitCached(name: String, source: SongSource, seed: Int) -> URL? {
        let urls = cachedURLs(name: name, source: source)
        guard !urls.isEmpty else { return nil }
        // 首屏优先用本机文件：不用等网络，重进 App 也是马上就有写真
        let local = urls.filter { $0.isFileURL }
        let pool = local.isEmpty ? urls : local
        return pool[abs(seed) % pool.count]
    }

    // MARK: - 联网解析

    func candidates(name: String, source: SongSource) async -> [URL] {
        let cached = cachedURLs(name: name, source: source)
        if !cached.isEmpty { return cached }
        // 自己上传过写真就够了，不再去网上搜——以前这里会照样联网，搜回来还塞进轮换
        if !ArtistPhotoLibrary.shared.photos(for: name).isEmpty { return cached }
        let key = cacheKey(name, source)
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task<[URL], Never> { await ArtistPortraitStore.search(name: name, source: source) }
        inFlight[key] = task
        let urls = await task.value
        inFlight[key] = nil
        if !urls.isEmpty {
            map[key] = urls.map(\.absoluteString)
            UserDefaults.standard.set(map, forKey: mapKey)
        }
        return urls
    }

    func resolve(name: String, source: SongSource) async -> URL? {
        await candidates(name: name, source: source).first
    }

    func portrait(name: String, source: SongSource, seed: Int) async -> URL? {
        if let known = portraitCached(name: name, source: source, seed: seed) { return known }
        let urls = await candidates(name: name, source: source)
        guard !urls.isEmpty else { return nil }
        return urls[abs(seed) % urls.count]
    }

    private static func pick(_ artists: [Artist], name: String) -> URL? {
        let target = normalized(name)
        guard !target.isEmpty else { return nil }
        // 名字对不上就不拿：以前这里会退到"第一个搜索结果"，
        // 搜「S.H.E」返回的第一条经常是别人，写真就变成陌生人了
        let matched = artists.first { normalized($0.name) == target }
            ?? artists.first { candidate in
                let other = normalized(candidate.name)
                guard !other.isEmpty else { return false }
                return other.contains(target) || target.contains(other)
            }
        return Self.hd(matched?.coverURL)
    }

    private static func search(name: String, source: SongSource) async -> [URL] {
        // 官方歌手图优先，登录过的平台排在最前面；官方图不够时再用必应图搜补（保底）。
        var found: [URL] = []
        var seen = Set<String>()

        // 官方歌手图在前：名字是平台给了 id 认过的，不会认错人。
        // 必应的图虽然清楚，但搜歌手名经常返回同名素人、童年照，只能当补充。
        var order: [SongSource] = []
        for candidate in [source, .netease, .qq, .kugou] where !order.contains(candidate) {
            order.append(candidate)
        }

        for candidate in order {
            var url: URL?
            switch candidate {
            case .netease:
                if let artists = try? await NetEaseAPI.shared.searchArtists(keyword: name, limit: 6) {
                    url = pick(artists, name: name)
                }
            case .qq:
                if let artists = try? await QQMusicAPI.shared.searchArtists(keyword: name, limit: 6) {
                    url = pick(artists, name: name)
                }
            case .kugou:
                if let artists = try? await KugouMusicAPI.shared.searchArtists(keyword: name, limit: 6) {
                    url = pick(artists, name: name)
                }
            default:
                continue
            }
            guard let url, seen.insert(url.absoluteString).inserted else { continue }
            found.append(url)
        }

        // 官方图不够热闹时，用必应图补几张（排在后面，轮换也能轮到）
        if found.count < 3 {
            let web = await Self.bingPortraits(keyword: name)
            for url in web where seen.insert(url.absoluteString).inserted {
                found.append(url)
                if found.count >= 6 { break }
            }
        }

        return Array(found.prefix(8))
    }

    // MARK: - 真人高清写真（必应图搜 + 本地人脸筛选）

    private struct PortraitScore {
        var faces: Int
        var bytes: Int

        var rank: Int { faces == 1 ? 0 : (faces >= 2 ? 2 : 1) }
    }

    /// 拿一批高清真人写真：只要 900px 以上、画面里正好一张脸的图。
    private static func bingPortraits(keyword: String, limit: Int = 6, probes: Int = 12) async -> [URL] {
        guard let candidates = await bingCandidates(name: keyword), !candidates.isEmpty else { return [] }

        var scored: [(URL, PortraitScore)] = []
        var index = 0
        while index < candidates.count && scored.count < probes {
            let chunk = Array(candidates[index..<min(index + 4, candidates.count)])
            index += 4
            let results = await withTaskGroup(of: (URL, PortraitScore, Data)?.self) { group -> [(URL, PortraitScore, Data)] in
                for url in chunk {
                    group.addTask { await score(url) }
                }
                var out: [(URL, PortraitScore, Data)] = []
                for await result in group {
                    if let result { out.append(result) }
                }
                return out
            }
            scored.append(contentsOf: results.map { ($0.0, $0.1) })
            // 顺手把下过的字节存进封面缓存，背景显示时不用再下一遍
            for (url, _, data) in results {
                BeansCoverImageStore.persist(data: data, for: url)
            }
        }

        let picked = scored
            .sorted { lhs, rhs in
                if lhs.1.rank != rhs.1.rank { return lhs.1.rank < rhs.1.rank }
                return lhs.1.bytes > rhs.1.bytes
            }
            .prefix(limit)
            .map(\.0)
        return Array(picked)
    }

    /// 向必应图搜要"歌手名 + 写真"的大图链接
    private static func bingCandidates(name: String) async -> [URL]? {
        let query = "\(name) 写真"
        var comps = URLComponents(string: "https://cn.bing.com/images/async")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "first", value: "0"),
            URLQueryItem(name: "count", value: "35"),
            URLQueryItem(name: "mmasync", value: "1"),
            URLQueryItem(name: "qft", value: "+filterui:imagesize-large")
        ]
        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 18)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        if let encoded = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            request.setValue("https://cn.bing.com/images/search?q=\(encoded)", forHTTPHeaderField: "Referer")
        }
        guard let (data, response) = try? await BeansCoverImageStore.session.data(for: request),
              let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              let html = String(data: data, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: "murl&quot;:&quot;(.*?)&quot;") else { return nil }

        var urls: [URL] = []
        var seen = Set<String>()
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range(at: 1), in: html) else { continue }
            let raw = String(html[range])
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&#39;", with: "'")
            guard raw.hasPrefix("http"), let url = URL(string: raw), seen.insert(raw).inserted else { continue }
            urls.append(url)
        }
        return urls
    }

    /// 下下来看一眼：够大、够清楚、里面正好一张脸才留
    private static func score(_ url: URL) async -> (URL, PortraitScore, Data)? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("https://cn.bing.com/", forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await BeansCoverImageStore.session.data(for: request),
              let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              data.count >= 100_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Double,
              let height = props[kCGImagePropertyPixelHeight] as? Double else { return nil }

        let ratio = width / max(height, 1)
        // 写真要竖的：横图塞进竖格只能裁掉两边，人物被切一半，看着就像"横屏照片"。
        // 1.35 以内基本是竖图/近方图，再宽的直接不要
        guard min(width, height) >= 900, ratio > 0.5, ratio < 1.35 else { return nil }
        guard let thumb = downsample(data, maxPixel: 720) else { return nil }
        let faces = faceCount(in: thumb)
        return (url, PortraitScore(faces: faces, bytes: data.count), data)
    }

    private static func downsample(_ data: Data, maxPixel: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func faceCount(in image: CGImage) -> Int {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        return request.results?.count ?? 0
    }

    /// 手动指定写真（自定义封面那种场景以后可复用）
    func store(url: URL?, name: String, source: SongSource) {
        guard let url else { return }
        map[cacheKey(name, source)] = [url.absoluteString]
        UserDefaults.standard.set(map, forKey: mapKey)
    }
}

/// 整屏歌手写真背景：铺满、底部压暗，保证歌词和按钮看得清。
struct ArtistPortraitBackground: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .overlay {
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.20), location: 0.0),
                    .init(color: .black.opacity(0.18), location: 0.42),
                    .init(color: .black.opacity(0.46), location: 0.78),
                    .init(color: .black.opacity(0.62), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if let cached = BeansCoverImageStore.memoryImage(for: url) ?? BeansCoverImageStore.cachedImage(for: url) {
                image = cached
                return
            }
            image = await Self.download(url)
        }
    }

    /// 复用封面那套缓存（内存 + 磁盘），写真不会重复下载。
    private static func download(_ url: URL) async -> UIImage? {
        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad
            let (data, response) = try await BeansCoverImageStore.session.data(for: request)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
                  let image = UIImage(data: data) else { return nil }
            BeansCoverImageStore.persist(data: data, for: url)
            BeansCoverImageStore.memoryCache.setObject(image, forKey: url as NSURL)
            return image
        } catch {
            return nil
        }
    }
}

/// 供 Apple Music / 唱片等独立播放页直接使用的写真背景：
/// 自己读开关、自己按当前歌曲的歌手找图，调用方只需要放在背景最底层。
struct ArtistPortraitBackdropView: View {
    @EnvironmentObject private var player: PlayerManager
    @AppStorage(PlayerBackdropSettings.key) private var modeRaw = PlayerBackdropMode.cover.rawValue
    @State private var url: URL?
    @State private var seed = Int.random(in: 0..<100_000)

    private var mode: PlayerBackdropMode { PlayerBackdropMode(rawValue: modeRaw) ?? .cover }
    private var artistName: String? {
        beansFirstArtistName(player.currentSong?.artists) ?? player.currentSong?.artists
    }
    private var requestKey: String {
        "\(mode.rawValue)|\(artistName ?? "")|\(player.currentSong?.source.rawValue ?? "")"
    }

    var body: some View {
        ArtistPortraitBackground(url: url)
            .task(id: requestKey) {
                guard mode == .artist, let name = artistName else {
                    url = nil
                    return
                }
                let source = player.currentSong?.source ?? .netease
                seed = Int.random(in: 0..<100_000)
                if let cached = ArtistPortraitStore.shared.portraitCached(name: name, source: source, seed: seed) {
                    url = cached
                    return
                }
                url = await ArtistPortraitStore.shared.portrait(name: name, source: source, seed: seed)
            }
    }
}
