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

    /// 本地歌曲的歌词缓存 key。
    /// 老版本用「歌名 + 主歌手 + 时长」，但时长读不到时是 0、歌手也可能为空，
    /// 几首歌算出来的 key 会撞在一起，于是出现「这首歌显示上一首的歌词」。
    /// 现在文件直接用文件名做主键（同目录下唯一，也不怕时长读失败）。
    static func lyricKey(name: String, artist: String, duration: Double) -> String {
        let title = DownloadedLibraryIndex.normalize(name)
        let artistKey = DownloadedLibraryIndex.normalize(DownloadedLibraryIndex.primaryArtist(artist))
        let seconds = Int(duration.rounded())
        return "local-song:\(title)|\(artistKey)|\(seconds)"
    }

    static func lyricKey(for song: Song) -> String {
        if let path = song.localFilePath, !path.isEmpty {
            let file = (path as NSString).lastPathComponent.lowercased()
            if !file.isEmpty { return "local-file:v2:\(file)" }
        }
        return lyricKey(name: song.name, artist: song.artists, duration: song.duration)
    }

    /// 按歌曲本身取歌词：先看新 key，再兼容旧的文件路径 key（命中就顺手搬到新 key）
    func cachedLyric(for song: Song) -> [LyricLine]? {
        // 只认新 key：老 key 里可能躺着别人歌词的错误缓存，宁可从新搜一遍
        let key = Self.lyricKey(for: song)
        guard let cached = LyricsCache.shared.value(for: key, verifyingTitle: song.name) else { return nil }
        let parsed = LyricParser.parse(
            cached.lyric,
            translationRaw: cached.translation,
            wordRaw: cached.wordTiming,
            wordFormat: cached.wordFormat
        )
        return parsed.isEmpty ? nil : parsed
    }

    /// 清掉这首歌的歌词缓存（重新搜之前先清，免得旧的错歌词一直命中）
    func clearLyric(for song: Song) {
        LyricsCache.shared.remove(for: Self.lyricKey(for: song))
        if let path = song.localFilePath, !path.isEmpty {
            LyricsCache.shared.remove(for: "local:\(path)")
        }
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
           let raw = result.lrc, !raw.isEmpty,
           Self.isUsableLyric(raw) {
            LyricsCache.shared.save(
                lyric: raw,
                translation: result.tlyric,
                wordTiming: result.yrc,
                wordFormat: result.yrc == nil ? nil : LyricWordFormat.neteaseYRC,
                title: title,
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

    /// 只有这种歌词才值得存：太短的、纯占位提示的都不要
    static func isUsableLyric(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 30 else { return false }
        let placeholders = ["纯音乐", "暂无歌词", "歌词加载失败", "instrumental", "Instrumental"]
        // 整段只有一句占位提示（不超过 120 个字）就丢掉
        if text.count < 120, placeholders.contains(where: { text.contains($0) }) { return false }
        return true
    }

    private static func bestMatch(title: String, artist: String, duration: Double, in list: [Song]) -> Song? {
        let targetTitle = normalized(title)
        guard !targetTitle.isEmpty else { return nil }
        let targetArtist = normalized(artist)
        var best: (Song, Int)?
        var looseBest: (Song, Int)?

        for candidate in list {
            let candidateTitle = normalized(candidate.name)
            guard !candidateTitle.isEmpty else { continue }

            let titleScore: Int
            if candidateTitle == targetTitle {
                titleScore = 200
            } else if candidateTitle.contains(targetTitle) || targetTitle.contains(candidateTitle) {
                // 只差「Live / 伴奏 / 版」这类尾巴才勉强算同一首，
                // 短名字互相包含（比如「红雨」和「雨」）会配到完全不同的歌，直接不要
                guard min(candidateTitle.count, targetTitle.count) >= 3 else { continue }
                titleScore = 60
            } else {
                continue
            }

            let candidateArtists = candidate.artists
                .components(separatedBy: ["/", "&", "、", ",", "，", ";", "；"])
                .map(normalized)
                .filter { !$0.isEmpty }
            let artistMatched = !targetArtist.isEmpty && candidateArtists.contains {
                $0.contains(targetArtist) || targetArtist.contains($0)
            }

            var durationScore = 0
            if duration > 1, candidate.duration > 1 {
                let diff = abs(candidate.duration - duration)
                // 差 8 秒以上基本不是同一版，直接跳过
                if diff > 8 { continue }
                durationScore = diff <= 2 ? 80 : (diff <= 5 ? 40 : 10)
            }

            if !targetArtist.isEmpty, artistMatched {
                // 歌名对上、歌手也对上：这是我们要的
                let score = titleScore + 120 + durationScore
                if best == nil || score > best!.1 { best = (candidate, score) }
            } else if candidateTitle == targetTitle {
                // 歌手一路对不上（本地歌手写成「群星」「未知」等情况）：
                // 只有歌名一模一样、时长也几乎一样才敢用，否则宁可没歌词
                let score = titleScore + durationScore
                if duration <= 1 || candidate.duration <= 1 { continue }
                if looseBest == nil || score > looseBest!.1 { looseBest = (candidate, score) }
            }
        }
        return best?.0 ?? looseBest?.0
    }
}