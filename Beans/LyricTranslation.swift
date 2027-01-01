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

    /// 系统语言是英文就翻成英文，其它一律当中文。
    /// 依次看：系统语言偏好 → App 当前本地化 → App 内语言设置（读不到系统时才用它）。
    static var systemTarget: LyricTranslationTarget {
        var candidates: [String] = Locale.preferredLanguages.map { $0.lowercased() }
        if let first = Bundle.main.preferredLocalizations.first { candidates.append(first.lowercased()) }
        if let code = Locale.current.language.languageCode?.identifier { candidates.append(code.lowercased()) }
        let appLanguage = (UserDefaults.standard.string(forKey: "beans.language") ?? "").lowercased()
        if !appLanguage.isEmpty { candidates.append(appLanguage) }
        let code = candidates.first(where: { !$0.isEmpty }) ?? "zh"
        return code.hasPrefix("en") ? .english : .chinese
    }

    /// 目标语言固定跟着手机系统走（不能读到时按 App 内语言兜底），不再让用户手选
    static var effectiveTarget: LyricTranslationTarget {
        systemTarget
    }

    /// 这段歌词还需不需要翻：已经是目标语言就跳过。
    /// 注意不能只看「中文字占比」—— 日文歌里汉字很少、假名一大片，
    /// 老算法会把日语歌当成中文歌直接跳过，这就是以前只有酷狗/网易云（自带翻译）能翻的原因。
    static func needsTranslation(_ lines: [LyricLine]) -> Bool {
        let sample = lines.prefix(60).map(\.text).joined(separator: " ")
        guard !sample.isEmpty else { return false }
        let scalars = Array(sample.unicodeScalars)
        let chinese = scalars.filter { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }.count
        let kana = scalars.filter { (0x3040...0x30FF).contains($0.value) }.count
        let hangul = scalars.filter { (0xAC00...0xD7AF).contains($0.value) || (0x1100...0x11FF).contains($0.value) }.count
        let latin = scalars.filter { CharacterSet.letters.contains($0) && $0.value < 0x2E80 }.count
        let cjkPunctOrDigit = scalars.filter { CharacterSet.decimalDigits.contains($0) }.count
        let meaningful = chinese + kana + hangul + latin + cjkPunctOrDigit
        guard meaningful > 0 else { return false }

        switch effectiveTarget {
        case .chinese, .system:
            // 有假名 / 韩文，基本一定是外语歌
            if kana > 0 || hangul > 0 { return true }
            // 纯中文歌汉字占比很高；夹杂大量外文（≥20%）也要翻
            return Double(chinese) / Double(meaningful) < 0.8
        case .english:
            return chinese > 0 || kana > 0 || hangul > 0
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
                // 网易云的翻译经常只覆盖一部分行（副歌有、主歌空），剩下的用机翻补齐，
                // 不然会出现「一句中文一句原文」的样子。
                let missing = lines.filter {
                    ($0.translation?.isEmpty ?? true) && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty
                }.count
                if missing > max(2, lines.count / 6) {
                    _ = await machineTranslate(&lines, target: target)
                }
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
        if song.source == .netease,
           let result = try? await NetEaseAPI.shared.lyricWithTranslation(id: song.id),
           let tlyric = result.tlyric, !tlyric.isEmpty {
            return tlyric
        }
        guard let best = await bestNetEaseMatch(song: song) else { return nil }
        guard let result = try? await NetEaseAPI.shared.lyricWithTranslation(id: best.id),
              let tlyric = result.tlyric, !tlyric.isEmpty else { return nil }
        return tlyric
    }

    /// 跨平台找网易云同款：换几种关键词多搜几次，命中率比只搜一次高很多。
    private static func bestNetEaseMatch(song: Song) async -> Song? {
        let artist = primaryArtist(song.artists)
        let cleanName = cleanedTitle(song.name)
        var keywords: [String] = []
        for candidate in [
            "\(song.name) \(artist)",
            "\(cleanName) \(artist)",
            cleanName,
            song.name
        ] where !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !keywords.contains(candidate) { keywords.append(candidate) }
        }

        let targetName = normalized(cleanName)
        let targetArtist = normalized(artist)
        var best: Song?
        var bestScore = 0
        for keyword in keywords.prefix(3) {
            guard let list = try? await NetEaseAPI.shared.search(keyword: keyword, limit: 15),
                  !list.isEmpty else { continue }
            for candidate in list {
                let value = score(candidate, name: targetName, artist: targetArtist, duration: song.duration)
                if value > bestScore {
                    bestScore = value
                    best = candidate
                }
            }
            if bestScore >= 8 { break }
        }
        guard bestScore >= 4 else { return nil }
        return best
    }

    /// 去掉「(Live)」「【】」「feat.」这类尾巴，搜索时更容易命中
    private static func cleanedTitle(_ raw: String) -> String {
        var text = raw
        for pattern in [#"\s*[\(\（\[【].*?[\)\）\]】]"#, #"\s*[-–—]\s*(Live|Remix|伴奏|Instrumental).*$"#] {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func score(_ song: Song, name: String, artist: String, duration: Double = 0) -> Int {
        var value = 0
        let songName = normalized(song.name)
        if songName == name { value += 6 }
        else if songName.contains(name) || name.contains(songName) { value += 3 }
        if normalized(primaryArtist(song.artists)) == artist { value += 4 }
        else if !artist.isEmpty, normalized(song.artists).contains(artist) { value += 2 }
        if duration > 1, abs(song.duration - duration) < 3 { value += 2 }
        return value
    }

    private static func primaryArtist(_ raw: String) -> String {
        DownloadedLibraryIndex.primaryArtist(raw)
    }

    private static func normalized(_ raw: String) -> String {
        DownloadedLibraryIndex.normalize(raw)
    }

    // MARK: - 机翻兜底

    /// 把歌词分批送去机翻：一批 16 行，哪批失败只影响那一批，
    /// 这样不会因为某一行或总长度超限就整首没翻译。
    private static func machineTranslate(_ lines: inout [LyricLine], target: LyricTranslationTarget) async -> Bool {
        let candidates = Array(lines.indices.filter { lines[$0].translation?.isEmpty != false }.prefix(160))
        guard !candidates.isEmpty else { return false }

        let targetCode = target == .english ? "en" : "zh"
        let chunkSize = 16
        var index = 0
        while index < candidates.count {
            let upper = min(index + chunkSize, candidates.count)
            let chunk = Array(candidates[index..<upper])
            index = upper
            let source = chunk.map { lines[$0].text }.joined(separator: "\n")
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            func usable(_ text: String?) -> Bool {
                guard let text, !text.isEmpty else { return false }
                return text.components(separatedBy: "\n").count == chunk.count
            }

            var translated: String? = await tencentTranslate(source, target: targetCode)
            if !usable(translated) {
                translated = await youdaoTranslate(source, target: targetCode)
            }
            if !usable(translated) {
                translated = await googleTranslate(source, target: target == .english ? "en" : "zh-CN")
            }
            guard usable(translated), let translated else { continue }
            let pieces = translated.components(separatedBy: "\n")
            for (offset, lineIndex) in chunk.enumerated() {
                let text = pieces[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                lines[lineIndex].translation = text
            }
        }
        return hasTranslation(lines)
    }

    /// 腾讯交互翻译：国内直连、不需要 key，一次能送多行
    private static func tencentTranslate(_ text: String, target: String) async -> String? {
        guard let url = URL(string: "https://transmart.qq.com/api/imt") else { return nil }
        let lines = text.components(separatedBy: "\n")
        let body: [String: Any] = [
            "header": [
                "fn": "auto_translation",
                "client_key": "browser-chrome-120.0.0-macOS-8f2b9b1e-1c2d-4b1a-9f13-6d0c1f2a3b4c"
            ],
            "type": "plain",
            "model_category": "normal",
            "source": ["lang": "auto", "text_list": lines],
            "target": ["lang": target]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://transmart.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        guard let (raw, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let translated = json["auto_translation"] as? [String],
              translated.count == lines.count else { return nil }
        return translated.joined(separator: "\n")
    }

    /// 有道翻译老接口：同样国内直连，返回按行分段的数组
    private static func youdaoTranslate(_ text: String, target: String) async -> String? {
        guard let url = URL(string: "https://fanyi.youdao.com/translate") else { return nil }
        let lines = text.components(separatedBy: "\n")
        let type = target == "en" ? "AUTO" : "AUTO"
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        let encoded = lines.joined(separator: "\n")
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "doctype", value: "json"),
            URLQueryItem(name: "type", value: type)
        ]
        if let query = comps.percentEncodedQuery {
            request.url = URL(string: "https://fanyi.youdao.com/translate?\(query)")
        }
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("https://fanyi.youdao.com/", forHTTPHeaderField: "Referer")
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=%")
        let bodyText = "i=" + (encoded.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        request.httpBody = bodyText.data(using: .utf8)
        guard let (raw, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let rows = json["translateResult"] as? [[[String: Any]]],
              rows.count == lines.count else { return nil }
        let translated = rows.map { segments in
            segments.compactMap { $0["tgt"] as? String }.joined()
        }
        guard translated.contains(where: { !$0.isEmpty }) else { return nil }
        return translated.joined(separator: "\n")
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

    /// 「这首没翻出来」的记录：只压 12 小时，过了还能再试，
    /// 免得网络当时不通就一辈子没翻译。
    private static let missRetryInterval: TimeInterval = 3 * 3600

    private static func didMiss(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        let map = UserDefaults.standard.dictionary(forKey: missKey) as? [String: Double] ?? [:]
        guard let stamp = map[key] else { return false }
        return Date().timeIntervalSince1970 - stamp < missRetryInterval
    }

    private static func markMiss(_ key: String) {
        guard !key.isEmpty else { return }
        var map = UserDefaults.standard.dictionary(forKey: missKey) as? [String: Double] ?? [:]
        map[key] = Date().timeIntervalSince1970
        if map.count > 600 {
            let trimmed = map.sorted { $0.value > $1.value }.prefix(400)
            map = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(map, forKey: missKey)
    }

    /// 用户手动搜到新歌词时清掉「没翻译」的标记，下次还能再试
    static func clearMiss(_ key: String) {
        guard !key.isEmpty else { return }
        var map = UserDefaults.standard.dictionary(forKey: missKey) as? [String: Double] ?? [:]
        guard map.removeValue(forKey: key) != nil else { return }
        UserDefaults.standard.set(map, forKey: missKey)
    }
}

// MARK: - 歌词快慢按单曲记

/// 歌词快慢只对当前这首歌有效，换歌不影响，也不会因为重启 App 复原。
enum LyricOffsetStore {
    private static let storageKey = "beans.lyricOffsets.v1"

    static func key(for song: Song?) -> String {
        guard let song else { return "" }
        // 本地歌曲跟歌词缓存用同一个 key，改名、挪路径后歌词快慢设置也能跟上
        if song.localFilePath != nil { return LocalSongMetaStore.lyricKey(for: song) }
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