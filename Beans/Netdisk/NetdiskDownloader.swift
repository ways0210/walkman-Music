import Foundation
import Combine

/// 网盘下载：只管网盘下载的内容，跟音乐模块自己的下载互不干扰。
/// 记录会落盘，重启 App 还在；每个文件都有百分比进度。
@MainActor
final class NetdiskDownloader: ObservableObject {
    static let shared = NetdiskDownloader()

    struct Record: Identifiable, Codable, Hashable {
        var id: String
        var name: String
        var size: Int64
        var fileName: String
        var finishedAt: Date
        var isVideo: Bool

        var sizeText: String {
            guard size > 0 else { return "" }
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            formatter.allowedUnits = [.useMB, .useGB, .useKB]
            return formatter.string(fromByteCount: size)
        }
    }

    /// 下完的
    @Published private(set) var records: [Record] = []
    /// 正在下的文件 id
    @Published private(set) var downloading: Set<String> = []
    /// 每个文件的进度 0～1
    @Published private(set) var progress: [String: Double] = [:]
    /// 下完的文件 id
    @Published private(set) var done: Set<String> = []

    private static let storageKey = "beans.netdisk.downloads"
    private var queue: [NetdiskFile] = []
    private var running = false

    var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Netdisk", isDirectory: true)
    }

    var totalSize: Int64 { records.reduce(0) { $0 + $1.size } }

    var totalSizeText: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        return records.isEmpty ? "" : formatter.string(fromByteCount: totalSize)
    }

    init() {
        load()
        adoptExistingFiles()
    }

    func isDownloading(_ file: NetdiskFile) -> Bool { downloading.contains(file.id) }

    /// 取消还没轮到的，正在下的让它自己走完
    func cancel(_ file: NetdiskFile) {
        queue.removeAll { $0.id == file.id }
        if !downloading.contains(file.id) {
            progress[file.id] = nil
        }
    }

    func localURL(for record: Record) -> URL {
        directory.appendingPathComponent(record.fileName)
    }

    func downloadedFile(named fileName: String) -> URL? {
        let target = directory.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: target.path) ? target : nil
    }

    // MARK: - 下载

    func download(_ file: NetdiskFile) {
        guard LicenseGate.allowDownload() else { return }
        enqueue([file])
    }

    /// 批量下载：排队一个个来，最多同时跑 2 个，避免被限流
    func download(_ files: [NetdiskFile]) {
        guard LicenseGate.allowDownload() else { return }
        enqueue(files)
    }

    private func enqueue(_ files: [NetdiskFile]) {
        let fresh = files.filter { file in
            !downloading.contains(file.id) && downloadedFile(named: file.name) == nil
        }
        guard !fresh.isEmpty else {
            ToastCenter.shared.show("这些都已经下过了")
            return
        }
        queue.append(contentsOf: fresh)
        if !running {
            running = true
            Task { await drain() }
        }
    }

    private func drain() async {
        while !queue.isEmpty {
            let batch = Array(queue.prefix(2))
            queue.removeFirst(min(2, queue.count))
            for file in batch {
                await downloadOne(file)
            }
        }
        running = false
    }

    private func downloadOne(_ file: NetdiskFile) async {
        guard !downloading.contains(file.id) else { return }
        downloading.insert(file.id)
        progress[file.id] = 0

        do {
            let url = try await NetdiskStore.shared.playbackURL(for: file)
            var headers = NetdiskConfigStore.shared.snapshot.headers(defaultUA: XunleiClient.webUA)
            for (key, value) in await NetdiskStore.shared.extraHeaders(for: file) {
                headers[key] = value
            }
            let local = try await fetch(url: url, fileName: file.name, headers: headers) { [weak self] ratio in
                Task { @MainActor in self?.progress[file.id] = ratio }
            }
            downloading.remove(file.id)
            progress[file.id] = 1

            let size = Int64(((try? FileManager.default.attributesOfItem(atPath: local.path))?[.size] as? NSNumber)?.int64Value ?? file.size)
            let record = Record(
                id: file.id,
                name: NetdiskNaming.displayName(file.name),
                size: size,
                fileName: local.lastPathComponent,
                finishedAt: Date(),
                isVideo: file.isVideo
            )
            records.removeAll { $0.id == file.id }
            records.insert(record, at: 0)
            done.insert(file.id)
            persist()
            ToastCenter.shared.show("已下载：\(record.name)")
        } catch is CancellationError {
            downloading.remove(file.id)
            progress[file.id] = nil
        } catch {
            downloading.remove(file.id)
            progress[file.id] = nil
            ToastCenter.shared.show("下载失败：\(error.localizedDescription)")
            BeansLogger.shared.log("网盘下载失败：\(error.localizedDescription)", level: .error)
        }
    }

    // MARK: - 删除 / 导出 / 导入

    func remove(_ ids: [String]) {
        for id in ids {
            guard let record = records.first(where: { $0.id == id }) else { continue }
            try? FileManager.default.removeItem(at: localURL(for: record))
            records.removeAll { $0.id == id }
        }
        persist()
    }

    func url(for id: String) -> URL? {
        guard let record = records.first(where: { $0.id == id }) else { return nil }
        let url = localURL(for: record)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 音频导入本地播放（进了本地曲库就跟网盘没关系了）
    func importToLibrary(_ ids: [String]) async {
        let urls = ids.compactMap { url(for: $0) }
        guard !urls.isEmpty else { return }
        let result = await LocalSongStore.shared.importDownloaded(urls: urls)
        ToastCenter.shared.show(result.added > 0 ? "已加入本地音乐 \(result.added) 首" : "本地已经有这些了")
    }

    // MARK: - 取文件

    /// 只落地、不记录（批量导出临时用）
    func save(url: URL, fileName: String, headers: [String: String]) async throws -> URL {
        try await fetch(url: url, fileName: fileName, headers: headers) { _ in }
    }

    /// 导出用：下过的直接给本机那份，没下过的先取下来，但不记进下载列表
    func localCopy(of file: NetdiskFile) async throws -> URL {
        if let existing = downloadedFile(named: file.name) { return existing }
        let url = try await NetdiskStore.shared.playbackURL(for: file)
        var headers = NetdiskConfigStore.shared.snapshot.headers(defaultUA: XunleiClient.webUA)
        for (key, value) in await NetdiskStore.shared.extraHeaders(for: file) {
            headers[key] = value
        }
        return try await fetch(url: url, fileName: file.name, headers: headers) { _ in }
    }

    private func fetch(url: URL, fileName: String, headers: [String: String] = [:], onProgress: @escaping (Double) -> Void) async throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var request = URLRequest(url: url)
        request.timeoutInterval = 180
        request.setValue(XunleiClient.downloadUserAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers where !key.isEmpty && !value.isEmpty {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let watcher = NetdiskProgressWatcher(onProgress: onProgress)
        let (temp, response) = try await URLSession.shared.download(for: request, delegate: watcher)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NetdiskError.http(http.statusCode, "")
        }
        let target = uniqueURL(for: fileName)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }

    private func uniqueURL(for fileName: String) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = directory.appendingPathComponent(fileName)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
            candidate = directory.appendingPathComponent(next)
            counter += 1
        }
        return candidate
    }

    // MARK: - 落盘

    private func persist() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let stored = try? JSONDecoder().decode([Record].self, from: data) else { return }
        // 文件被系统清掉或者手动删了的，记录也一起去掉
        records = stored.filter { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.fileName).path) }
        done = Set(records.map(\.id))
    }

    /// 老版本下过的文件没有记录，扫一遍目录补上，免得下完看不见
    private func adoptExistingFiles() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let list = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var known = Set(records.map(\.fileName))
        for url in list {
            guard !known.contains(url.lastPathComponent) else { continue }
            let ext = url.pathExtension.lowercased()
            guard NetdiskFormat.audio.contains(ext) || NetdiskFormat.video.contains(ext) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            records.append(Record(
                id: url.lastPathComponent,
                name: (url.lastPathComponent as NSString).deletingPathExtension,
                size: Int64(values?.fileSize ?? 0),
                fileName: url.lastPathComponent,
                finishedAt: values?.contentModificationDate ?? Date(),
                isVideo: NetdiskFormat.video.contains(ext)
            ))
            known.insert(url.lastPathComponent)
        }
        records.sort { $0.finishedAt > $1.finishedAt }
        persist()
    }
}

/// 下载进度：系统下载任务每写一块数据就回一次，换算成百分比
final class NetdiskProgressWatcher: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double) -> Void

    init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    /// 异步下载接口自己会挪临时文件，这里只需要满足协议
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}
