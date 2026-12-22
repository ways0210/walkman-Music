import Foundation
import AVFoundation
import Combine

/// 已下载索引：按「歌名 + 歌手」判重（不区分平台），记录每首歌下过哪些音质。
/// 索引文件放在下载目录里，查询时以磁盘真实文件为准——在下载管理里删掉之后会自动恢复正常。
final class DownloadedLibraryIndex: ObservableObject {
    static let shared = DownloadedLibraryIndex()

    struct Entry: Codable, Hashable {
        var key: String
        var name: String
        var artist: String
        var quality: String
        var fileName: String
        var size: Int64
        var updatedAt: Date
        /// 下载时这首歌在平台上是谁（本地歌靠它直接拿歌词，不用按歌名瞎猜）
        var source: String?
        var remoteID: Int?
    }

    @Published private(set) var entries: [Entry] = []

    private let directory: URL = DownloadNameOrder.downloadDirectory
    private let workQueue = DispatchQueue(label: "beans.download.index", qos: .utility)
    private var didScanLegacy = false
    /// 列表里每行都要问一次「下过没」，以前每次都遍历全部条目 + 磁盘 stat，
    /// 几百首的列表一滑就掉帧。这里把「文件还在不在」和「某首歌有哪些音质」都记在内存里。
    private var fileSetCache: Set<String>?
    private var qualityCache: [String: Set<ThirdPartyAudioQuality>] = [:]

    private func invalidateLookupCaches() {
        fileSetCache = nil
        qualityCache.removeAll()
    }

    private var manifestURL: URL {
        directory.appendingPathComponent(".download-manifest.json")
    }

    private init() {
        loadManifest()
        reload()
        scanLegacyFiles()
    }

    // MARK: - 对外查询

    func downloadedQualities(for song: Song) -> Set<ThirdPartyAudioQuality> {
        downloadedQualities(name: song.name, artist: song.artists)
    }

    func downloadedQualities(name: String, artist: String) -> Set<ThirdPartyAudioQuality> {
        let key = Self.normalizedKey(name: name, artist: artist)
        guard !key.isEmpty else { return [] }
        if let cached = qualityCache[key] { return cached }
        var result: Set<ThirdPartyAudioQuality> = []
        for entry in entries where entry.key == key {
            guard fileExists(entry.fileName) else { continue }
            if let quality = ThirdPartyAudioQuality(sourceValue: entry.quality) {
                result.insert(quality)
            }
        }
        qualityCache[key] = result
        return result
    }

    func hasDownload(_ song: Song) -> Bool {
        !downloadedQualities(for: song).isEmpty
    }

    /// 下载目录里某个文件对应哪首平台歌（导入本地歌曲时把身份带过去）
    func entry(forFileName fileName: String) -> Entry? {
        entries.first { $0.fileName == fileName }
    }

    /// 真实文件还在，才算下载过；文件被删或还没落盘都不算。
    func fileExists(_ fileName: String) -> Bool {
        guard !fileName.isEmpty else { return false }
        return existingFileNames().contains(fileName)
    }

    /// 下载目录里的文件名一次性读进来复用，别每行都去 stat 磁盘
    private func existingFileNames() -> Set<String> {
        if let fileSetCache { return fileSetCache }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let set = Set(names.filter { !$0.hasPrefix(".") })
        fileSetCache = set
        return set
    }

    // MARK: - 写入

    func record(song: Song, quality: ThirdPartyAudioQuality, fileURL: URL) {
        let key = Self.normalizedKey(name: song.name, artist: song.artists)
        guard !key.isEmpty else { return }
        let fileName = fileURL.lastPathComponent
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        invalidateLookupCaches()
        entries.removeAll { $0.key == key && $0.fileName == fileName }
        entries.append(
            Entry(
                key: key,
                name: song.name,
                artist: song.artists,
                quality: quality.rawValue,
                fileName: fileName,
                size: size,
                updatedAt: Date(),
                source: song.source.rawValue,
                remoteID: song.id
            )
        )
        persist()
    }

    /// 磁盘现状变了（删过歌、换过命名顺序）就重新对账。
    func reload() {
        invalidateLookupCaches()
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
        let before = entries.count
        entries.removeAll { !names.contains($0.fileName) }
        if entries.count != before {
            persist()
        }
    }

    // MARK: - 文件名归一化

    /// 歌名 + 主歌手，去括号、去空格标点、统一小写，跨平台同一首歌会得到同一个 key。
    static func normalizedKey(name: String, artist: String) -> String {
        let cleanName = normalize(name)
        let cleanArtist = normalize(primaryArtist(artist))
        guard !cleanName.isEmpty else { return "" }
        if cleanArtist.isEmpty {
            return cleanName + "|单歌手"
        }
        return cleanName + "|" + cleanArtist
    }

