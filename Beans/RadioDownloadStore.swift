import Foundation
import Combine

/// 一条已下载的回听节目。
struct RadioDownloadItem: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let stationName: String
    let date: String
    let cover: String
    let downloadedAt: Date
    /// 下载后是否成功转成了 App 能播的 m4a；老记录没这个字段，按能播处理
    var playable: Bool? = nil

    var canPlayInside: Bool { playable ?? true }
}

/// 电台节目的下载管理。
///
/// 和歌曲下载完全分开：
/// - 文件单独放在 Documents/RadioDownloads；
/// - 记录单独存在 beans.radio.downloads.v1；
/// - 只在电台里能看到，不会进歌曲的下载列表。
@MainActor
final class RadioDownloadManager: ObservableObject {
    static let shared = RadioDownloadManager()

    @Published private(set) var items: [RadioDownloadItem] = []
    @Published private(set) var downloading: Set<String> = []
    /// 正在下载的节目：id -> 0…1，界面拿它显示绿色进度
    @Published private(set) var progress: [String: Double] = [:]

    private let key = "beans.radio.downloads.v1"
    private let defaults = UserDefaults.standard

    private init() {
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([RadioDownloadItem].self, from: data) {
            items = saved
        }
        Task { @MainActor in
            await self.upgradeLegacyFiles()
        }
    }

    /// 早期下载的文件是裸 AAC 套了个 .m4a 的壳，App 里放不了，
    /// 这里给它们补转一次；转不了就标成只能在外部听。
    func upgradeLegacyFiles() async {
        guard !items.isEmpty else { return }
        var changed = false
        for index in items.indices where items[index].playable == nil {
            let ok = await RadioExportService.makePlayable(id: items[index].id)
            items[index].playable = ok
            changed = true
        }
        if changed { persist() }
    }

    func isDownloaded(_ id: String) -> Bool {
        items.contains { $0.id == id }
    }

    func isDownloading(_ id: String) -> Bool {
        downloading.contains(id)
    }

    /// 0…1；还没收到第一段数据时是 nil
    func progressValue(for id: String) -> Double? {
        progress[id]
    }

    func localURL(for id: String) -> URL? {
        RadioDownloadStore.localURL(for: id)
    }

    /// 下载一条节目
    func download(id: String, title: String, stationName: String, date: String, cover: String, remote: URL) async {
        guard !isDownloaded(id), !isDownloading(id) else { return }
        downloading.insert(id)
        progress[id] = 0
        defer {
            downloading.remove(id)
            progress[id] = nil
        }

        do {
            try await RadioDownloadStore.download(id: id, from: remote) { fraction in
                Task { @MainActor [weak self] in
                    self?.progress[id] = fraction
                }
            }
            let playable = await RadioExportService.makePlayable(id: id)
            let item = RadioDownloadItem(
                id: id,
                title: title,
                stationName: stationName,
                date: date,
                cover: cover,
                downloadedAt: Date(),
                playable: playable
            )
            items.insert(item, at: 0)
            persist()
        } catch {
            // 下载失败就不留记录，文件也不落盘
        }
    }

    func remove(_ id: String) {
        RadioDownloadStore.remove(id)
        items.removeAll { $0.id == id }
        persist()
    }

    /// 把一段本地录音登记成一条已下载节目
    func adopt(id: String, title: String, stationName: String, date: String, cover: String, fileURL: URL) {
        guard !isDownloaded(id) else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        do {
            try RadioDownloadStore.adopt(id: id, from: fileURL)
            let item = RadioDownloadItem(
                id: id,
                title: title,
                stationName: stationName,
                date: date,
                cover: cover,
                downloadedAt: Date()
            )
            items.insert(item, at: 0)
            persist()
        } catch {
            // 挪不进去就算了，别留半截文件
        }
    }

    /// 清空全部下载
    func removeAll() {
        for item in items {
            RadioDownloadStore.remove(item.id)
        }
        items.removeAll()
        persist()
    }

    /// 全部本地文件，用于一次性导出
    var allLocalURLs: [URL] {
        items.compactMap { localURL(for: $0.id) }
    }

    var totalSizeText: String {
        RadioDownloadStore.totalSizeText()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: key)
    }
}

/// 文件本身，和歌曲下载目录完全隔开
enum RadioDownloadStore {

    private static let folderName = "RadioDownloads"

    static var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(folderName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func localURL(for id: String) -> URL? {
        for ext in ["m4a", "mp3"] {
            let url = directory.appendingPathComponent("\(id).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// 把已经存在的本地文件（比如直播录下来的 mp3）登记进下载目录
    @discardableResult
    static func adopt(id: String, from source: URL) throws -> URL {
        let ext = source.pathExtension.isEmpty ? "mp3" : source.pathExtension
        let dest = directory.appendingPathComponent("\(id).\(ext)")
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: source, to: dest)
        return dest
    }

    static func sizeText(for id: String) -> String? {
        guard let url = localURL(for: id),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64
        else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    @discardableResult
    static func download(id: String, from remote: URL, onProgress: @escaping (Double) -> Void = { _ in }) async throws -> URL {
        let dest = directory.appendingPathComponent("\(id).m4a")
        let downloader = RadioProgressDownloader(destination: dest, onProgress: onProgress)
        return try await downloader.start(from: remote)
    }

    static func remove(_ id: String) {
        guard let url = localURL(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func totalSizeText() -> String {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        let total = files.reduce(Int64(0)) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}

/// 带进度的下载：用 URLSession 的 delegate 拿字节数，边下边回报百分比。
/// 不落内存里，系统自己写临时文件，下完直接挪进电台下载目录。
final class RadioProgressDownloader: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?

    init(destination: URL, onProgress: @escaping (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
        super.init()
    }

    func start(from url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 1800
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = session
            let task = session.downloadTask(with: url)
            self.task = task
            task.resume()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.finishTasksAndInvalidate()
        session = nil
        task = nil
        continuation.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        finish(.failure(error))
    }
}
