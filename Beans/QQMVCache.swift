import AVFoundation
import Foundation

/// QQ 音乐视频的一个切片：可能指向同一 .ts 文件的不同字节区间
struct QQMVSegment {
    let url: URL
    /// 该段在文件里的起始字节；nil 表示从文件开头算
    let offset: Int64?
    /// 该段长度；nil 表示一直到文件结尾
    let length: Int64?
}

/// QQ 音乐的 MV 是「一个几十 MB 的 .ts 文件被按字节切成几十段」的伪 HLS。
/// 把这套 m3u8 直接交给 AVPlayer，经常只出声不出画。
/// 这里按切片清单把整段视频抓到本地，播放器就当普通文件读，画面就稳了。
/// 同一个 vid 只下一次，第二次点开直接秒播。
final class QQMVCache {
    static let shared = QQMVCache()

    private static let chunk: Int64 = 4 * 1024 * 1024
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private let folder: URL
    private let maxTotalBytes: Int64 = 1500 * 1024 * 1024

    private init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("QQMVCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: 读缓存

    /// 本地已经存好的整段视频（.ts 或转好的 .mp4）
    func cachedVideo(vid: String) -> URL? {
        guard safe(vid) else { return nil }
        let mp4 = folder.appendingPathComponent("\(vid).mp4")
        if let size = fileSize(mp4), size > 100_000 { return mp4 }
        let ts = folder.appendingPathComponent("\(vid).ts")
        if let size = fileSize(ts), size > 500_000 { return ts }
        return nil
    }

    func remove(vid: String) {
        guard safe(vid) else { return }
        for ext in ["ts", "mp4", "part"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(vid).\(ext)"))
        }
    }

    // MARK: 下载

    /// 按切片清单把整段视频拉到本地。progress 在后台线程回调 0~1。
    func download(vid: String, segments: [QQMVSegment], progress: @escaping (Double) -> Void) async -> URL? {
        guard safe(vid), !segments.isEmpty else { return nil }
        if let hit = cachedVideo(vid: vid) {
            progress(1)
            return hit
        }
        return await perform(vid: vid, segments: segments, progress: progress)
    }

    private func perform(vid: String, segments: [QQMVSegment], progress: @escaping (Double) -> Void) async -> URL? {
        let part = folder.appendingPathComponent("\(vid).part")
        try? FileManager.default.removeItem(at: part)
        FileManager.default.createFile(atPath: part.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: part) else { return nil }

        let expected = segments.reduce(Int64(0)) { total, seg in total + max(seg.length ?? 0, 0) }
        var written: Int64 = 0
        var failed = false

        for segment in segments {
            if failed { break }
            var offset = segment.offset ?? 0
            let end = segment.length.map { offset + $0 }
            var received: Int64 = 0
            while true {
                if let end, offset >= end { break }
                var request = URLRequest(url: segment.url)
                request.timeoutInterval = 30
                request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
                let upper = min(offset + Self.chunk - 1, (end ?? Int64.max) - 1)
                request.setValue("bytes=\(offset)-\(upper)", forHTTPHeaderField: "Range")
                do {
                    let (data, response) = try await URLSession.shared.data(for: request)
                    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        failed = true
                        break
                    }
                    if data.isEmpty { break }
                    try handle.write(contentsOf: data)
                    received += Int64(data.count)
                    written += Int64(data.count)
                    offset += Int64(data.count)
                    if expected > 0 {
                        progress(min(0.999, Double(written) / Double(expected)))
                    }
                    if http.statusCode == 200 { break }
                    if data.count < Int(Self.chunk) { break }
                } catch {
                    failed = true
                    break
                }
            }
            if received == 0 { failed = true }
        }

        try? handle.close()

        if failed || written < 200_000 {
            try? FileManager.default.removeItem(at: part)
            return nil
        }
        let final = folder.appendingPathComponent("\(vid).ts")
        try? FileManager.default.removeItem(at: final)
        do {
            try FileManager.default.moveItem(at: part, to: final)
        } catch {
            try? FileManager.default.removeItem(at: part)
            return nil
        }
        progress(1)
        trim(keeping: vid)
        return final
    }

    /// 万一系统打不开 .ts，就流拷贝成 mp4 再播（不重新编码，几秒钟）
    func remux(_ ts: URL, vid: String) async -> URL? {
        guard safe(vid) else { return nil }
        let asset = AVURLAsset(url: ts)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return nil }
        let out = folder.appendingPathComponent("\(vid).mp4")
        try? FileManager.default.removeItem(at: out)
        do {
            try await session.export(to: out, as: .mp4)
        } catch {
            return nil
        }
        guard let size = fileSize(out), size > 100_000 else { return nil }
        return out
    }

    // MARK: 清理

    private func trim(keeping vid: String) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return }

        var entries: [(url: URL, date: Date, size: Int64)] = []
        for url in items {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            if name == vid { continue }
            entries.append((url, values.contentModificationDate ?? .distantPast, Int64(values.fileSize ?? 0)))
        }
        let now = Date()
        for entry in entries where now.timeIntervalSince(entry.date) > 3 * 24 * 3600 {
            try? FileManager.default.removeItem(at: entry.url)
        }
        entries.removeAll { now.timeIntervalSince($0.date) > 3 * 24 * 3600 }

        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if total <= maxTotalBytes { break }
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    // MARK: 小工具

    private func safe(_ vid: String) -> Bool {
        !vid.isEmpty && vid.count <= 40 && vid.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private func fileSize(_ url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return nil }
        return Int64(size)
    }
}