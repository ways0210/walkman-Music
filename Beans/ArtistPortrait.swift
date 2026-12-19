import SwiftUI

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

/// 按歌手名找一张人像：优先用歌手主页已经缓存好的头像，其次按音源搜索，最后用网易云兜底。
/// 解析出来的链接会写进 UserDefaults，换歌再回来不用重新搜。
final class ArtistPortraitStore {
    static let shared = ArtistPortraitStore()

    private let mapKey = "beans.artistPortraitMap.v1"
    private var map: [String: String]
    private var inFlight: [String: Task<URL?, Never>] = [:]

    private init() {
        map = (UserDefaults.standard.dictionary(forKey: mapKey) as? [String: String]) ?? [:]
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

    /// 同步可用的链接（只查本地缓存，不发请求），用于首帧立即出图。
    func cachedURL(name: String, source: SongSource) -> URL? {
        if let raw = map[cacheKey(name, source)], let url = URL(string: raw) {
            return url
        }
        let identity = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let entry = ArtistHomeCache.shared.cached(for: "\(source.rawValue):\(identity)"),
           let cover = entry.artist?.coverURL {
            return cover
        }
        return nil
    }

    func resolve(name: String, source: SongSource) async -> URL? {
        if let cached = cachedURL(name: name, source: source) {
            return cached
        }
        let key = cacheKey(name, source)
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task<URL?, Never> { await ArtistPortraitStore.search(name: name, source: source) }
        inFlight[key] = task
        let url = await task.value
        inFlight[key] = nil
        if let url {
            map[key] = url.absoluteString
            UserDefaults.standard.set(map, forKey: mapKey)
        }
        return url
    }

    private static func pick(_ artists: [Artist], name: String) -> URL? {
        let target = normalized(name)
        let matched = artists.first { normalized($0.name) == target }
        return (matched ?? artists.first)?.coverURL
    }

    private static func search(name: String, source: SongSource) async -> URL? {
        var order: [SongSource] = [source]
        if !order.contains(.netease) { order.append(.netease) }
        if !order.contains(.qq) { order.append(.qq) }
        if !order.contains(.kugou) { order.append(.kugou) }

        for candidate in order {
            switch candidate {
            case .netease:
                if let artists = try? await NetEaseAPI.shared.searchArtists(keyword: name, limit: 6),
                   let url = pick(artists, name: name) {
                    return url
                }
            case .qq:
                if let artists = try? await QQMusicAPI.shared.searchArtists(keyword: name, limit: 6),
                   let url = pick(artists, name: name) {
                    return url
                }
            case .kugou:
                if let artists = try? await KugouMusicAPI.shared.searchArtists(keyword: name, limit: 6),
                   let url = pick(artists, name: name) {
                    return url
                }
            default:
                continue
            }
        }
        return nil
    }

    /// 手动指定写真（自定义封面那种场景以后可复用）
    func store(url: URL?, name: String, source: SongSource) {
        guard let url else { return }
        map[cacheKey(name, source)] = url.absoluteString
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
                if let cached = ArtistPortraitStore.shared.cachedURL(name: name, source: source) {
                    url = cached
                    return
                }
                url = await ArtistPortraitStore.shared.resolve(name: name, source: source)
            }
    }
}