    static func primaryArtist(_ raw: String) -> String {
        var value = raw
        for token in ["feat.", "Feat.", "FEAT.", "ft.", "Ft.", "FT."] {
            if let range = value.range(of: token) {
                value = String(value[value.startIndex..<range.lowerBound])
            }
        }
        let separators: Set<Character> = ["/", ",", "&", fullWidthComma, ideographicComma, multiplicationSign]
        if let index = value.firstIndex(where: { separators.contains($0) }) {
            value = String(value[value.startIndex..<index])
        }
        return value
    }


    static func normalize(_ raw: String) -> String {
        var value = raw.lowercased()
        let pairs: [(Character, Character)] = [
            ("(", ")"),
            (fullWidthOpenParen, fullWidthCloseParen),
            ("[", "]"),
            (lenticularOpen, lenticularClose)
        ]
        for pair in pairs {
            while let open = value.firstIndex(of: pair.0),
                  let close = value[open...].firstIndex(of: pair.1) {
                value.removeSubrange(open...close)
            }
        }
        var result = ""
        result.unicodeScalars.append(contentsOf: value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        return result
    }

    // 全角标点用码位构造，避免源码里出现容易读错的字符
    private static let fullWidthComma: Character = "\u{FF0C}"
    private static let ideographicComma: Character = "\u{3001}"
    private static let multiplicationSign: Character = "\u{00D7}"
    private static let fullWidthOpenParen: Character = "\u{FF08}"
    private static let fullWidthCloseParen: Character = "\u{FF09}"
    private static let lenticularOpen: Character = "\u{3010}"
    private static let lenticularClose: Character = "\u{3011}"

    // MARK: - 持久化

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = decoded
    }

    private func persist() {
        let snapshot = entries
        let url = manifestURL
        workQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - 老文件补录

    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "flac", "wav", "aiff", "alac", "ogg", "opus"
    ]

    /// 早期版本下载的文件没有索引，这里按文件名和码率补一条记录，免得老歌显示成没下过。
    private func scanLegacyFiles() {
        guard !didScanLegacy else { return }
        didScanLegacy = true
        let known = Set(entries.map(\.fileName))
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .filter { Self.audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .filter { !known.contains($0) }
        guard !names.isEmpty else { return }

        let folder = directory
        Task.detached(priority: .utility) { [weak self] in
            var discovered: [Entry] = []
            for name in names {
                let url = folder.appendingPathComponent(name)
                let parsed = Self.parseFileName(name)
                guard !parsed.isEmpty else { continue }
                guard let quality = await Self.estimateQuality(url: url) else { continue }
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                for item in parsed {
                    discovered.append(
                        Entry(
                            key: item.key,
                            name: item.name,
                            artist: item.artist,
                            quality: quality.rawValue,
                            fileName: name,
                            size: size,
                            updatedAt: (attrs?[.modificationDate] as? Date) ?? Date(),
                            source: nil,
                            remoteID: nil
                        )
                    )
                }
            }
            guard !discovered.isEmpty else { return }
            await MainActor.run {
                guard let self else { return }
                let existing = Set(self.entries.map { $0.key + "|" + $0.fileName })
                self.entries.append(contentsOf: discovered.filter { !existing.contains($0.key + "|" + $0.fileName) })
                self.persist()
            }
        }
    }

    /// 文件名两种顺序（歌名 - 歌手 / 歌手 - 歌名）都登记，任一种写法都能命中。
    private static func parseFileName(_ fileName: String) -> [(key: String, name: String, artist: String)] {
        let base = (fileName as NSString).deletingPathExtension
        let parts = base.components(separatedBy: " - ")
        guard parts.count >= 2 else { return [] }
        let first = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let second = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty, !second.isEmpty else { return [] }
        var result: [(key: String, name: String, artist: String)] = []
        let forward = (normalizedKey(name: first, artist: second), first, second)
        if !forward.0.isEmpty {
            result.append(forward)
        }
        let backward = (normalizedKey(name: second, artist: first), second, first)
        if !backward.0.isEmpty, backward.0 != forward.0 {
            result.append(backward)
        }
        return result
    }

    /// 按文件码率反推当年下的档位，估不出来就返回 nil。
    private static func estimateQuality(url: URL) async -> ThirdPartyAudioQuality? {
        let ext = url.pathExtension.lowercased()
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.doubleValue ?? 0
        guard size > 0 else { return nil }

        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0

        if ext == "flac" || ext == "alac" || ext == "wav" || ext == "aiff" {
            guard seconds > 1 else { return .flac }
            let bitrate = size * 8 / seconds
            return bitrate > 1_400_000 ? .flac24bit : .flac
        }
        guard seconds > 1 else { return nil }
        let bitrate = size * 8 / seconds
        if bitrate < 200_000 { return .kb128 }
        if bitrate < 470_000 { return .kb320 }
        return .flac
    }
}