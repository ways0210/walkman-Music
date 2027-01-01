import Foundation

/// 一条跨平台搜到的歌词
struct CrossPlatformLyricHit: Identifiable, Hashable {
    let id: String
    /// 平台名（酷狗 / QQ 音乐 / 网易云）
    let platform: String
    let songName: String
    let artist: String
    let lrc: String
    let wordRaw: String?
    let wordFormat: LyricWordFormat?

    /// 面板里显示的前几行，方便确认是不是这首歌
    var preview: String {
        let lines = lrc
            .components(separatedBy: .newlines)
            .map { line -> String in
                // 去掉 [00:12.34] 之类的时间戳
                line.replacingOccurrences(
                    of: "\\[[0-9:\\.\\-\\[\\]]+\\]",
                    with: "",
                    options: .regularExpression
                )
            }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.prefix(6).joined(separator: "\n")
    }
}

/// 当前平台没歌词时，去别的平台按「歌名 + 歌手」捞一份。
/// 顺序：已登录的平台优先（酷狗 / QQ），然后三家公开接口轮流试。
enum CrossPlatformLyricService {
    private struct PlatformPlan {
        let name: String
        let source: SongSource
    }

    private static var plans: [PlatformPlan] {
        var ordered: [PlatformPlan] = []
        if KugouMusicAuth.shared.isLoggedIn {
            ordered.append(PlatformPlan(name: "酷狗", source: .kugou))
        }
        if QQMusicAuth.shared.isLoggedIn {
            ordered.append(PlatformPlan(name: "QQ 音乐", source: .qq))
        }
        for plan in [
            PlatformPlan(name: "酷狗", source: .kugou),
            PlatformPlan(name: "QQ 音乐", source: .qq),
            PlatformPlan(name: "网易云", source: .netease)
        ] where !ordered.contains(where: { $0.source == plan.source }) {
            ordered.append(plan)
        }
        return ordered
    }

    /// 自动兜底：拿到第一条就能用
    static func bestFallback(name: String, artist: String) async -> CrossPlatformLyricHit? {
        for plan in plans {
            if let hit = await hits(plan: plan, name: name, artist: artist, maxSongs: 3).first {
                return hit
            }
        }
        return nil
    }

    /// 手动搜索：每个平台都抓一批，交给用户挑
    static func search(name: String, artist: String) async -> [CrossPlatformLyricHit] {
        var result: [CrossPlatformLyricHit] = []
        var seen = Set<String>()
        for plan in plans {
            let items = await hits(plan: plan, name: name, artist: artist, maxSongs: 4)
            for item in items where seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }

    // MARK: - 各平台

    private static func hits(plan: PlatformPlan, name: String, artist: String, maxSongs: Int) async -> [CrossPlatformLyricHit] {
        let keyword = artist.isEmpty ? name : "\(name) \(artist)"
        let songs = await searchSongs(plan: plan, keyword: keyword)
        guard !songs.isEmpty else { return [] }
        // 歌手对不上的一律不要：同名不同人的歌太多（比如「LET GO」），
        // 认错歌手就是整首歌词全串，比没有歌词更糟。
        let ranked = songs
            .map { ($0, score($0, name: name, artist: artist)) }
            .filter { $0.1 < 3 }
            .sorted { $0.1 < $1.1 }
            .prefix(maxSongs)
            .map { $0.0 }

        var result: [CrossPlatformLyricHit] = []
        for song in ranked {
            guard let hit = await lyric(plan: plan, song: song) else { continue }
            result.append(hit)
        }
        return result
    }

    private static func searchSongs(plan: PlatformPlan, keyword: String) async -> [Song] {
        switch plan.source {
        case .kugou:
            return (try? await KugouMusicAPI.shared.searchSongs(keyword: keyword, limit: 10)) ?? []
        case .qq:
            return (try? await QQMusicAPI.shared.searchSongs(keyword: keyword, limit: 10)) ?? []
        case .netease:
            return (try? await NetEaseAPI.shared.search(keyword: keyword, limit: 10)) ?? []
        default:
            return []
        }
    }

    private static func lyric(plan: PlatformPlan, song: Song) async -> CrossPlatformLyricHit? {
        switch plan.source {
        case .kugou:
            guard let hash = song.kugouHash, !hash.isEmpty else { return nil }
            let payload = await KugouMusicAPI.shared.lyricPayload(
                hash: hash,
                duration: song.duration,
                keyword: "\(song.name) \(song.artists)"
            )
            guard !payload.lrc.isEmpty else { return nil }
            return CrossPlatformLyricHit(
                id: "kugou:\(hash)",
                platform: plan.name,
                songName: song.name,
                artist: song.artists,
                lrc: payload.lrc,
                wordRaw: payload.krc,
                wordFormat: payload.krc == nil ? nil : .kugouKRC
            )
        case .qq:
            guard let mid = song.qqMid, !mid.isEmpty else { return nil }
            guard let payload = try? await QQMusicAPI.shared.lyricPayload(songmid: mid),
                  let lrc = payload.lrc, !lrc.isEmpty else { return nil }
            return CrossPlatformLyricHit(
                id: "qq:\(mid)",
                platform: plan.name,
                songName: song.name,
                artist: song.artists,
                lrc: lrc,
                wordRaw: payload.qrc,
                wordFormat: payload.qrc == nil ? nil : .qqQRC
            )
        case .netease:
            guard let (lrc, tlyric, yrc) = try? await NetEaseAPI.shared.lyricWithTranslation(id: song.id),
                  let lrc, !lrc.isEmpty else { return nil }
            _ = tlyric
            return CrossPlatformLyricHit(
                id: "netease:\(song.id)",
                platform: plan.name,
                songName: song.name,
                artist: song.artists,
                lrc: lrc,
                wordRaw: yrc,
                wordFormat: yrc == nil ? nil : .neteaseYRC
            )
        default:
            return nil
        }
    }

    /// 越小越像：歌名完全一致最优，歌手名对上再减分
    private static func score(_ song: Song, name: String, artist: String) -> Int {
        let targetName = normalize(name)
        let targetArtist = normalize(artist)
        var value = 0
        let songName = normalize(song.name)
        if songName == targetName {
            value += 0
        } else if songName.contains(targetName) || targetName.contains(songName) {
            value += 2
        } else {
            value += 6
        }
        if !targetArtist.isEmpty {
            let songArtist = normalize(song.artists)
            if songArtist.contains(targetArtist) || targetArtist.contains(songArtist) {
                value += 0
            } else {
                value += 3
            }
        }
        return value
    }

    private static func normalize(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}