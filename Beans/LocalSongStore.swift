import AVFoundation
import Foundation

// MARK: - 本地歌曲（离线曲库）

/// 「本地歌曲」里的一条记录：音频文件已经躺在 App 沙盒里，播它不联网、不缓存。
struct LocalSongItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var artist: String
    var album: String
    var fileName: String
    var importedAt: Date
    var duration: Double

    var displayArtist: String {
        artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未知歌手" : artist
    }
}

/// 本地歌曲排序方式
enum LocalSongSort: String, CaseIterable, Identifiable {
    case title
    case artist
    case importedAt

    static let storageKey = "beans.localSongSort"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return "按歌曲名"
        case .artist: return "按歌手名"
        case .importedAt: return "按导入时间"
        }
    }

    var icon: String {
        switch self {
        case .title: return "textformat.abc"
        case .artist: return "person"
        case .importedAt: return "clock"
        }
    }
}

/// 本地歌曲仓库：文件放 Documents/BeansLocalSongs，列表存 UserDefaults。
/// 从外部文件或「下载管理」里挑歌导进来都是复制一份，删本地歌曲不会动原下载文件。
final class LocalSongStore: ObservableObject {
    static let shared = LocalSongStore()

    private let storageKey = "beans.localSongs.v1"
    @Published private(set) var items: [LocalSongItem] = []
    @Published private(set) var isImporting = false

    private init() {
        load()
    }

    // MARK: - 路径

