import Foundation
import CryptoKit
import UIKit

/// 台标图片缓存：内存 + 磁盘。
///
/// 之前台卡片用的是 AsyncImage，它不带任何持久缓存，于是每次冷启动三百多个台的
/// 台标都要从头下一遍，列表一路白框、还占着网络。这里按台标地址落一份到磁盘，
/// 第二次启动直接命中，只补真正缺的那几个。
final class LiveLogoCache {
    static let shared = LiveLogoCache()

    private let memory = NSCache<NSURL, UIImage>()
    private let queue = DispatchQueue(label: "com.beans.music.live-logo", qos: .utility)

    /// 台标落盘目录，跟封面缓存分开放，清封面缓存不会顺手把台标一起清了
    private let directory: URL = {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = root.appendingPathComponent("BeansLiveLogoFiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 12
        config.urlCache = URLCache(memoryCapacity: 4 * 1024 * 1024,
                                   diskCapacity: 32 * 1024 * 1024,
                                   diskPath: "BeansLiveLogoCache")
        return URLSession(configuration: config)
    }()

    private init() {
        memory.countLimit = 800
        memory.totalCostLimit = 32 * 1024 * 1024
    }

    private func fileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name)
    }

    /// 同步查：先内存，再磁盘。只读已有的，绝不发网络，好让列表首帧就能出图。
    func cached(_ url: URL?) -> UIImage? {
        guard let url else { return nil }
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        let file = fileURL(for: url)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: url as NSURL, cost: data.count)
        return image
    }

    /// 缓存里没有才真的去下，下完落盘。
    func load(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 12
        guard let (data, response) = try? await session.data(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 { return nil }
        guard let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: url as NSURL, cost: data.count)
        let file = fileURL(for: url)
        queue.async {
            try? data.write(to: file, options: .atomic)
        }
        return image
    }
}
