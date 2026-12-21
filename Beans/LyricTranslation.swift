import Foundation

// MARK: - 歌词翻译

/// 翻译目标语言：默认跟着系统语言走，也可以手动锁定
enum LyricTranslationTarget: String, CaseIterable, Identifiable {
    case system
    case chinese
    case english

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统语言"
        case .chinese: return "中文"
        case .english: return "英文"
        }
    }
}

/// 翻译怎么显示：原歌词下面加一行，还是只留翻译
enum LyricTranslationMode: String, CaseIterable, Identifiable {
    case bilingual
    case translationOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bilingual: return "原歌词 + 翻译"
        case .translationOnly: return "只显示翻译"
        }
    }
}

/// 歌词翻译：优先用网易云自带的翻译（tlyric，中日英热歌基本都有），
/// 找不着再退回按句机翻。已经是目标语言的歌词不折腾。
enum LyricTranslationService {
    static let enabledKey = "beans.lyricTranslation"
    static let targetKey = "beans.lyricTranslationTarget"
    static let modeKey = "beans.lyricTranslationMode"

    private static let missKey = "beans.lyricTranslationMiss.v1"

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    static var target: LyricTranslationTarget {
        let raw = UserDefaults.standard.string(forKey: targetKey) ?? LyricTranslationTarget.system.rawValue
        return LyricTranslationTarget(rawValue: raw) ?? .system
    }

    static var mode: LyricTranslationMode {
        let raw = UserDefaults.standard.string(forKey: modeKey) ?? LyricTranslationMode.bilingual.rawValue
        return LyricTranslationMode(rawValue: raw) ?? .bilingual
    }

    /// 系统语言是英文就翻成英文，其它一律当中文
    static var systemTarget: LyricTranslationTarget {
        let code = Locale.current.language.languageCode?.identifier.lowercased() ?? "zh"
        return code.hasPrefix("en") ? .english : .chinese
    }

    static var effectiveTarget: LyricTranslationTarget {
        let chosen = target
        guard chosen == .system else { return chosen }
        return systemTarget
    }

    /// 这段歌词还需不需要翻：已经是目标语言就跳过
    static func needsTranslation(_ lines: [LyricLine]) -> Bool {
        let sample = lines.prefix(50).map(\.text).joined(separator: " ")
        guard !sample.isEmpty else { return false }
        let scalars = sample.unicodeScalars
        let chinese = scalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        let latin = scalars.filter { CharacterSet.letters.contains($0) && $0.value < 0x2E80 }.count
        guard chinese + latin > 0 else { return false }

        switch effectiveTarget {
        case .chinese, .system:
            // 中文占比已经过半，说明本来就是中文歌
            return Double(chinese) / Double(chinese + latin) < 0.5
        case .english:
            // 有中文就翻，纯英文不翻
            return chinese > 0
        }
    }

    static func hasTranslation(_ lines: [LyricLine]) -> Bool {
        lines.contains { ($0.translation?.isEmpty == false) }
    }

    // MARK: - 主流程

    /// 给一份歌词补翻译。原地修改，失败就保持原样。
    static func attachTranslation(to lines: inout [LyricLine], song: Song, cacheKey: String) async {
        guard isEnabled, !lines.isEmpty else { return }
        guard needsTranslation(lines) else { return }
        guard !hasTranslation(lines) else { return }
        guard !didMiss(cacheKey) else { return }

        let target = effectiveTarget

        if let tlyric = await neteaseTranslation(song: song), !tlyric.isEmpty {
            LyricParser.mergeTranslation(&lines, raw: tlyric)
            if hasTranslation(lines) {
                saveCacheTranslation(lines: lines, cacheKey: cacheKey, tlyric: tlyric)
                return
            }
        }

        // 网易云也没有：按句机翻（只有网络通的时候能成，失败就算了）
        if await machineTranslate(&lines, target: target) {
            saveCacheTranslation(lines: lines, cacheKey: cacheKey, tlyric: nil)
            return
        }

        markMiss(cacheKey)
    }

    /// 只剩不带翻译的原歌词时，把翻译塞回歌词缓存，下次直接有
    private static func saveCacheTranslation(lines: [LyricLine], cacheKey: String, tlyric: String?) {
        guard let cached = LyricsCache.shared.value(for: cacheKey) else { return }
        let joined = lines.compactMap { line -> String? in
            guard let translation = line.translation, !translation.isEmpty else { return nil }
            let time = formatTime(line.time)
            return "[\(time)]\(translation)"
        }.joined(separator: "\n")
        guard !joined.isEmpty else { return }
        LyricsCache.shared.save(
            lyric: cached.lyric,
            translation: tlyric ?? joined,
            wordTiming: cached.wordTiming,
            wordFormat: cached.wordFormat,
            for: cacheKey
        )
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let minutes = Int(total) / 60
        let rest = total - Double(minutes * 60)
        return String(format: "%02d:%05.2f", minutes, rest)
    }

    // MARK: - 网易云