    var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansLocalSongs", isDirectory: true)
    }

    /// 下载管理用的目录，导入时从这里挑文件。
    var downloadsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansDownloads", isDirectory: true)
    }

    func fileURL(for item: LocalSongItem) -> URL {
        directory.appendingPathComponent(item.fileName)
    }

    func exists(_ item: LocalSongItem) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: item).path)
    }

    var totalSize: Int64 {
        items.reduce(Int64(0)) { partial, item in
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL(for: item).path)
            return partial + ((attrs?[.size] as? Int64) ?? 0)
        }
    }

    // MARK: - 读取 / 保存

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([LocalSongItem].self, from: data) else {
            items = []
            return
        }
        // 文件被系统清掉或用户手动删了，就把失效记录一起清掉
        items = decoded
            .filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
            .map { item in
                var fixed = item
                fixed.title = Self.repairedEncoding(item.title)
                fixed.artist = Self.repairedEncoding(item.artist)
                fixed.album = Self.repairedEncoding(item.album)
                return fixed
            }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    // MARK: - 排序后的列表

    func sorted(_ sort: LocalSongSort) -> [LocalSongItem] {
        switch sort {
        case .title:
            return items.sorted { lhs, rhs in
                lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .artist:
            return items.sorted { lhs, rhs in
                lhs.displayArtist.localizedStandardCompare(rhs.displayArtist) == .orderedAscending
            }
        case .importedAt:
            return items.sorted { $0.importedAt > $1.importedAt }
        }
    }

    // MARK: - 导入

    /// 从「文件」App 之类的外部位置导入，支持一次多选。
    @discardableResult
    func importExternal(urls: [URL]) async -> (added: Int, failed: Int) {
        isImporting = true
        defer { isImporting = false }
        var added = 0
        var failed = 0
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                try await importFile(at: url, originalName: url.lastPathComponent)
                added += 1
            } catch {
                failed += 1
            }
        }
        save()
        return (added, failed)
    }

    /// 从「下载管理」里已经下好的文件导入（同样复制一份，删下载文件不影响本地歌曲）。
    @discardableResult
    func importDownloaded(urls: [URL]) async -> (added: Int, failed: Int) {
        isImporting = true
        defer { isImporting = false }
        var added = 0
        var failed = 0
        for url in urls {
            do {
                try await importFile(at: url, originalName: url.lastPathComponent)
                added += 1
            } catch {
                failed += 1
            }
        }
        save()
        return (added, failed)
    }

    private func importFile(at source: URL, originalName: String) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = uniqueURL(for: originalName)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            // 跨沙盒复制偶发失败时，退回到直接读写数据
            let data = try Data(contentsOf: source)
            try data.write(to: target, options: .atomic)
        }

        let meta = await Self.readMetadata(at: target)
        let fallback = Self.parseName(originalName)
        let item = LocalSongItem(
            title: Self.repairedEncoding(meta.title ?? fallback.title),
            artist: Self.repairedEncoding(meta.artist ?? fallback.artist),
            album: Self.repairedEncoding(meta.album ?? ""),
            fileName: target.lastPathComponent,
            importedAt: Date(),
            duration: meta.duration
        )
        items.append(item)
    }

    private func uniqueURL(for originalName: String) -> URL {
        let raw = originalName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (raw as NSString).deletingPathExtension
        let ext = (raw as NSString).pathExtension
        var candidate = directory.appendingPathComponent(raw)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            candidate = directory.appendingPathComponent(name)
            index += 1
        }
        return candidate
    }

    // MARK: - 删除

    func delete(_ item: LocalSongItem) {
        try? FileManager.default.removeItem(at: fileURL(for: item))
        items.removeAll { $0.id == item.id }
        save()
    }

    func deleteAll() {
        for item in items {
            try? FileManager.default.removeItem(at: fileURL(for: item))
        }
        items.removeAll()
        save()
    }

    // MARK: - 转成播放器认的 Song

    func song(for item: LocalSongItem) -> Song {
        Song(
            id: Self.stableID(for: item.id),
            name: item.title,
            artists: item.displayArtist,
            album: item.album,
            coverURL: nil,
            duration: item.duration,
            source: .webdav,
            localFilePath: fileURL(for: item).path
        )
    }

    /// UUID 字符串前 8 位转成稳定整数，重启 App 也不变。
    private static func stableID(for uuid: UUID) -> Int {
        let hex = uuid.uuidString.replacingOccurrences(of: "-", with: "")
        let prefix = String(hex.prefix(8))
        return Int(prefix, radix: 16) ?? 1
    }

    // MARK: - 乱码修复

    /// 老文件里的中文标签常是 GBK 被当成 Latin-1 读出来的乱码（Ò»Ç§…），
    /// 这里把字节倒回去按 GB18030 重解一次，能救回来就救。
    static func repairedEncoding(_ text: String) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return text }
        let suspicious = value.contains { character in
            guard let scalar = character.unicodeScalars.first else { return false }
            return scalar.value >= 0x80 && !(0x4E00...0x9FFF).contains(scalar.value)
        }
        guard suspicious else { return text }
        guard let data = value.data(using: .isoLatin1) ?? value.data(using: .windowsCP1252) else { return text }
        let gbk = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        )
        if let decoded = String(data: data, encoding: gbk), containsCJK(decoded) { return decoded }
        if let decoded = String(data: data, encoding: .utf8), containsCJK(decoded) { return decoded }
        return text
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    // MARK: - 文件名 / 元数据

    /// 文件名兜底解析：优先「歌名 - 歌手」，一步到位猜不出就整串当歌名。
    private static func parseName(_ raw: String) -> (title: String, artist: String) {
        let base = (raw as NSString).deletingPathExtension
        let cleaned = base.replacingOccurrences(of: "_", with: " ")
        for separator in [" - ", " – ", " — ", "-"] {
            let parts = cleaned.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if parts.count >= 2 {
                return (parts[0], parts[1])
            }
        }
        let value = cleaned.trimmingCharacters(in: .whitespaces)
        return (value.isEmpty ? "未知歌曲" : value, "")
    }

    private static func readMetadata(at url: URL) async -> (title: String?, artist: String?, album: String?, duration: Double) {
        let asset = AVURLAsset(url: url)
        var title: String?
        var artist: String?
        var album: String?
        var duration: Double = 0
        if let value = try? await asset.load(.duration) {
            duration = CMTimeGetSeconds(value)
            if !duration.isFinite { duration = 0 }
        }
        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                guard let key = item.commonKey else { continue }
                let text = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let text, !text.isEmpty else { continue }
                switch key {
                case .commonKeyTitle: title = text
                case .commonKeyArtist: artist = text
                case .commonKeyAlbumName: album = text
                default: break
                }
            }
        }
        return (title, artist, album, duration)
    }
}