import Foundation
import Combine

// MARK: - 新版 IPA 自动下载（下载到临时目录后直接交给系统分享）

/// 下载状态：用于展示进度与结果
enum IPADownloadState {
    case idle
    case downloading(progress: Double)   // 0...1；-1 表示未知大小，显示不定进度
    case finished(fileURL: URL)
    case failed(message: String)
}

final class IPADownloader: NSObject, ObservableObject {
    static let shared = IPADownloader()

    @Published var state: IPADownloadState = .idle
    @Published var progress: Double = 0
    @Published var isDownloading = false

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL, Error>?
    private var destination: URL?

    private override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 600
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }

    /// 更新包统一放「文件」App 里能看到的「更新包」目录，只保留最近两个，方便退回上一版
    static var packetsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("更新包", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 下载指定版本 IPA，返回本地文件 URL。新包落盘前会把更早的包清掉，只留「当前 + 上一个」。
    /// GitHub 的资源域名（objects.githubusercontent.com）在国内经常直连不通，
    /// 所以直连失败后会依次换公共加速前缀再试，用户不用自己来回开关代理。
    func download(assetURL: URL, version: String) async throws -> URL {
        cancelQuietly()
        let dir = Self.packetsDirectory
        Self.prunePackets(keeping: 2)
        destination = dir.appendingPathComponent("随身听-\(version)-unsigned.ipa")

        progress = 0
        isDownloading = true
        state = .downloading(progress: 0)

        var lastError: Error = URLError(.cannotConnectToHost)
        for candidate in Self.channels(for: assetURL) {
            if Task.isCancelled { throw CancellationError() }
            do {
                let url = try await run(candidate)
                isDownloading = false
                state = .finished(fileURL: url)
                return url
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                // 换线路重来，进度条回到起点，避免停在 90% 让人以为卡住
                progress = 0
                isDownloading = true
                state = .downloading(progress: 0)
            }
        }
        isDownloading = false
        state = .failed(message: lastError.localizedDescription)
        throw lastError
    }

    /// 下载线路：直连优先，再接公共 GitHub 加速前缀
    private static func channels(for assetURL: URL) -> [URL] {
        var list = [assetURL]
        let absolute = assetURL.absoluteString
        for prefix in ["https://gh-proxy.com/", "https://ghfast.top/"] {
            guard let url = URL(string: prefix + absolute) else { continue }
            list.append(url)
        }
        return list
    }

    private func run(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let t = session?.downloadTask(with: url)
            task = t
            t?.resume()
        }
    }

    /// 只保留最近 count 个包（新的还没写进来，所以先留 count-1 个旧的）
    private static func prunePackets(keeping count: Int) {
        let dir = packetsDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let ipas = files
            .filter { $0.pathExtension.lowercased() == "ipa" }
            .sorted { lhs, rhs in
                let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return left > right
            }
        for url in ipas.dropFirst(max(0, count - 1)) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func cancelQuietly() {
        task?.cancel()
        task = nil
        continuation?.resume(throwing: CancellationError())
        continuation = nil
        isDownloading = false
        state = .idle
    }
}

extension IPADownloader: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            progress = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        } else {
            progress = -1
        }
        state = .downloading(progress: progress)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let dest = destination else { return }
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
            isDownloading = false
            continuation?.resume(returning: dest)
            continuation = nil
            state = .finished(fileURL: dest)
        } catch {
            isDownloading = false
            continuation?.resume(throwing: error)
            continuation = nil
            state = .failed(message: error.localizedDescription)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        guard let continuation else { return }
        isDownloading = false
        self.continuation = nil
        state = .failed(message: error.localizedDescription)
        continuation.resume(throwing: error)
    }
}
