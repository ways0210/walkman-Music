import Foundation
import SwiftUI

/// 音源检测：拿固定的测试歌曲，按平台 × 音质实际解析一遍地址，看哪个档位还能用。
/// 只探地址和文件大小，不整首下载，所以一遍跑完通常几十秒。
@MainActor
final class SourceProbeCenter: ObservableObject {
    static let shared = SourceProbeCenter()

    struct QualityCell: Identifiable, Equatable {
        let quality: ThirdPartyAudioQuality
        var bytes: Int64?
        var reason: String?
        var id: String { quality.rawValue }
        var isOK: Bool { bytes != nil }
    }

    struct PlatformResult: Identifiable, Equatable {
        let source: SongSource
        /// 这一份结果是用哪个音源测出来的（nil = 没指定，所有启用音源一起参与）
        var sourceID: String? = nil
        var sourceName: String = ""
        var songTitle: String = ""
        var songArtists: String = ""
        var cells: [QualityCell] = []
        var errorText: String?
        var id: String { source.rawValue + "|" + (sourceID ?? "") }
        var successCount: Int { cells.filter(\.isOK).count }
    }

    @Published private(set) var results: [PlatformResult] = []
    @Published private(set) var isRunning = false
    @Published private(set) var progressText = ""
    @Published private(set) var finishedAt: Date?

    /// 某个音源大部分档位都不可用时，给用户一个"要不要删掉它"的建议。
    struct DeleteSuggestion: Identifiable, Equatable {
        let sourceID: String
        let sourceName: String
        let okCount: Int
        let totalCount: Int
        var id: String { sourceID }
    }

    @Published var deleteSuggestion: DeleteSuggestion?
    private var runTask: Task<Void, Never>?

    /// 可检测的平台（B 站与汽水已经整块删掉）
    nonisolated static let platforms: [SongSource] = [.netease, .qq, .kugou, .kuwo, .migu]

    /// 测试用的固定关键词，平台各自搜索后取第一条
    private nonisolated static let testKeyword = "晴天"

    private init() {}

    nonisolated static func qualityTitle(_ quality: ThirdPartyAudioQuality) -> String {
        switch quality {
        case .kb128: return "128K"
        case .kb320: return "320K"
        case .flac: return "FLAC"
        case .flac24bit: return "FLAC 24bit"
        case .hires: return "Hi-Res"
        case .atmos: return "Atmos"
        case .atmosPlus: return "Atmos Plus"
        case .master: return "Master"
        }
    }

    nonisolated static func qualityDetail(_ quality: ThirdPartyAudioQuality) -> String {
        switch quality {
        case .kb128: return "标准音质，兼容性最好"
        case .kb320: return "高品质音频"
        case .flac: return "无损音质"
        case .flac24bit: return "24 Bit 无损音质"
        case .hires: return "高解析度音频"
        case .atmos: return "沉浸式空间音频"
        case .atmosPlus: return "增强空间音频"
        case .master: return "母带级音质"
        }
    }

    nonisolated static func platformTitle(_ source: SongSource) -> String {
        switch source {
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .kuwo: return "酷我音乐"
        case .migu: return "咪咕音乐"
        case .qishui: return "汽水音乐"
        case .bilibili: return "B 站"
        case .webdav: return "WebDAV"
        }
    }

    /// 本次检测只测这些音源；传 nil 或空集合表示测全部已启用音源。
    private var activeSourceIDs: Set<String>?

    func start(
        qualities: [ThirdPartyAudioQuality],
        platforms: [SongSource],
        sourceIDs: Set<String>? = nil
    ) {
        guard !isRunning else { return }
        let orderedQualities = ThirdPartyAudioQuality.allCases.filter { qualities.contains($0) }
        let orderedPlatforms = Self.platforms.filter { platforms.contains($0) }
        guard !orderedQualities.isEmpty, !orderedPlatforms.isEmpty else { return }

        // 选了具体音源就一个音源出一份结果，这样报告里能看清是谁出的地址
        let targetIDs: [String?] = {
            guard let sourceIDs, !sourceIDs.isEmpty else { return [nil] }
            let ordered = UnblockSourceStore.shared.sources
                .filter { sourceIDs.contains($0.id) }
                .map { Optional($0.id) }
            return ordered.isEmpty ? [nil] : ordered
        }()
        results = orderedPlatforms.flatMap { platform in
            targetIDs.map { sid in
                PlatformResult(
                    source: platform,
                    sourceID: sid,
                    sourceName: sid.flatMap { id in
                        UnblockSourceStore.shared.sources.first(where: { $0.id == id })?.name
                    } ?? ""
                )
            }
        }
        activeSourceIDs = (sourceIDs?.isEmpty == false) ? sourceIDs : nil
        deleteSuggestion = nil
        isRunning = true
        finishedAt = nil
        progressText = "准备中…"

        runTask?.cancel()
        runTask = Task { [weak self] in
            guard let self else { return }
            for platform in orderedPlatforms {
                let indices = self.results.indices.filter { self.results[$0].source == platform }
                for index in indices {
                    if Task.isCancelled { return }
                    await self.probe(platform: platform, at: index, qualities: orderedQualities)
                    if !self.isRunning || Task.isCancelled { return }
                }
            }
            self.isRunning = false
            self.progressText = ""
            self.finishedAt = Date()
            self.persist()
            self.evaluateDeleteSuggestion()
        }
    }

