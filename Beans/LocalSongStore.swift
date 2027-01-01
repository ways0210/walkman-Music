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
    /// 音频实际码率（kbps），用来判断这首本地歌是 128k 还是 320k/无损
    var bitrate: Int = 0
    /// 这首是从哪个平台的哪首歌下下来的（有它就能直接拿准歌词，不用按歌名瞎猜）
    var originSource: String? = nil
    var originID: Int? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, artist, album, fileName, importedAt, duration, bitrate, originSource, originID
    }

    init(
        id: UUID = UUID(),
        title: String,
        artist: String,
        album: String,
        fileName: String,
        importedAt: Date,
        duration: Double,
        bitrate: Int = 0,
        originSource: String? = nil,
        originID: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.fileName = fileName
        self.importedAt = importedAt
        self.duration = duration
        self.bitrate = bitrate
        self.originSource = originSource
        self.originID = originID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "未知歌曲"
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? ""
        importedAt = try c.decodeIfPresent(Date.self, forKey: .importedAt) ?? .distantPast
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate) ?? 0
        originSource = try c.decodeIfPresent(String.self, forKey: .originSource)
        originID = try c.decodeIfPresent(Int.self, forKey: .originID)
    }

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
    func importExternal(urls: [URL]) async -> (added: Int, skipped: Int, failed: Int) {
        isImporting = true
        defer { isImporting = false }
        var added = 0
        var skipped = 0
        var failed = 0
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                if try await importFile(at: url, originalName: url.lastPathComponent) {
                    added += 1
                } else {
                    skipped += 1
                }
            } catch {
                failed += 1
            }
        }
        save()
        return (added, skipped, failed)
    }

    /// 从「下载管理」里已经下好的文件导入（同样复制一份，删下载文件不影响本地歌曲）。
    @discardableResult
    func importDownloaded(urls: [URL]) async -> (added: Int, skipped: Int, failed: Int) {
        isImporting = true
        defer { isImporting = false }
        var added = 0
        var skipped = 0
        var failed = 0
        for url in urls {
            do {
                if try await importFile(at: url, originalName: url.lastPathComponent) {
                    added += 1
                } else {
                    skipped += 1
                }
            } catch {
                failed += 1
            }
        }
        save()
        return (added, skipped, failed)
    }

    /// 导入一条「剪出来的铃声」：标题和文件名都带「·铃声」。
    ///
    /// 这里故意不做同名去重——同一首歌的铃声跟原曲应该各存一条，
    /// 用 title 里多出来的「·铃声」把它跟原曲区分开，播放列表里一眼能认出来。
    @discardableResult
    func importRingtone(
        source: URL,
        title: String,
        artist: String,
        duration: Double
    ) throws -> LocalSongItem {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = (trimmed.isEmpty ? "铃声" : trimmed) + " ·铃声"
        let base = display
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: " ")
        let target = uniqueURL(for: "\(base).m4a")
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
        let attrs = try? FileManager.default.attributesOfItem(atPath: target.path)
        let size = (attrs?[.size] as? Int64) ?? 0
        let bitrate = duration > 1 ? Int(Double(size) * 8 / duration / 1000) : 0
        let item = LocalSongItem(
            title: display,
            artist: artist,
            album: "铃声",
            fileName: target.lastPathComponent,
            importedAt: Date(),
            duration: duration,
            bitrate: bitrate
        )
        items.append(item)
        save()
        return item
    }

    /// 返回 true 表示真的导进来了，false 表示同名同歌手已存在、被跳过。
    private func importFile(at source: URL, originalName: String) async throws -> Bool {
        let meta = await Self.readMetadata(at: source)
        let names = resolveNames(fileName: originalName, metaTitle: meta.title, metaArtist: meta.artist)
        let title = names.title
        let artist = names.artist
        let album = Self.repairedEncoding(meta.album ?? "")

        // 同名同歌手：不管文件名、编码是不是完全一样，都算同一首
        let key = Self.dedupeKey(title: title, artist: artist)
        if items.contains(where: { Self.dedupeKey(title: $0.title, artist: $0.artist) == key }) {
            return false
        }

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

        // 从「已下载」导入的，把这首歌原来的平台身份一起记下来
        let origin = DownloadedLibraryIndex.shared.entry(forFileName: originalName)
        let item = LocalSongItem(
            title: title,
            artist: artist,
            album: album,
            fileName: target.lastPathComponent,
            importedAt: Date(),
            duration: meta.duration,
            bitrate: meta.bitrate,
            originSource: origin?.source,
            originID: origin?.remoteID
        )
        items.append(item)
        return true
    }

    // MARK: - 音质查询 / 替换

    /// 判断这个名字该长什么样：歌名在前还是歌手在前。
    /// 优先用「已下载」索引（我们自己存过真名），其次文件标签，最后才看文件名；
    /// 看文件名时按「下载设置」的顺序拆，再用已知歌手的名字校一次，反了就自动换回来。
    func resolveNames(fileName: String, metaTitle: String?, metaArtist: String?) -> (title: String, artist: String) {
        if let entry = DownloadedLibraryIndex.shared.entry(forFileName: fileName) {
            let name = Self.repairedEncoding(entry.name)
            let artist = Self.repairedEncoding(entry.artist)
            if !name.isEmpty { return (name, artist) }
        }
        let tagTitle = Self.repairedEncoding(metaTitle ?? "")
        let tagArtist = Self.repairedEncoding(metaArtist ?? "")
        if !tagTitle.isEmpty || !tagArtist.isEmpty {
            if !tagTitle.isEmpty && !tagArtist.isEmpty { return (tagTitle, tagArtist) }
            let parsed = Self.parseName(fileName, order: DownloadNameOrder.current)
            return (tagTitle.isEmpty ? parsed.title : tagTitle,
                    tagArtist.isEmpty ? parsed.artist : tagArtist)
        }
        let parsed = Self.parseName(fileName, order: DownloadNameOrder.current)
        let pool = knownArtistNames
        let artistKey = parsed.artist.trimmingCharacters(in: .whitespaces).lowercased()
        let titleKey = parsed.title.trimmingCharacters(in: .whitespaces).lowercased()
        if pool.contains(artistKey) { return parsed }
        if pool.contains(titleKey) { return (parsed.artist, parsed.title) }
        return parsed
    }

    /// 我们知道的歌手名：下载记录里的 + 本地歌曲里已有的。
    /// 只用来判断文件名的前后顺序，不参与别的匹配。
    private var knownArtistNames: Set<String> {
        var pool = Set<String>()
        for entry in DownloadedLibraryIndex.shared.entries {
            let key = entry.artist.trimmingCharacters(in: .whitespaces).lowercased()
            if !key.isEmpty { pool.insert(key) }
        }
        for item in items {
            let key = item.artist.trimmingCharacters(in: .whitespaces).lowercased()
            if !key.isEmpty { pool.insert(key) }
        }
        return pool
    }

    /// 老版本一律按「歌名 - 歌手」拆文件名，用户把下载命名改成「歌手 - 歌名」之后，
    /// 本地歌的歌名和歌手就反了，写真找不到人、歌词也搜不到。
    /// 这里按「已下载」索引里记的准确名字改回来（只动我们自己的下载，不乱猜别人的文件）。
    @discardableResult
    func repairMetadataFromDownloads() -> Int {
        var fixed = 0
        for index in items.indices {
            let item = items[index]
            guard let entry = DownloadedLibraryIndex.shared.entry(forFileName: item.fileName) else { continue }
            let name = Self.repairedEncoding(entry.name)
            let artist = Self.repairedEncoding(entry.artist)
            guard !name.isEmpty else { continue }
            if name != item.title || artist != item.artist {
                items[index].title = name
                items[index].artist = artist
                fixed += 1
            }
        }
        if fixed > 0 { save() }
        return fixed
    }

    func item(forFilePath path: String) -> LocalSongItem? {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty else { return nil }
        return items.first { $0.fileName == name }
    }

    func quality(of item: LocalSongItem) -> ThirdPartyAudioQuality {
        let url = fileURL(for: item)
        var kbps = item.bitrate
        if kbps <= 0 {
            // 老记录没存码率：按文件大小和时长粗算一下，够判断 128k / 320k / 无损了
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            if size > 0, item.duration > 0 {
                kbps = Int(Double(size) * 8 / item.duration / 1000)
            }
        }
        return Self.quality(forBitrate: kbps, fileURL: url)
    }

    enum ImportOutcome {
        case added
        case replaced
        case skipped
    }

    /// 下载回来的文件写进本地歌曲：没有就新增，有同款且音质更高就原地替换，音质一样或更低就丢掉。
    @MainActor
    @discardableResult
    func importOrReplace(source: URL, incomingQuality: ThirdPartyAudioQuality?) async throws -> ImportOutcome {
        let meta = await Self.readMetadata(at: source)
        let names = resolveNames(fileName: source.lastPathComponent, metaTitle: meta.title, metaArtist: meta.artist)
        let title = names.title
        let artist = names.artist
        let album = Self.repairedEncoding(meta.album ?? "")
        let key = Self.dedupeKey(title: title, artist: artist)
        let incoming = incomingQuality ?? Self.quality(forBitrate: meta.bitrate, fileURL: source)

        if let existing = items.first(where: { Self.dedupeKey(title: $0.title, artist: $0.artist) == key }) {
            let existingQuality = quality(of: existing)
            guard Self.qualityRank(incoming) > Self.qualityRank(existingQuality) else {
                return .skipped
            }
            try replaceAudio(of: existing, with: source, duration: meta.duration, bitrate: meta.bitrate)
            return .replaced
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = uniqueURL(for: source.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            let data = try Data(contentsOf: source)
            try data.write(to: target, options: .atomic)
        }
        let origin = DownloadedLibraryIndex.shared.entry(forFileName: source.lastPathComponent)
        items.append(
            LocalSongItem(
                title: title,
                artist: artist,
                album: album,
                fileName: target.lastPathComponent,
                importedAt: Date(),
                duration: meta.duration,
                bitrate: meta.bitrate,
                originSource: origin?.source,
                originID: origin?.remoteID
            )
        )
        save()
        return .added
    }

    /// 只换音频本体，歌名歌手和列表顺序都不动，所以不会多出第二首。
    @MainActor
    func replaceAudio(of item: LocalSongItem, with source: URL, duration: Double, bitrate: Int) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let oldURL = fileURL(for: item)
        let ext = source.pathExtension.isEmpty ? oldURL.pathExtension : source.pathExtension
        let base = (item.fileName as NSString).deletingPathExtension
        let target = directory.appendingPathComponent(ext.isEmpty ? base : "\(base).\(ext)")
        if target != oldURL, FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        let temp = directory.appendingPathComponent("\(base)-tmp.\(ext.isEmpty ? "m4a" : ext)")
        try? FileManager.default.removeItem(at: temp)
        do {
            try FileManager.default.copyItem(at: source, to: temp)
        } catch {
            let data = try Data(contentsOf: source)
            try data.write(to: temp, options: .atomic)
        }
        // 磁盘上只留这一份：同名的旧音频（换了扩展名也算）全部清掉，本地文件夹里不会出现两首
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for file in siblings where (file as NSString).deletingPathExtension == base {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
        try? FileManager.default.removeItem(at: oldURL)
        try FileManager.default.moveItem(at: temp, to: target)
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].fileName = target.lastPathComponent
            items[index].duration = duration > 0 ? duration : items[index].duration
            items[index].bitrate = bitrate
            save()
        }
    }

    /// 判断重复用的键：歌名 + 歌手，忽略大小写、空格、常见符号差异。
    static func dedupeKey(title: String, artist: String) -> String {
        func clean(_ text: String) -> String {
            let lowered = text
                .replacingOccurrences(of: "\u{3000}", with: " ")
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: "　", with: "")
                .lowercased()
            let filtered = lowered.unicodeScalars.filter { scalar in
                !CharacterSet.whitespacesAndNewlines.contains(scalar)
                    && !CharacterSet.punctuationCharacters.contains(scalar)
                    && !CharacterSet.symbols.contains(scalar)
            }
            return String(String.UnicodeScalarView(filtered))
        }
        return clean(title) + "|" + clean(artist)
    }

    /// 曲库里已经有重复了，一键清掉：同名同歌手只留导入最早的那一首。
    @discardableResult
    func removeDuplicates() -> Int {
        var seen: Set<String> = []
        var kept: [LocalSongItem] = []
        var removed = 0
        for item in items.sorted(by: { $0.importedAt < $1.importedAt }) {
            let key = Self.dedupeKey(title: item.title, artist: item.artist)
            if seen.contains(key) {
                try? FileManager.default.removeItem(at: fileURL(for: item))
                removed += 1
            } else {
                seen.insert(key)
                kept.append(item)
            }
        }
        if removed > 0 {
            items = kept
            save()
        }
        return removed
    }

    var duplicateCount: Int {
        var seen: Set<String> = []
        var count = 0
        for item in items {
            let key = Self.dedupeKey(title: item.title, artist: item.artist)
            if seen.contains(key) { count += 1 } else { seen.insert(key) }
        }
        return count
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

    // MARK: - 重命名

    /// 只改本地歌单里显示的歌名，不动文件本身。
    func rename(_ item: LocalSongItem, to newTitle: String) {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != item.title,
              let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].title = title
        save()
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

    /// 这首歌在播放器里的唯一标识（和 song(for:) 生成的一致，但不用整个构造 Song）
    func identityKey(for item: LocalSongItem) -> String {
        "webdav-unknown|\(Self.stableID(for: item.id))"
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
    /// order 要和「下载设置」里的命名顺序一致：
    /// 文件名是「歌手 - 歌名」的话，第一位是歌手，不能当歌名用。
    private static func parseName(_ raw: String, order: DownloadNameOrder = .songFirst) -> (title: String, artist: String) {
        let base = (raw as NSString).deletingPathExtension
        let cleaned = base.replacingOccurrences(of: "_", with: " ")
        for separator in [" - ", " – ", " — ", "-"] {
            let parts = cleaned.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if parts.count >= 2 {
                switch order {
                case .songFirst: return (parts[0], parts[1])
                case .artistFirst: return (parts[1], parts[0])
                }
            }
        }
        let value = cleaned.trimmingCharacters(in: .whitespaces)
        return (value.isEmpty ? "未知歌曲" : value, "")
    }

    /// 从文件里读出实际码率，用来判断本地歌是 128k 还是 320k/无损。
    static func readBitrate(at url: URL) async -> Int {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let track = tracks.first else { return 0 }
        if let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0 {
            return Int((rate / 1000).rounded())
        }
        return 0
    }

    /// 码率换算成音质档位，判断「比本地高还是低」全靠它。
    static func quality(forBitrate kbps: Int, fileURL: URL? = nil) -> ThirdPartyAudioQuality {
        if kbps >= 850 { return .flac }
        if kbps >= 256 { return .kb320 }
        if let fileURL, (fileURL.pathExtension.lowercased() == "flac" || fileURL.pathExtension.lowercased() == "wav") {
            return .flac
        }
        return .kb128
    }

    /// 音质高低排序，数字越大音质越好。
    static func qualityRank(_ quality: ThirdPartyAudioQuality) -> Int {
        switch quality {
        case .kb128: return 1
        case .kb320: return 2
        case .flac: return 3
        case .flac24bit: return 4
        case .hires: return 5
        case .atmos, .atmosPlus: return 6
        case .master: return 7
        }
    }

    private static func readMetadata(at url: URL) async -> (title: String?, artist: String?, album: String?, duration: Double, bitrate: Int) {
        let asset = AVURLAsset(url: url)
        var title: String?
        var artist: String?
        var album: String?
        var duration: Double = 0
        if let value = try? await asset.load(.duration) {
            duration = CMTimeGetSeconds(value)
            if !duration.isFinite { duration = 0 }
        }
        var bitrate = 0
        if let tracks = try? await asset.loadTracks(withMediaType: .audio),
           let track = tracks.first,
           let rate = try? await track.load(.estimatedDataRate),
           rate.isFinite, rate > 0 {
            bitrate = Int((rate / 1000).rounded())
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
        return (title, artist, album, duration, bitrate)
    }
}