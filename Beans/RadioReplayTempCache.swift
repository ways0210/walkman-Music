import Foundation

/// 央广回听这类「只能整包下载、播放器不能在线流播」的节目，点播放时先落到这个临时区。
///
/// 跟「下载管理」里那些正式下载彻底分开：
/// - 不进下载列表、不占用户能看到的空间
/// - 冷启动直接清空，攒着没意义
/// - 同一个节目第二次点，直接读本地，不再下一遍
enum RadioReplayTempCache {
    static var directory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("BeansReplayTemp", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func fileURL(id: String, remote: URL) -> URL {
        let ext = remote.pathExtension.isEmpty ? "mp3" : remote.pathExtension
        let safe = id.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent("\(safe).\(ext)")
    }

    /// 临时区里已经有就直接给本地地址
    static func localURL(id: String, remote: URL) -> URL? {
        let url = fileURL(id: id, remote: remote)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 下到临时区，返回本地地址；失败返回 nil
    static func fetch(remote: URL, id: String) async -> URL? {
        let dest = fileURL(id: id, remote: remote)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        do {
            let (tmp, _) = try await URLSession.shared.download(from: remote)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    /// 冷启动清空
    static func purge() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files {
            try? fm.removeItem(at: file)
        }
    }
}