    /// 真正停下来：取消正在跑的探测任务，界面上的"检测中"也一起收掉。
    func cancel() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
        progressText = ""
    }

    /// 只勾了一个音源时，成功率不到一半就提示"要不要删掉"。
    private func evaluateDeleteSuggestion() {
        guard let ids = activeSourceIDs, ids.count == 1, let sourceID = ids.first else { return }
        let cells = results.flatMap(\.cells)
        let total = cells.count
        guard total >= 2 else { return }
        let ok = cells.filter(\.isOK).count
        guard ok * 2 < total else { return }
        let name = UnblockSourceStore.shared.sources.first(where: { $0.id == sourceID })?.name ?? "该音源"
        deleteSuggestion = DeleteSuggestion(sourceID: sourceID, sourceName: name, okCount: ok, totalCount: total)
    }

    private func probe(platform: SongSource, at index: Int, qualities: [ThirdPartyAudioQuality]) async {
        guard !Task.isCancelled else { return }
        progressText = "正在搜索测试歌曲：\(Self.platformTitle(platform))"
        guard let song = await testSong(for: platform) else {
            results[index].errorText = "没搜到测试歌曲（可能是网络或登录问题）"
            return
        }
        results[index].songTitle = song.name
        results[index].songArtists = song.artists

        var cells: [QualityCell] = []
        let platformQualities = ThirdPartyAudioQuality.supported(for: platform)
        for quality in qualities {
            if Task.isCancelled || !isRunning { return }
            let prefix = results[index].sourceName.isEmpty ? "" : "\(results[index].sourceName) · "
            progressText = "\(prefix)\(Self.platformTitle(platform)) · \(Self.qualityTitle(quality)) 检测中…"
            if !platformQualities.contains(quality) {
                cells.append(QualityCell(quality: quality, bytes: nil, reason: "该平台本身没有这一档"))
                results[index].cells = cells
                continue
            }
            let outcome = await DownloadManager.shared.probe(
                song: song,
                quality: quality,
                allowedSourceIDs: results[index].sourceID.map { [$0] } ?? (activeSourceIDs ?? [])
            )
            cells.append(QualityCell(quality: quality, bytes: outcome.bytes, reason: outcome.reason))
            results[index].cells = cells
        }
    }

    private func testSong(for source: SongSource) async -> Song? {
        let keyword = Self.testKeyword
        let songs: [Song]

        switch source {
        case .netease:
            songs = (try? await NetEaseAPI.shared.search(keyword: keyword, limit: 10)) ?? []
        case .qq:
            songs = (try? await QQMusicAPI.shared.searchSongs(keyword: keyword, limit: 10)) ?? []
        case .kugou:
            songs = (try? await KugouMusicAPI.shared.searchSongs(keyword: keyword, limit: 10)) ?? []
        case .kuwo:
            songs = (try? await AdditionalCatalogSearchAPI.searchKuwo(keyword: keyword, limit: 10)) ?? []
        case .migu:
            songs = (try? await AdditionalCatalogSearchAPI.searchMigu(keyword: keyword, limit: 10)) ?? []
        default:
            songs = []
        }
        return songs.first
    }

    // MARK: - 结果留存（关掉页面再进来还能看上次报告）

    private nonisolated static let storageKey = "beans.sourceProbe.lastReport"

    private func persist() {
        struct Cell: Codable {
            var quality: String
            var bytes: Int64?
            var reason: String?
        }
        struct Platform: Codable {
            var source: String
            var sourceID: String?
            var sourceName: String?
            var title: String
            var artists: String
            var cells: [Cell]
            var errorText: String?
        }
        let payload = results.map { result in
            Platform(
                source: result.source.rawValue,
                sourceID: result.sourceID,
                sourceName: result.sourceName,
                title: result.songTitle,
                artists: result.songArtists,
                cells: result.cells.map { Cell(quality: $0.quality.rawValue, bytes: $0.bytes, reason: $0.reason) },
                errorText: result.errorText
            )
        }
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        UserDefaults.standard.set(finishedAt, forKey: "beans.sourceProbe.finishedAt")
    }

    func loadLastReport() {
        guard results.isEmpty else { return }
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey) else { return }
        struct Cell: Codable {
            var quality: String
            var bytes: Int64?
            var reason: String?
        }
        struct Platform: Codable {
            var source: String
            var sourceID: String?
            var sourceName: String?
            var title: String
            var artists: String
            var cells: [Cell]
            var errorText: String?
        }
        guard let payload = try? JSONDecoder().decode([Platform].self, from: data) else { return }
        results = payload.compactMap { item in
            guard let source = SongSource(rawValue: item.source) else { return nil }
            return PlatformResult(
                source: source,
                sourceID: item.sourceID,
                sourceName: item.sourceName ?? "",
                songTitle: item.title,
                songArtists: item.artists,
                cells: item.cells.compactMap { cell in
                    guard let quality = ThirdPartyAudioQuality(sourceValue: cell.quality) else { return nil }
                    return QualityCell(quality: quality, bytes: cell.bytes, reason: cell.reason)
                },
                errorText: item.errorText
            )
        }
        finishedAt = UserDefaults.standard.object(forKey: "beans.sourceProbe.finishedAt") as? Date
    }

    nonisolated static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}