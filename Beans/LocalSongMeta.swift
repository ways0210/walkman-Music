import AVFoundation
import Foundation

// MARK: - 本地歌曲的封面 / 歌词补齐

/// 本地文件本身没有封面和歌词，就按「歌名 + 歌手」去网易云找一份对得上的，
/// 找到后封面地址和歌词都缓存起来：联网时补齐，断网时用之前缓存的，没缓存就不显示。
final class LocalSongMetaStore: ObservableObject {
    static let shared = LocalSongMetaStore()

    /// 封面解析完通知界面刷新
    @Published private(set) var revision = 0

    private let coverKey = "beans.localSongCovers.v1"
    private let matchKey = "beans.localSongMatches.v1"
    private var covers: [String: String]
    private var matches: [String: Int]
    private var inFlight: [String: Task<Void, Never>] = [:]

    private init() {
        covers = (UserDefaults.standard.dictionary(forKey: coverKey) as? [String: String]) ?? [:]
        matches = (UserDefaults.standard.dictionary(forKey: matchKey) as? [String: Int]) ?? [:]
    }

    // MARK: - 已缓存内容

    func cachedCover(forPath path: String) -> URL? {
        guard let raw = covers[path] else { return nil }
        return URL(string: raw)
    }

    func cachedLyric(forPath path: String) -> [LyricLine]? {
        guard let cached = LyricsCache.shared.value(for: "local:\(path)") else { return nil }
        let parsed = LyricParser.parse(
            cached.lyric,
            translationRaw: cached.translation,
            wordRaw: cached.wordTiming,
            wordFormat: cached.wordFormat
        )
        return parsed.isEmpty ? nil : parsed
    }

    // MARK: - 解析

    /// 给本地歌曲补封面和歌词；已经有缓存就只返回缓存，不重复联网。
    @discardableResult
    func resolve(song: Song) async -> [LyricLine]? {
        guard let path = song.localFilePath else { return nil }
        if let cached = cachedLyric(forPath: path) { return cached }
        if let existing = inFlight[path] {
            await existing.value
            return cachedLyric(forPath: path)
        }
        let task = Task { await self.performResolve(path: path, title: song.name, artist: song.artists) }
        inFlight[path] = task
        await task.value
        inFlight[path] = nil
        return cachedLyric(forPath: path)
    }

    /// 音频文件里自带的歌词（MP3 的 USLT、M4A 的 ©lyr 等），本地歌曲优先用它
    static func embeddedLyric(atPath path: String) async -> String? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let asset = AVURLAsset(url: url)
        if let items = try? await asset.load(.metadata) {
            if let found = await lyricText(in: items) { return found }
        }
        if let tracks = try? await asset.loadTracks(withMediaType: .audio) {
            for track in tracks {
                if let items = try? await track.load(.metadata), let found = await lyricText(in: items) {
                    return found
                }
            }
        }
        return nil
    }

    private static func lyricText(in items: [AVMetadataItem]) async -> String? {
        for item in items {
            let identifier = item.identifier
            let isLyric = identifier == .id3MetadataUnsynchronizedLyric
                || identifier == .iTunesMetadataLyrics
            guard isLyric else { continue }
            guard let value = try? await item.load(.stringValue) else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private func performResolve(path: String, title: String, artist: String) async {
        let keyword = [title, artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return }

        // 命中过的网易云歌曲 id 直接复用，省一次搜索
        var songID = matches[path]
        var cover: URL? = cachedCover(forPath: path).map { $0 }

        if songID == nil, let list = try? await NetEaseAPI.shared.search(keyword: keyword, limit: 12) {
            if let best = Self.bestMatch(title: title, artist: artist, in: list) {
                songID = best.id
                matches[path] = best.id
                UserDefaults.standard.set(matches, forKey: matchKey)
                if let pic = best.coverURL {
                    cover = ArtistPortraitStore.hd(pic) ?? pic
                }
            }
        }

        if let cover {
            covers[path] = cover.absoluteString
            UserDefaults.standard.set(covers, forKey: coverKey)
            await MainActor.run { self.revision += 1 }
        }

        guard let songID else { return }
        // 文件自带歌词（或之前手动搜过并记住的）」就不再拿平台的覆盖
        if cachedLyric(forPath: path) != nil { return }
        if let result = try? await NetEaseAPI.shared.lyricWithTranslation(id: songID),
           let raw = result.lrc, !raw.isEmpty {
            LyricsCache.shared.save(
                lyric: raw,
                translation: result.tlyric,
                wordTiming: result.yrc,
                wordFormat: result.yrc == nil ? nil : LyricWordFormat.neteaseYRC,
                for: "local:\(path)"
            )
        }
    }

    // MARK: - 匹配

    private static func normalized(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: "（", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "）", with: "")
            .lowercased()
    }

    private static func bestMatch(title: String, artist: String, in list: [Song]) -> Song? {
        let targetTitle = normalized(title)
        let targetArtist = normalized(artist)
        var best: (Song, Int)?
        for candidate in list {
            let candidateTitle = normalized(candidate.name)
            guard !candidateTitle.isEmpty else { continue }
            let titleScore: Int
            if candidateTitle == targetTitle {
                titleScore = 100
            } else if candidateTitle.contains(targetTitle) || targetTitle.contains(candidateTitle) {
                titleScore = 40
            } else {
                continue
            }
            let candidateArtists = candidate.artists
                .components(separatedBy: ["/", "&", "、", ",", "，", ";", "；"])
                .map(normalized)
                .filter { !$0.isEmpty }
            let artistScore = (!targetArtist.isEmpty && candidateArtists.contains { $0.contains(targetArtist) || targetArtist.contains($0) }) ? 60 : 0
            let score = titleScore + artistScore
            if best == nil || score > best!.1 {
                best = (candidate, score)
            }
        }
        return best?.0
    }
}