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
    /// 当前正在用哪条线路，界面可以顺手显示出来
    @Published var channelLabel = ""

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL, Error>?
    private var destination: URL?

    private override init() {
        super.init()
        let config = URLSessionConfiguration.default
        // 18 秒内一点数据都不来就换线路，避免卡在 0% 一动不动
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 900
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
    /// 所以先把直连和几条公共加速线路一起探一遍，谁先有数据就先走谁：
    /// 开着代理时直连最快，不开代理时加速线路先回来，两条路都不用手动开关。
    func download(assetURL: URL, version: String) async throws -> URL {
        cancelQuietly()
        let dir = Self.packetsDirectory
        Self.prunePackets(keeping: 2)
        destination = dir.appendingPathComponent("随身听-\(version)-unsigned.ipa")

        progress = -1
        isDownloading = true
        channelLabel = "正在选择线路…"
        state = .downloading(progress: -1)

        var lastError: Error = URLError(.cannotConnectToHost)
        let channels = await Self.orderedChannels(for: assetURL)
        for (name, candidate) in channels {
            if Task.isCancelled { throw CancellationError() }
            do {
                channelLabel = name
                let url = try await run(candidate)
                isDownloading = false
                channelLabel = ""
                state = .finished(fileURL: url)
                return url
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                // 换线路重来，进度条回到起点，避免停在 90% 让人以为卡住
                progress = -1
                isDownloading = true
                state = .downloading(progress: -1)
            }
        }
        isDownloading = false
        channelLabel = ""
        state = .failed(message: lastError.localizedDescription)
        throw lastError
    }

    /// 直连 + 公共加速前缀，名字只是给人看的
    private static func directAndMirrors(for assetURL: URL) -> [(String, URL)] {
        var list: [(String, URL)] = [("直连", assetURL)]
        let absolute = assetURL.absoluteString
        let mirrors: [(String, String)] = [
            ("加速 A", "https://ghfast.top/"),
            ("加速 B", "https://gh-proxy.com/"),
            ("加速 C", "https://ghproxy.net/"),
            ("加速 D", "https://github.moeyy.xyz/"),
            ("加速 E", "https://gh.llkk.cc/")
        ]
        for (name, prefix) in mirrors {
            guard let url = URL(string: prefix + absolute) else { continue }
            list.append((name, url))
        }
        return list
    }

    /// 并发探一遍：每条线路只取开头 1KB，谁先有数据就排在前面；
    /// 探测全失败的再按原始顺序兜底，保证最后还是会把每条都试到。
    private static func orderedChannels(for assetURL: URL) async -> [(String, URL)] {
        let candidates = directAndMirrors(for: assetURL)
        var winners: [Int] = []
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, item) in candidates.enumerated() {
                group.addTask { (index, await probe(item.1)) }
            }
            for await (index, ok) in group {
                if ok { winners.append(index) }
                if winners.count >= 3 { group.cancelAll() }
            }
        }
        var ordered = winners.map { candidates[$0] }
        for (index, item) in candidates.enumerated() where !winners.contains(index) {
            ordered.append(item)
        }
        return ordered
    }

    /// 只确认「连得上、有数据流动」，拿到 1KB 就断开，不会把整个包拉下来
    private static func probe(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        request.setValue("Sushenting/\(UpdateChecker.displayVersion)", forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
            var received = 0
            for try await _ in bytes {
                received += 1
                if received >= 1024 { break }
            }
            return received > 0
        } catch {
            return false
        }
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
