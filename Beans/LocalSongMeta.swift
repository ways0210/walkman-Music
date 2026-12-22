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

    /// 本地歌曲的歌词缓存 key：用「歌名 + 主歌手 + 时长」而不是文件路径，
    /// 这样同一首歌下载前后、改过文件名都命中同一份，切歌来回也不会错。
    static func lyricKey(name: String, artist: String, duration: Double) -> String {
        let title = DownloadedLibraryIndex.normalize(name)
        let artistKey = DownloadedLibraryIndex.normalize(DownloadedLibraryIndex.primaryArtist(artist))
        let seconds = Int(duration.rounded())
        return "local-song:\(title)|\(artistKey)|\(seconds)"
    }

    static func lyricKey(for song: Song) -> String {
        lyricKey(name: song.name, artist: song.artists, duration: song.duration)
    }

    /// 按歌曲本身取歌词：先看新 key，再兼容旧的文件路径 key（命中就顺手搬到新 key）
    func cachedLyric(for song: Song) -> [LyricLine]? {
        let key = Self.lyricKey(for: song)
        if let cached = LyricsCache.shared.value(for: key) {
            let parsed = LyricParser.parse(
                cached.lyric,
                translationRaw: cached.translation,
                wordRaw: cached.wordTiming,
                wordFormat: cached.wordFormat
            )
            if !parsed.isEmpty { return parsed }
        }
        guard let path = song.localFilePath, !path.isEmpty,
              let legacy = LyricsCache.shared.value(for: "local:\(path)") else { return nil }
        LyricsCache.shared.save(
            lyric: legacy.lyric,
            translation: legacy.translation,
            wordTiming: legacy.wordTiming,
            wordFormat: legacy.wordFormat,
            for: key
        )
        let parsed = LyricParser.parse(
            legacy.lyric,
            translationRaw: legacy.translation,
            wordRaw: legacy.wordTiming,
            wordFormat: legacy.wordFormat
        )
        return parsed.isEmpty ? nil : parsed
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
        if let cached = cachedLyric(for: song) { return cached }
        if let existing = inFlight[path] {
            await existing.value
            return cachedLyric(for: song)
        }
        let task = Task {
            await self.performResolve(
                path: path,
                title: song.name,
                artist: song.artists,
                duration: song.duration
            )
        }
        inFlight[path] = task
        await task.value
        inFlight[path] = nil
        return cachedLyric(for: song)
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

    private func performResolve(path: String, title: String, artist: String, duration: Double) async {
        let keyword = [title, artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return }

        // 每次都按「歌名 + 歌手 + 时长」重新挑一遍：
        // 老版本只按名字匹配，存下来的 id 可能是同名的别的版本（现场、翻唱），
        // 一直复用就会一直错，宁可多一次搜索。
        var songID: Int?
        var cover: URL? = cachedCover(forPath: path).map { $0 }

        if let list = try? await NetEaseAPI.shared.search(keyword: keyword, limit: 12) {
            // 同名不同版本（现场、翻唱、伴奏）光看名字会配错，时长必须参与比对
            if let best = Self.bestMatch(title: title, artist: artist, duration: duration, in: list) {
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
        // 已经有歌词（文件自带、手动搜过、之前解析过）就不再拿平台的覆盖
        let key = Self.lyricKey(name: title, artist: artist, duration: duration)
        if LyricsCache.shared.value(for: key) != nil { return }
        if let result = try? await NetEaseAPI.shared.lyricWithTranslation(id: songID),
           let raw = result.lrc, !raw.isEmpty {
            LyricsCache.shared.save(
                lyric: raw,
                translation: result.tlyric,
                wordTiming: result.yrc,
                wordFormat: result.yrc == nil ? nil : LyricWordFormat.neteaseYRC,
                for: key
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

    private static func bestMatch(title: String, artist: String, duration: Double, in list: [Song]) -> Song? {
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
            // 时长是压过同名翻唱最靠谱的一条：差 2 秒内几乎就是同一版，
            // 差 15 秒以上基本可以判定不是这首歌
            var durationScore = 0
            if duration > 1, candidate.duration > 1 {
                let diff = abs(candidate.duration - duration)
                if diff <= 2 { durationScore = 45 }
                else if diff <= 5 { durationScore = 20 }
                else if diff > 15 { durationScore = -70 }
            }
            let score = titleScore + artistScore + durationScore
            if best == nil || score > best!.1 {
                best = (candidate, score)
            }
        }
        return best?.0
    }
}