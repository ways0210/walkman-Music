import Foundation

/// 平台账号里的「我的音乐云盘」——自己传上去的歌。
///
/// 只有一个用途：官方取不到地址时（没版权、要会员、只给试听）当兜底腿。
/// 云盘里的是自己传的，版本一定对，比第三方按歌名乱匹配靠谱得多。
///
/// 现在只接网易（账号里的云盘），QQ / 酷狗接口构造另做。
enum CloudDiskPlatform: String, CaseIterable {
    case netease

    var displayName: String {
        switch self {
        case .netease: return "网易云"
        }
    }
}

/// 云盘兜底腿：查缓存 → 匹配 → 取链，整体有时间上限，超了就放行第三方。
enum CloudDiskGate {
    /// 一次最多等这么久。首次要把云盘列表拉下来，慢一点也不能把起播拖死。
    static let timeout: TimeInterval = 2.8

    static func streamURL(
        song: Song,
        platform: CloudDiskPlatform,
        quality: BeansAudioQuality
    ) async -> String? {
        let work = Task { () -> String? in
            guard let hit = await CloudDiskService.shared.match(song, on: platform) else { return nil }
            switch platform {
            case .netease:
                // 云盘歌的取链跟普通歌一样，用真实歌曲 ID 走官方接口
                let infos = try? await NetEaseAPI.shared.songURLInfo(ids: [hit.id], level: quality.level)
                if let info = infos?[hit.id], let url = info.url, info.freeTrial != true {
                    return url
                }
                let fallback = try? await NetEaseAPI.shared.songURLInfo(ids: [hit.id], level: "standard")
                if let info = fallback?[hit.id], let url = info.url, info.freeTrial != true {
                    return url
                }
                return nil
            }
        }
        let guardTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            work.cancel()
        }
        let value = await work.value
        guardTask.cancel()
        return value
    }
}

/// 云盘列表 + 匹配。列表按账号指纹缓存 10 分钟，换号自动作废。
final class CloudDiskService: @unchecked Sendable {
    static let shared = CloudDiskService()
    private init() {}

    private let lock = NSLock()
    private var cache: [CloudDiskPlatform: (tracks: [Song], at: Date, fingerprint: String)] = [:]
    private let cacheTTL: TimeInterval = 600

    // MARK: - 列表

    func tracks(on platform: CloudDiskPlatform, force: Bool = false) async -> [Song] {
        let fingerprint = Self.fingerprint(platform)
        lock.lock()
        let cached = cache[platform]
        lock.unlock()
        if !force, let cached,
           cached.fingerprint == fingerprint,
           Date().timeIntervalSince(cached.at) <= cacheTTL {
            return cached.tracks
        }
        var loaded: [Song] = []
        switch platform {
        case .netease:
            loaded = await loadNetease()
        }
        if !loaded.isEmpty {
            lock.lock()
            cache[platform] = (loaded, Date(), fingerprint)
            lock.unlock()
        }
        return loaded
    }

    private static func fingerprint(_ platform: CloudDiskPlatform) -> String {
        switch platform {
        case .netease: return NetEaseAPI.shared.accountFingerprint
        }
    }

    private func loadNetease() async -> [Song] {
        guard NetEaseAPI.shared.hasAccount else { return [] }
        var all: [Song] = []
        var seen = Set<Int>()
        for page in 0..<10 {
            do {
                let batch = try await NetEaseAPI.shared.cloudSongs(limit: 200, offset: page * 200)
                for song in batch.songs where seen.insert(song.id).inserted {
                    all.append(song)
                }
                if !batch.more || batch.songs.isEmpty { break }
            } catch {
                // 拉到一半失败就用手上这些，不整单丢弃（第二页容易撞上取消/超时）
                if all.isEmpty {
                    BeansLogger.shared.log("云盘：网易列表拉失败 \(error.localizedDescription)", level: .debug)
                }
                break
            }
        }
        if !all.isEmpty {
            BeansLogger.shared.log("云盘：网易 \(all.count) 首", level: .debug)
        }
        return all
    }

    // MARK: - 匹配

    func match(_ song: Song, on platform: CloudDiskPlatform) async -> Song? {
        let all = await tracks(on: platform)
        guard !all.isEmpty else { return nil }
        let hit = Self.find(song, in: all)
        if hit == nil {
            BeansLogger.shared.log("云盘：网易没这首《\(song.name)》-\(song.artists)（云盘 \(all.count) 首）", level: .debug)
        } else if let hit {
            BeansLogger.shared.log("云盘：命中《\(hit.name)》-\(hit.artists)《\(song.name)》", level: .debug)
        }
        return hit
    }

    /// id 精确优先；否则歌名归一化相等是硬门槛，再按歌手/专辑打分，>=1 才认。
    /// 只有歌名对上不播——宁可不出声，也别播错版本。
    static func find(_ song: Song, in candidates: [Song]) -> Song? {
        if let byID = candidates.first(where: { $0.id == song.id }) {
            return byID
        }
        let nameKey = normKey(song.name)
        guard !nameKey.isEmpty else { return nil }
        let songArtistKey = artistKey(of: song.artists)
        let albumKey = normKey(song.album)
        var best: Song?
        var bestScore = 0
        for item in candidates {
            guard normKey(item.name) == nameKey else { continue }
            var score = 0
            let candidateArtist = artistKey(of: item.artists)
            if !songArtistKey.isEmpty, !candidateArtist.isEmpty,
               candidateArtist.contains(songArtistKey) || songArtistKey.contains(candidateArtist) {
                score += 2
            }
            let candidateAlbum = normKey(item.album)
            if !albumKey.isEmpty, !candidateAlbum.isEmpty, candidateAlbum == albumKey {
                score += 1
            }
            if score > bestScore {
                bestScore = score
                best = item
            }
        }
        return bestScore >= 1 ? best : nil
    }

    /// 去大小写、整段删括号后缀、再去空白和标点
    static func normKey(_ text: String) -> String {
        var value = text.lowercased()
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("（", "）"), ("[", "]"),
            ("\u{3010}", "\u{3011}"), ("{", "}"),
        ]
        for (open, close) in pairs {
            while let start = value.firstIndex(of: open),
                  let end = value[start...].firstIndex(of: close),
                  end > start {
                value.removeSubrange(start...end)
            }
        }
        let stripped = " \n-_·•'\"“”‘’.,，。、!！?？:：;；|/\\"
        return value.components(separatedBy: CharacterSet(charactersIn: stripped)).joined()
    }

    /// 歌手只比第一位；空或「未知歌手」按缺失算
    static func artistKey(of text: String) -> String {
        let first = (text.components(separatedBy: "/").first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if first.isEmpty || first == "未知歌手" { return "" }
        return normKey(first)
    }
}