    private static func neteaseTranslation(song: Song) async -> String? {
        if song.source == .netease {
            if let result = try? await NetEaseAPI.shared.lyricWithTranslation(id: song.id),
               let tlyric = result.tlyric, !tlyric.isEmpty {
                return tlyric
            }
            return nil
        }
        let keyword = "\(song.name) \(primaryArtist(song.artists))".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty,
              let list = try? await NetEaseAPI.shared.search(keyword: keyword, limit: 12) else { return nil }
        let targetName = normalized(song.name)
        let targetArtist = normalized(primaryArtist(song.artists))
        let best = list.max { lhs, rhs in
            score(lhs, name: targetName, artist: targetArtist) < score(rhs, name: targetName, artist: targetArtist)
        }
        guard let best, score(best, name: targetName, artist: targetArtist) >= 4 else { return nil }
        guard let result = try? await NetEaseAPI.shared.lyricWithTranslation(id: best.id),
              let tlyric = result.tlyric, !tlyric.isEmpty else { return nil }
        return tlyric
    }

    private static func score(_ song: Song, name: String, artist: String) -> Int {
        var value = 0
        let songName = normalized(song.name)
        if songName == name { value += 6 }
        else if songName.contains(name) || name.contains(songName) { value += 3 }
        if normalized(primaryArtist(song.artists)) == artist { value += 4 }
        return value
    }

    private static func primaryArtist(_ raw: String) -> String {
        DownloadedLibraryIndex.primaryArtist(raw)
    }

    private static func normalized(_ raw: String) -> String {
        DownloadedLibraryIndex.normalize(raw)
    }

    // MARK: - 机翻兜底

    /// 把整段歌词按句拼一次请求，返回按行拆好的译文
    private static func machineTranslate(_ lines: inout [LyricLine], target: LyricTranslationTarget) async -> Bool {
        let candidates = lines.indices.filter { lines[$0].translation?.isEmpty != false }
        guard !candidates.isEmpty else { return false }
        let limited = candidates.prefix(120)
        let source = limited.map { lines[$0].text }.joined(separator: "\n")
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        let targetCode = target == .english ? "en" : "zh-CN"
        guard let translated = await googleTranslate(source, target: targetCode) else { return false }
        let pieces = translated.components(separatedBy: "\n")
        guard pieces.count == limited.count else { return false }
        for (offset, index) in limited.enumerated() {
            let text = pieces[offset].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            lines[index].translation = text
        }
        return hasTranslation(lines)
    }

    private static func googleTranslate(_ text: String, target: String) async -> String? {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: target),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = json.first as? [Any] else { return nil }
        var result = ""
        for segment in segments {
            guard let pair = segment as? [Any], let piece = pair.first as? String else { continue }
            result += piece
        }
        return result.isEmpty ? nil : result
    }

    // MARK: - 查过没有的记录

    private static func didMiss(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        let set = Set(UserDefaults.standard.stringArray(forKey: missKey) ?? [])
        return set.contains(key)
    }

    private static func markMiss(_ key: String) {
        guard !key.isEmpty else { return }
        var set = Set(UserDefaults.standard.stringArray(forKey: missKey) ?? [])
        guard !set.contains(key) else { return }
        set.insert(key)
        if set.count > 500 { set = Set(set.prefix(400)) }
        UserDefaults.standard.set(Array(set), forKey: missKey)
    }

    /// 用户手动搜到新歌词时清掉「没翻译」的标记，下次还能再试
    static func clearMiss(_ key: String) {
        guard !key.isEmpty else { return }
        var set = Set(UserDefaults.standard.stringArray(forKey: missKey) ?? [])
        guard set.remove(key) != nil else { return }
        UserDefaults.standard.set(Array(set), forKey: missKey)
    }
}

// MARK: - 歌词快慢按单曲记

/// 歌词快慢只对当前这首歌有效，换歌不影响，也不会因为重启 App 复原。
enum LyricOffsetStore {
    private static let storageKey = "beans.lyricOffsets.v1"

    static func key(for song: Song?) -> String {
        guard let song else { return "" }
        if let path = song.localFilePath, !path.isEmpty { return "local:\(path)" }
        return song.identityKey
    }

    static func offset(for song: Song?) -> Double {
        let key = key(for: song)
        guard !key.isEmpty else { return 0 }
        return offset(forKey: key)
    }

    static func offset(forKey key: String) -> Double {
        guard !key.isEmpty else { return 0 }
        let map = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: Double] ?? [:]
        return map[key] ?? 0
    }

    static func set(_ value: Double, for song: Song?) {
        set(value, forKey: key(for: song))
    }

    static func set(_ value: Double, forKey key: String) {
        guard !key.isEmpty else { return }
        var map = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: Double] ?? [:]
        if abs(value) < 0.05 {
            map.removeValue(forKey: key)
        } else {
            map[key] = value
        }
        UserDefaults.standard.set(map, forKey: storageKey)
    }

    static func clear(for song: Song?) {
        set(0, for: song)
    }
}