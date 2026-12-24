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

    /// 按文件路径算 key。
    /// 只用文件名会出事：不同目录下的同名文件（01.mp3、下载/03.mp3 这种）会撞成一个 key，
    /// 歌词就互相串——切到下一首还唱着上一首的歌词，多半就是这么来的。
    /// 现在把歌名和主歌手也拼进去：同名文件不是同一首歌就不会共享歌词。
    static func lyricKey(forPath path: String, title: String? = nil, artist: String? = nil) -> String {
        let file = (path as NSString).lastPathComponent.lowercased()
        guard !file.isEmpty else { return "" }
        let titleKey = DownloadedLibraryIndex.normalize(title ?? "")
        let artistKey = DownloadedLibraryIndex.normalize(DownloadedLibraryIndex.primaryArtist(artist ?? ""))
        if titleKey.isEmpty && artistKey.isEmpty {
            return "local-file:v2:\(file)"
        }
        return "local-file:v3:\(file)|\(titleKey)|\(artistKey)"
    }

    /// 老版本的「只有文件名」key，用来把以前存的歌词迁过来
    static func legacyLyricKey(forPath path: String) -> String {
        let file = (path as NSString).lastPathComponent.lowercased()
        return file.isEmpty ? "" : "local-file:v2:\(file)"
    }

    static func lyricKey(for song: Song) -> String {
        if let path = song.localFilePath, !path.isEmpty {
            let key = lyricKey(forPath: path, title: song.name, artist: song.artists)
            if !key.isEmpty { return key }
        }
        return lyricKey(name: song.name, artist: song.artists, duration: song.duration)
    }

    /// 按歌曲本身取歌词：先看新 key，再兼容旧的文件路径 key（命中就顺手搬到新 key）
    func cachedLyric(for song: Song) -> [LyricLine]? {
        let key = Self.lyricKey(for: song)
        if let cached = LyricsCache.shared.value(for: key, verifyingTitle: song.name, requireTitle: true) {
            let parsed = LyricParser.parse(
                cached.lyric,
                translationRaw: cached.translation,
                wordRaw: cached.wordTiming,
                wordFormat: cached.wordFormat
            )
            if !parsed.isEmpty { return parsed }
        }
        // 老版本只按文件名存的（v2）：歌名对得上就搬到新 key 接着用，省得整首重搜
        if let path = song.localFilePath, !path.isEmpty {
            let legacyPathKey = Self.legacyLyricKey(forPath: path)
            if legacyPathKey != key,
               let legacy = LyricsCache.shared.value(for: legacyPathKey, verifyingTitle: song.name, requireTitle: true) {
                LyricsCache.shared.save(
                    lyric: legacy.lyric,
                    translation: legacy.translation,
                    wordTiming: legacy.wordTiming,
                    wordFormat: legacy.wordFormat,
                    title: song.name,
                    for: key
                )
                let parsed = LyricParser.parse(
                    legacy.lyric,
                    translationRaw: legacy.translation,
                    wordRaw: legacy.wordTiming,
                    wordFormat: legacy.wordFormat
                )
                if !parsed.isEmpty { return parsed }
            }
        }
        // 老版本按「歌名|歌手|时长」存的：歌名对得上就搬过来接着用，不用整首重搜。
        // 但时长或歌手缺一个，老 key 就可能跟别的歌撞在一起，这种情况宁可不搬。
        guard song.duration > 1,
              !song.artists.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let legacyKey = Self.lyricKey(name: song.name, artist: song.artists, duration: song.duration)
        guard legacyKey != key,
              let legacy = LyricsCache.shared.value(for: legacyKey, verifyingTitle: song.name, requireTitle: true) else { return nil }
        LyricsCache.shared.save(
            lyric: legacy.lyric,
            translation: legacy.translation,
            wordTiming: legacy.wordTiming,
            wordFormat: legacy.wordFormat,
            title: song.name,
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

    // MARK: - 歌词自检

    /// 已经按现行规则核对过歌词的 key。老版本按文件名/时长拼的 key 撞过车，
    /// 缓存里可能存着别人的歌词；核对过的就不再重复联网，没核对过的播到就顺手纠正一次
    private static let lyricCheckedKey = "beans.local.lyricChecked.v1"

    func isLyricChecked(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        let list = UserDefaults.standard.stringArray(forKey: Self.lyricCheckedKey) ?? []
        return list.contains(key)
    }

    func markLyricChecked(_ key: String) {
        guard !key.isEmpty else { return }
        var list = UserDefaults.standard.stringArray(forKey: Self.lyricCheckedKey) ?? []
        guard !list.contains(key) else { return }
        list.append(key)
        if list.count > 1200 { list.removeFirst(list.count - 1200) }
        UserDefaults.standard.set(list, forKey: Self.lyricCheckedKey)
    }

    /// 不管缓存里有什么，按现行规则重新解析一份；拿到结果就覆盖缓存
    func revalidate(song: Song) async -> [LyricLine]? {
        guard let path = song.localFilePath else { return nil }
        await performResolve(
            path: path,
            title: song.name,
            artist: song.artists,
            duration: song.duration,
            force: true
        )
        // 只有真的拿到词才算核对过：断网/失败就留着标记，下次播到再试
        let fresh = cachedLyric(for: song)
        if fresh != nil { markLyricChecked(Self.lyricKey(for: song)) }
        return fresh
    }

    /// 手动挑过歌词的本地歌：记下来，自动解析不再覆盖
    private static let manualLyricLockKey = "beans.local.manualLyricLock.v1"

    func lockLyric(for song: Song) {
        var locks = UserDefaults.standard.stringArray(forKey: Self.manualLyricLockKey) ?? []
        let key = Self.lyricKey(for: song)
        guard !key.isEmpty, !locks.contains(key) else { return }
        locks.append(key)
        if locks.count > 800 { locks.removeFirst(locks.count - 800) }
        UserDefaults.standard.set(locks, forKey: Self.manualLyricLockKey)
    }

    static func isLyricLocked(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        let locks = UserDefaults.standard.stringArray(forKey: manualLyricLockKey) ?? []
        return locks.contains(key)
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

    private func performResolve(path: String, title: String, artist: String, duration: Double, force: Bool = false) async {
        let pathKey = Self.lyricKey(forPath: path, title: title, artist: artist)
        let key = pathKey.isEmpty
            ? Self.lyricKey(name: title, artist: artist, duration: duration)
            : pathKey

        // 手动挑过歌词的，别再自动搜一遍覆盖它
        if !force, Self.isLyricLocked(key) { return }

        // 从我们自己的下载导进来的歌，记得它原来是平台上哪一首：直接按 id 拿歌词，绝对不会串。
        let originItem = await MainActor.run { LocalSongStore.shared.item(forFilePath: path) }
        if let item = originItem,
           item.originSource == SongSource.netease.rawValue,
           let remoteID = item.originID, remoteID > 0 {
            if let result = try? await NetEaseAPI.shared.lyricWithTranslation(id: remoteID),
               let raw = result.lrc, !raw.isEmpty, Self.isUsableLyric(raw) {
                LyricsCache.shared.save(
                    lyric: raw,
                    translation: result.tlyric,
                    wordTiming: result.yrc,
                    wordFormat: result.yrc == nil ? nil : LyricWordFormat.neteaseYRC,
                    title: title,
                    for: key
                )
                if !force, LyricsCache.shared.value(for: key, verifyingTitle: title, requireTitle: true) != nil { return }
            }
        }

        let titleOnly = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword = [title, artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !titleOnly.isEmpty || !keyword.isEmpty else { return }

        // 每次都重新挑一遍（不长期复用旧 id），否则碰上同名现场版会一直错。
        var songID: Int?
        var cover: URL? = cachedCover(forPath: path).map { $0 }

        func accept(_ best: Song) {
            songID = best.id
            matches[path] = best.id
            UserDefaults.standard.set(matches, forKey: matchKey)
            if let pic = best.coverURL {
                cover = ArtistPortraitStore.hd(pic) ?? pic
            }
        }

        // 先只拿歌名搜：本地文件的歌手是从文件名里拆出来的，写错的特别多，
        // 带上歌手反而搜不到、搜偏。只搜歌名一次就够，跟你在搜索页打歌名的结果一致。
        if !titleOnly.isEmpty,
           let list = try? await NetEaseAPI.shared.search(keyword: titleOnly, limit: 12),
           !list.isEmpty {
            let picked = Self.bestMatch(title: title, artist: artist, duration: duration, in: list) ?? list.first
            if let picked { accept(picked) }
        }

        // 只搜歌名还是没挑到合适的，才把歌手一起带上再试一次
        if songID == nil, !keyword.isEmpty, keyword != titleOnly,
           let list = try? await NetEaseAPI.shared.search(keyword: keyword, limit: 12) {
            if let best = Self.bestMatch(title: title, artist: artist, duration: duration, in: list) {
                accept(best)
            }
        }

        if let cover {
            covers[path] = cover.absoluteString
            UserDefaults.standard.set(covers, forKey: coverKey)
            await MainActor.run { self.revision += 1 }
        }

        guard let songID else { return }
        // 已经有歌词（文件自带、手动搜过、之前解析过）就不再拿平台的覆盖。
        // 注意这里必须用和读取同一套 key（按文件名），否则写进去永远读不出来。
        if !force, !key.isEmpty, LyricsCache.shared.value(for: key, verifyingTitle: title, requireTitle: true) != nil { return }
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
                // 歌手一路对不上（本地歌手写成「群星」「未知」、或者压根没写歌手）：
                // 歌名一模一样才考虑。名字够长（4 字以上）基本不会撞到别的歌；
                // 名字短的必须靠时长对上，否则不要。
                let score = titleScore + durationScore
                let longEnough = targetTitle.count >= 4
                if duration <= 1 || candidate.duration <= 1 {
                    guard longEnough else { continue }
                }
                if looseBest == nil || score > looseBest!.1 { looseBest = (candidate, score) }
            }
        }
        if let result = best?.0 ?? looseBest?.0 { return result }

        // 兜底：本地文件的歌名/歌手是下载时从文件名里拆出来的，写错的情况不少，
        // 严格按「歌名+歌手+时长」挑永远挑不上；而网易云搜索本身按相关度排序，
        // 你手动搜的时候点的其实也是第一条。所以这里按搜索结果的顺序，
        // 取第一个「歌名大致像」的，跟手动搜索的结果保持一致。
        for candidate in list {
            let candidateTitle = normalized(candidate.name)
            guard !candidateTitle.isEmpty else { continue }
            let similarity = Self.roughSimilarity(candidateTitle, targetTitle)
            if similarity >= 0.5 { return candidate }
            if duration > 1, candidate.duration > 1,
               abs(candidate.duration - duration) <= 3, similarity >= 0.3 {
                return candidate
            }
        }
        return nil
    }

    /// 粗略相似度：两个字串共有的字占全部字的比例（只用来兜底，不做精确判定）
    private static func roughSimilarity(_ a: String, _ b: String) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let setA = Set(a)
        let setB = Set(b)
        let common = setA.intersection(setB).count
        let union = setA.union(setB).count
        return union == 0 ? 0 : Double(common) / Double(union)
    }
}