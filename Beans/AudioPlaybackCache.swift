import CryptoKit
import Foundation

// MARK: - 播放音频缓存

/// 听过的歌把音频存进 Application Support/BeansAudioCache，
/// 下次切回来（包括 App 被划掉重开）直接播本地文件，不用再找音源。
enum AudioPlaybackCache {
    /// 存在 Application Support 里，不再放 Library/Caches。
    /// 放 Caches 的时候，App 被系统回收、或者用户点「试听缓存清理」，
    /// 文件很容易就没了，重开 App 又得重新去找音源。
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BeansAudioCache", isDirectory: true)
    }

    /// 旧版本放在 Caches 里的缓存目录，读的时候顺手续一下，不让老文件白费。
    private static var legacyDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansAudioCache", isDirectory: true)
    }

    /// 缓存键只跟「这首歌 + 音频版本」有关。
    /// 以前把音源偏好、官方/第三方音质都拼进键里，只要设置动一下，
    /// 之前缓存好的文件就全部对不上号，看起来就像「根本没读缓存」。
    static func variantTag() -> String {
        "audio2"
    }

    /// 缓存键：歌曲身份 + 当前音质偏好，换音质不会拿错文件。
    static func key(song: Song, variant: String) -> String {
        let raw = "\(song.identityKey)|\(variant)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 这份缓存是从哪儿来的：官方地址，还是某个第三方音源。
    /// 选「第三方」的时候如果缓存是官方拉下来的，就不能拿它冒充第三方。
    enum Origin: Equatable {
        case official
        case thirdParty(String)
        case unknown

        var tag: String {
            switch self {
            case .official: return "official"
            case .thirdParty(let name): return "third:" + name
            case .unknown: return ""
            }
        }

        init(tag: String) {
            if tag == "official" {
                self = .official
            } else if tag.hasPrefix("third:") {
                self = .thirdParty(String(tag.dropFirst("third:".count)))
            } else {
                self = .unknown
            }
        }
    }

    static func origin(key: String) -> Origin {
        let file = directory.appendingPathComponent(key).appendingPathExtension("origin")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return .unknown }
        return Origin(tag: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func writeOrigin(_ origin: Origin, key: String) {
        let dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(key).appendingPathExtension("origin")
        try? origin.tag.write(to: file, atomically: true, encoding: .utf8)
    }

    static func cachedFile(key: String) -> URL? {
        if let file = findFile(key: key, in: directory) { return file }
        // 老版本的缓存：命中就搬到新目录，之后就一直能用
        if let legacy = findFile(key: key, in: legacyDirectory) {
            let target = directory.appendingPathComponent(legacy.lastPathComponent)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if (try? FileManager.default.moveItem(at: legacy, to: target)) != nil {
                return target
            }
            return legacy
        }
        return nil
    }

    private static func findFile(key: String, in dir: URL) -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        guard let file = files.first(where: { $0.deletingPathExtension().lastPathComponent == key }) else { return nil }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        // 太小的多半是半截文件，宁可重新解析
        guard size > 96 * 1024 else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return file
    }

    /// 后台把远程音频抓下来存成本地文件，失败就悄悄放弃。
    static func store(remote: URL, key: String, origin: Origin = .unknown) async {
        let dir = directory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if cachedFile(key: key) != nil {
                if origin != .unknown { writeOrigin(origin, key: key) }
                return
            }
            let rawExt = remote.pathExtension.lowercased()
            let ext = ["mp3", "m4a", "aac", "flac", "wav", "ogg"].contains(rawExt) ? rawExt : "mp3"
            let target = dir.appendingPathComponent(key).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: target.path) { return }
            // 很多音源 CDN 会看 UA，裸请求容易被当成爬虫直接返回 403，
            // 那样缓存永远存不下来，重开 App 就只能重新解析。
            var request = URLRequest(url: remote)
            request.timeoutInterval = 30
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                forHTTPHeaderField: "User-Agent"
            )
            let (temp, response) = try await URLSession.shared.download(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300 ~= http.statusCode) {
                try? FileManager.default.removeItem(at: temp)
                return
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: temp.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            // 太大的无损文件不进缓存，免得把缓存吃满
            guard size > 96 * 1024, size < 48 * 1024 * 1024 else {
                try? FileManager.default.removeItem(at: temp)
                return
            }
            if FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.removeItem(at: target)
            }
            try FileManager.default.moveItem(at: temp, to: target)
            if origin != .unknown { writeOrigin(origin, key: key) }
        } catch {
            return
        }
    }

    /// 下载成功后顺手给播放缓存留一份：
    /// 明明能下载成功、播放却一直转圈的时候，这份文件能让这首歌秒开。
    static func importFile(_ file: URL, key: String, origin: Origin) {
        let dir = directory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard cachedFile(key: key) == nil else { return }
            let rawExt = file.pathExtension.lowercased()
            let ext = ["mp3", "m4a", "aac", "flac", "wav", "ogg"].contains(rawExt) ? rawExt : "mp3"
            let target = dir.appendingPathComponent(key).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.removeItem(at: target)
            }
            try FileManager.default.copyItem(at: file, to: target)
            writeOrigin(origin, key: key)
        } catch {
            return
        }
    }

    static func remove(key: String) {
        if let file = cachedFile(key: key) {
            try? FileManager.default.removeItem(at: file)
        }
        let originFile = directory.appendingPathComponent(key).appendingPathExtension("origin")
        try? FileManager.default.removeItem(at: originFile)
    }
}