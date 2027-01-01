import Foundation
import SwiftUI

// MARK: - 下载队列

/// 下载任务的中央队列：点下载后只提示一次「已加入队列」，前台不再挂进度浮窗，
/// 真实进度统一在「我的 → 下载管理 → 下载任务」里看，下完再弹一次提示。
@MainActor
final class DownloadCenter: ObservableObject {
    static let shared = DownloadCenter()

    enum Status: String {
        case queued
        case downloading
        case finished
        case failed

        var text: String {
            switch self {
            case .queued: return "排队中"
            case .downloading: return "正在下载"
            case .finished: return "已完成"
            case .failed: return "失败"
            }
        }
    }

    struct Item: Identifiable {
        let id = UUID()
        let songKey: String
        let title: String
        let artist: String
        let qualityLabel: String
        var progress: Double?
        var status: Status
        var detail: String?
        let startedAt = Date()
    }

    @Published private(set) var tasks: [Item] = []

    private init() {}

    var activeCount: Int {
        tasks.filter { $0.status == .queued || $0.status == .downloading }.count
    }

    var hasFinished: Bool {
        tasks.contains { $0.status == .finished || $0.status == .failed }
    }

    /// 加入下载队列，马上返回；真实下载在后台跑，进度写进任务列表。
    func enqueue(song: Song, quality: DownloadQuality, destinationDirectory: URL? = nil) {
        // 卡密没激活：在入口就挡住，别等进了队列再报「下载失败」
        guard LicenseGate.allowDownload() else { return }
        let isLocalSongUpgrade = LocalSongDownloadBridge.hasReplaceRequest(title: song.name, artist: song.artists)
        if !isLocalSongUpgrade, DownloadedLibraryIndex.shared.hasDownload(song) {
            ToastCenter.shared.show("《\(song.name)》已经下载过了，去「下载管理」删掉可以重下")
            return
        }
        if tasks.contains(where: { $0.songKey == song.identityKey && ($0.status == .queued || $0.status == .downloading) }) {
            ToastCenter.shared.show("《\(song.name)》已经在下载队列里了")
            return
        }
        UserDefaults.standard.set(quality.rawValue, forKey: ThirdPartyAudioQuality.downloadStorageKey)
        let item = Item(
            songKey: song.identityKey,
            title: song.name,
            artist: song.artists,
            qualityLabel: quality.displayName,
            progress: nil,
            status: .queued,
            detail: nil
        )
        tasks.insert(item, at: 0)
        ToastCenter.shared.show("已加入下载队列：\(song.name)")

        let id = item.id
        Task { [weak self] in
            guard let self else { return }
            self.update(id) { $0.status = .downloading }
            let poll = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    let fraction = DownloadManager.shared.songProgress[song.identityKey]?.fractionCompleted
                    self?.update(id) { $0.progress = fraction }
                }
            }
            let directory = destinationDirectory ?? DownloadNameOrder.downloadDirectory
            let result = await DownloadManager.shared.download(
                song: song,
                quality: quality,
                destinationDirectory: directory
            )
            poll.cancel()
            switch result {
            case .success(let downloaded):
                self.update(id) {
                    $0.status = .finished
                    $0.progress = 1
                    $0.detail = downloaded.downgraded
                        ? "已降级为 \(downloaded.actualQuality.displayName)"
                        : downloaded.actualQuality.displayName
                }
                let takenOverByLocal = await LocalSongDownloadBridge.handleDownloadFinished(
                    song: song,
                    quality: downloaded.actualQuality,
                    fileURL: downloaded.url
                )
                if takenOverByLocal {
                    // 只用来提升本地歌曲音质：文件已经进本地曲库，不留在下载列表里
                    try? FileManager.default.removeItem(at: downloaded.url)
                    DownloadedLibraryIndex.shared.reload()
                    self.update(id) { $0.detail = "已替换本地歌曲 \(downloaded.actualQuality.displayName)" }
                }
                // 下载成功不再弹提示：进度和结果都写在「下载管理」的列表里，别打断听歌。
                BeansLogger.shared.log("队列下载完成：\(song.name)（\(downloaded.actualQuality.rawValue)）", level: .info)
            case .failure(let error):
                // 卡密没激活：说清楚是要激活，别甩一句「下载失败」让人以为歌坏了
                if error is DownloadLock.Locked {
                    self.update(id) {
                        $0.status = .failed
                        $0.detail = "未激活，输入卡密后才能下载"
                    }
                    ToastCenter.shared.show(DownloadLock.needCardKeyTip, duration: 3)
                    BeansLogger.shared.log("队列下载被卡密挡住：\(song.name)", level: .error)
                    return
                }
                self.update(id) {
                    $0.status = .failed
                    $0.detail = error.localizedDescription
                }
                ToastCenter.shared.show("下载失败：\(song.name)", duration: 2.6)
                BeansLogger.shared.log("队列下载失败：\(song.name) - \(error.localizedDescription)", level: .error)
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout Item) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
    }

    func clearFinished() {
        tasks.removeAll { $0.status == .finished || $0.status == .failed }
    }

    func remove(_ item: Item) {
        tasks.removeAll { $0.id == item.id }
    }
}