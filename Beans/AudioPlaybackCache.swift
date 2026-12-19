import CryptoKit
import Foundation

// MARK: - 播放音频缓存

/// 听过的歌把音频存进 Library/Caches/BeansAudioCache，
/// 下次切回来直接播本地文件，不用再找音源；「试听缓存清理」会把它一起清掉。
enum AudioPlaybackCache {
    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansAudioCache", isDirectory: true)
    }

    /// 当前音源 / 音质偏好的标签，缓存键靠它区分，换了偏好不会串文件。
    static func variantTag() -> String {
        [
            PlaybackSourcePreference.current.rawValue,
            NetworkAudioQuality.officialPreferred.rawValue,
            NetworkAudioQuality.thirdPartyPreferred.rawValue
        ].joined(separator: "-")
    }

    /// 缓存键：歌曲身份 + 当前音质偏好，换音质不会拿错文件。
    static func key(song: Song, variant: String) -> String {
        let raw = "\(song.identityKey)|\(variant)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func cachedFile(key: String) -> URL? {
        let dir = directory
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
    static func store(remote: URL, key: String) async {
        let dir = directory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if cachedFile(key: key) != nil { return }
            let ext = remote.pathExtension.isEmpty ? "mp3" : remote.pathExtension.lowercased()
            let target = dir.appendingPathComponent(key).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: target.path) { return }
            let (temp, response) = try await URLSession.shared.download(from: remote)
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
        } catch {
            return
        }
    }

    static func remove(key: String) {
        if let file = cachedFile(key: key) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}