import Foundation

/// Persists raw lyrics so a song can render immediately when it is played again.
final class LyricsCache {
    static let shared = LyricsCache()

    private struct Entry: Codable {
        let lyric: String
        let translation: String?
        let wordTiming: String?
        let wordFormat: String?
        let savedAt: Date

        init(lyric: String, translation: String?, wordTiming: String?, wordFormat: String?, savedAt: Date) {
            self.lyric = lyric
            self.translation = translation
            self.wordTiming = wordTiming
            self.wordFormat = wordFormat
            self.savedAt = savedAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            lyric = try container.decode(String.self, forKey: .lyric)
            translation = try container.decodeIfPresent(String.self, forKey: .translation)
            wordTiming = try container.decodeIfPresent(String.self, forKey: .wordTiming)
            wordFormat = try container.decodeIfPresent(String.self, forKey: .wordFormat)
            savedAt = try container.decode(Date.self, forKey: .savedAt)
        }
    }

    private let prefix = "beans.lyrics.cache.v1."
    private let maxAge: TimeInterval = 14 * 24 * 60 * 60

    private init() {}

    func value(for key: String) -> (lyric: String, translation: String?, wordTiming: String?, wordFormat: LyricWordFormat?)? {
        let safeKey = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        guard let data = UserDefaults.standard.data(forKey: prefix + safeKey),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              Date().timeIntervalSince(entry.savedAt) < maxAge,
              !entry.lyric.isEmpty else { return nil }
        return (entry.lyric, entry.translation, entry.wordTiming, entry.wordFormat.flatMap(LyricWordFormat.init(rawValue:)))
    }

    func save(lyric: String, translation: String?, wordTiming: String? = nil, wordFormat: LyricWordFormat? = nil, for key: String) {
        guard !lyric.isEmpty else { return }
        let safeKey = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        let entry = Entry(lyric: lyric, translation: translation, wordTiming: wordTiming, wordFormat: wordFormat?.rawValue, savedAt: Date())
        guard let data = try? JSONEncoder().encode(entry) else { return }
        UserDefaults.standard.set(data, forKey: prefix + safeKey)
    }

    /// 换掉某首歌的歌词时，把旧的那条删掉，免得缓存越堆越多
    func remove(for key: String) {
        let safeKey = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        UserDefaults.standard.removeObject(forKey: prefix + safeKey)
    }

    /// 已缓存的歌词条数（设置页展示用）
    func count() -> Int {
        UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }.count
    }

    /// 单独清歌词缓存：和试听缓存分开，互不影响
    @discardableResult
    func clearAll() -> Int {
        let keys = UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        for key in keys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return keys.count
    }
}
