import AVFoundation
import Foundation

/// QQ 音乐的 MV 地址是「一个 .ts 文件按字节切成几十段」的伪 HLS，
/// 直接把这种清单交给播放器，经常只出声不出画。
/// 这里做一层代理：播放器向我们要清单和分片，我们按真实地址、按字节区间取回来喂给它，
/// 边播边取，不落盘，所以不会占手机空间。
final class QQMVProxy: NSObject {
    static let shared = QQMVProxy()

    private let schemeName = "beansmv"
    private let workQueue = DispatchQueue(label: "beans.mv.proxy")
    private let lock = NSLock()
    private var playlists: [String: [QQMVSegment]] = [:]

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    /// 给这条 MV 做一个走代理的播放资源
    func makeAsset(split: QQMVSplit, vid: String) -> AVURLAsset? {
        guard !vid.isEmpty, let url = URL(string: "\(schemeName)://qq/\(vid)/index.m3u8") else { return nil }
        lock.lock()
        playlists[vid] = split.segments
        if playlists.count > 16 {
            for key in Array(playlists.keys).dropLast(16) { playlists.removeValue(forKey: key) }
        }
        lock.unlock()
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: workQueue)
        return asset
    }

    private func segments(for key: String) -> [QQMVSegment]? {
        lock.lock()
        defer { lock.unlock() }
        return playlists[key]
    }
}

extension QQMVProxy: AVAssetResourceLoaderDelegate {
    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitFor loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let url = loadingRequest.request.url, url.scheme?.lowercased() == schemeName else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2 else { return false }
        let key = parts[0]
        let tail = parts[1]
        guard let segments = segments(for: key) else { return false }

        if tail == "index.m3u8" {
            servePlaylist(segments, key: key, request: loadingRequest)
            return true
        }
        guard let index = Int(tail), index >= 0, index < segments.count else {
            loadingRequest.finishLoading(with: NSError(domain: "QQMVProxy", code: 404))
            return true
        }
        serveSegment(segments[index], request: loadingRequest)
        return true
    }

    /// 给播放器一份「每段一个地址」的正常清单，绕开字节区间写法
    private func servePlaylist(_ segments: [QQMVSegment], key: String, request: AVAssetResourceLoadingRequest) {
        let longest = segments.map { $0.duration }.max() ?? 10
        var body = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        body += "#EXT-X-TARGETDURATION:\(max(Int(ceil(longest)), 1))\n"
        body += "#EXT-X-MEDIA-SEQUENCE:0\n"
        for (index, segment) in segments.enumerated() {
            body += "#EXTINF:\(String(format: "%.3f", max(segment.duration, 0.5))),\n"
            body += "\(schemeName)://qq/\(key)/\(index)\n"
        }
        body += "#EXT-X-ENDLIST\n"

        guard let data = body.data(using: .utf8) else {
            request.finishLoading(with: NSError(domain: "QQMVProxy", code: 500))
            return
        }
        if let info = request.contentInformationRequest {
            info.contentType = "application/vnd.apple.mpegurl"
            info.isByteRangeAccessSupported = false
            info.contentLength = Int64(data.count)
        }
        request.dataRequest?.respond(with: data)
        request.finishLoading()
    }

    /// 按真实地址和字节区间把这一段数据取回来交给播放器
    private func serveSegment(_ segment: QQMVSegment, request: AVAssetResourceLoadingRequest) {
        if let info = request.contentInformationRequest {
            info.contentType = "video/mp2t"
            info.isByteRangeAccessSupported = false
            if let length = segment.length { info.contentLength = length }
        }
        var urlRequest = URLRequest(url: segment.url)
        urlRequest.timeoutInterval = 30
        urlRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let offset = segment.offset, let length = segment.length, length > 0 {
            urlRequest.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
        }
        let task = URLSession.shared.dataTask(with: urlRequest) { data, _, error in
            guard let dataRequest = request.dataRequest else { return }
            self.workQueue.async {
                if let error {
                    request.finishLoading(with: error)
                    return
                }
                guard let data, !data.isEmpty else {
                    request.finishLoading(with: NSError(domain: "QQMVProxy", code: 500))
                    return
                }
                dataRequest.respond(with: data)
                request.finishLoading()
            }
        }
        task.resume()
    }
}