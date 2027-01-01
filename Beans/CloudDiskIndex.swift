import Foundation

// MARK: - 云盘索引（网盘兜底用）
//
// 酷狗云盘里是用户自己上传的歌，等于「自己就有版权」。榜单里那些四大平台都没有的
// 独家歌，如果云盘里恰好有同一首，直接播云盘那份，比去第三方猜要稳。
//
// 云盘有几千首，翻页拉一遍要几十个请求，所以只在后台拉一次、存成本地 JSON，
// 24 小时刷新一次；点歌时只查内存里的索引，不拖慢起播。

struct CloudDiskIndexEntry: Codable, Equatable {
    /// "kugou" 或 "qq"（QQ 音乐云盘，底层就是微云）
    let source: String
    let title: String
    let artists: String
    /// 酷狗云盘：文件 hash 与两个音频 id
    let fileHash: String
    let albumAudioId: String
    let audioId: String
    /// QQ 音乐云盘（微云）：songmid / songid。老索引文件没这两个字段，留可选。
    var qqMid: String? = nil
    var qqSongID: Int? = nil
}

@MainActor
final class CloudDiskIndexStore: ObservableObject {
    static let shared = CloudDiskIndexStore()

    @Published private(set) var entries: [CloudDiskIndexEntry] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var progressText = ""

    private var titleIndex: [String: [CloudDiskIndexEntry]] = [:]
    private var hasLoadedFile = false

    // 加了微云之后索引结构变了：换文件名，让老的「只有酷狗」的索引自动作废重建
    private static let fileName = "cloud_disk_index_v2.json"
    private static let refreshInterval: TimeInterval = 24 * 60 * 60
    private static let maxPages = 120

    private init() {}

    var count: Int { entries.count }

    // MARK: - 匹配

    /// 歌名 + 歌手对得上才算，避免播错歌
    func match(title: String, artists: String) -> Song? {
        loadFileIfNeeded()
        let key = Self.normalize(title)
        guard !key.isEmpty, let candidates = titleIndex[key] else { return nil }
        let wanted = Self.normalize(artists)
        let hit = candidates.first { entry in
            let have = Self.normalize(entry.artists)
            if wanted.isEmpty || have.isEmpty { return true }
            return have.contains(wanted) || wanted.contains(have)
        } ?? (candidates.count == 1 ? candidates[0] : nil)
        guard let entry = hit else { return nil }
        return entry.asSong(title: title, artists: artists)
    }

    // MARK: - 刷新

    func refreshIfNeeded(force: Bool = false) async {
        loadFileIfNeeded()
        guard !isRefreshing else { return }
        if !force, !entries.isEmpty, let last = lastUpdated,
           Date().timeIntervalSince(last) < Self.refreshInterval {
            return
        }
        isRefreshing = true
        progressText = "正在读云盘…"
        defer {
            isRefreshing = false
            progressText = ""
        }

        var collected: [CloudDiskIndexEntry] = []
        var page = 1
        while page <= Self.maxPages {
            let rows: [KugouCloudSong]
            do {
                rows = try await KugouCloudDiskService.page(page, pageSize: KugouCloudDiskService.maxPageSize)
            } catch {
                break
            }
            if rows.isEmpty { break }
            collected.append(contentsOf: rows.map { song in
                CloudDiskIndexEntry(
                    source: "kugou",
                    title: song.title,
                    artists: song.artists,
                    fileHash: song.fileHash,
                    albumAudioId: song.albumAudioId != 0 ? String(song.albumAudioId) : "",
                    audioId: song.audioId != 0 ? String(song.audioId) : ""
                )
            })
            progressText = "正在读云盘… 已 \(collected.count) 首"
            if rows.count < KugouCloudDiskService.maxPageSize { break }
            page += 1
            try? await Task.sleep(nanoseconds: 120_000_000)
        }

        // QQ 音乐云盘（微云）：一次拉 2000 条，不分页。
        // 只收 canPlay 的——自己上传但对不上 QQ 曲库的原文件 QQ 不给直链，
        // 索引进去了也播不动，反而让兜底白试一次。
        progressText = "正在读微云…"
        if let qqRows = try? await QQMusicAPI.shared.cloudDiskSongs() {
            let playable = qqRows.filter { $0.canPlay && !$0.songmid.isEmpty }
            collected.append(contentsOf: playable.map { song in
                CloudDiskIndexEntry(
                    source: "qq",
                    title: song.title,
                    artists: song.singers,
                    fileHash: "",
                    albumAudioId: "",
                    audioId: "",
                    qqMid: song.songmid,
                    qqSongID: song.songid
                )
            })
            progressText = "正在读云盘… 已 \(collected.count) 首"
        }

        // 一首都没读到时保留旧索引，别把好的覆盖成空的（比如刚好没登录）
        guard !collected.isEmpty else { return }
        entries = collected
        rebuildIndex()
        lastUpdated = Date()
        save()
    }

    func clear() {
        entries = []
        titleIndex = [:]
        lastUpdated = nil
        hasLoadedFile = true
        try? FileManager.default.removeItem(at: Self.fileURL)
    }

    // MARK: - 索引与持久化

    private func rebuildIndex() {
        var map: [String: [CloudDiskIndexEntry]] = [:]
        for entry in entries {
            let key = Self.normalize(entry.title)
            guard !key.isEmpty else { continue }
            map[key, default: []].append(entry)
        }
        titleIndex = map
    }

    private func loadFileIfNeeded() {
        guard !hasLoadedFile else { return }
        hasLoadedFile = true
        guard let data = try? Data(contentsOf: Self.fileURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
        entries = payload.entries
        lastUpdated = payload.updatedAt
        rebuildIndex()
    }

    private func save() {
        let payload = Payload(updatedAt: lastUpdated ?? Date(), entries: entries)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    private struct Payload: Codable {
        let updatedAt: Date
        let entries: [CloudDiskIndexEntry]
    }

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent(fileName)
    }

    /// 统一对歌名做归一：小写、去括号内容、去掉空白和常见标点
    static func normalize(_ text: String) -> String {
        var value = text.lowercased()
        value = value.replacingOccurrences(of: "（[^）]*）", with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: "[\\s·・\\-—_/、,，.。!！?？'\"“”:：]", with: "", options: .regularExpression)
        return value
    }
}

extension CloudDiskIndexEntry {
    /// 播云盘那份：借酷狗来源，带云盘标记（和酷狗云盘页里的构造保持一致）
    func asSong(title: String, artists: String) -> Song {
        if source == "qq", let mid = qqMid, !mid.isEmpty {
            return Song(
                id: qqSongID ?? 0,
                name: title,
                artists: artists,
                album: "",
                coverURL: nil,
                duration: 0,
                source: .qq,
                qqMid: mid
            )
        }
        return Song(
            id: Int(albumAudioId) ?? 0,
            name: title,
            artists: artists,
            album: "",
            coverURL: nil,
            duration: 0,
            source: .kugou,
            kugouHash: fileHash,
            kugouAlbumAudioId: albumAudioId.isEmpty ? nil : albumAudioId,
            kugouCloudAudioId: audioId.isEmpty ? nil : audioId
        )
    }
}
