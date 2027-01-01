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

    // MARK: - 缓存上限（只管听歌时自动存下的音频）

    /// 歌曲缓存上限（MB）。默认 2 GB，存满了按最久没听过的先删。
    static let limitDefaultsKey = "beans.audioCache.limitMB"
    static let defaultLimitMB = 2048
    /// 可选档位：512 MB / 1 GB / 2 GB / 4 GB / 6 GB / 8 GB
    static let limitOptionsMB = [512, 1024, 2048, 4096, 6144, 8192]

    static var limitMB: Int {
        get {
            if UserDefaults.standard.object(forKey: limitDefaultsKey) == nil { return defaultLimitMB }
            return UserDefaults.standard.integer(forKey: limitDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: limitDefaultsKey) }
    }

    static var limitBytes: Int64 { Int64(max(0, limitMB)) * 1024 * 1024 }

    static func limitText(_ mb: Int) -> String {
        mb % 1024 == 0 ? "\(mb / 1024) GB" : "\(mb) MB"
    }

    /// 歌曲缓存当前占用（字节），不算 .origin 旁注文件。
    static func currentSize() -> Int64 {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for item in items where item.pathExtension.lowercased() != "origin" {
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.fileSize ?? 0)
        }
        return total
    }

    private static let limitQueue = DispatchQueue(label: "beans.audioCache.limit", qos: .utility)

    /// 超出上限就把「最久没听过」的先删掉（按文件最后被读到的修改时间排）。
    /// 一次删到上限的九成，免得每存一首歌都要重新扫一遍目录。
    static func enforceLimit() {
        let limit = limitBytes
        guard limit > 0 else { return }
        limitQueue.async {
            let manager = FileManager.default
            let dir = directory
            guard let items = try? manager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            var entries: [(url: URL, size: Int64, used: Date)] = []
            var total: Int64 = 0
            for item in items where item.pathExtension.lowercased() != "origin" {
                let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard values?.isRegularFile == true else { continue }
                let size = Int64(values?.fileSize ?? 0)
                entries.append((item, size, values?.contentModificationDate ?? .distantPast))
                total += size
            }
            guard total > limit else { return }
            let target = limit - limit / 10
            for entry in entries.sorted(by: { $0.used < $1.used }) {
                if total <= target { break }
                let key = entry.url.deletingPathExtension().lastPathComponent
                try? manager.removeItem(at: entry.url)
                try? manager.removeItem(at: dir.appendingPathComponent(key).appendingPathExtension("origin"))
                total -= entry.size
            }
        }
    }

    /// 命中缓存就把文件的修改时间刷成现在，缓存上限靠它判断「最久没听过」。
    private static func markUsed(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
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
        if let file = findFile(key: key, in: directory) {
            markUsed(file)
            return file
        }
        // 老版本的缓存：命中就搬到新目录，之后就一直能用
        if let legacy = findFile(key: key, in: legacyDirectory) {
            let target = directory.appendingPathComponent(legacy.lastPathComponent)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if (try? FileManager.default.moveItem(at: legacy, to: target)) != nil {
                markUsed(target)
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
            // 新存进来一首，顺手看看超没超上限
            enforceLimit()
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
            enforceLimit()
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