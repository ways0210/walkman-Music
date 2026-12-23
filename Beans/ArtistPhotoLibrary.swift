import SwiftUI
import UIKit
import Combine

/// 本地上传的歌手写真（从相册选）：按歌手名存一份，不区分平台。
/// 同一个歌手的每首歌共用这组图，别的歌手不会串用；每个歌手最多 10 张。
final class ArtistPhotoLibrary: ObservableObject {
    static let shared = ArtistPhotoLibrary()
    static let maxPerArtist: Int = 24

    /// 变动计数：界面靠它刷新
    @Published private(set) var revision = 0

    private let root: URL
    private var cache: [String: [URL]] = [:]

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("ArtistPhotos", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: - 查询

    func photos(for artist: String) -> [URL] {
        let key = Self.folderKey(artist)
        guard !key.isEmpty else { return [] }
        if let cached = cache[key] { return cached }
        // 名字里可能带着「吉他：」这种职能前缀，先用清洗过的名字再试一次
        let stripped = Self.strippingRolePrefix(artist)
        if stripped != artist {
            let strippedKey = Self.folderKey(stripped)
            if !strippedKey.isEmpty, strippedKey != key {
                let found = listPhotos(folderKey: strippedKey)
                if !found.isEmpty {
                    cache[key] = found
                    return found
                }
            }
        }
        let direct = listPhotos(folderKey: key)
        if !direct.isEmpty {
            cache[key] = direct
            return direct
        }
        // 名字写法没完全对上（带括号、英文名、多打了空格）时，按主名字宽松再找一遍
        let loose = Self.looseKey(artist)
        if !loose.isEmpty {
            let folders = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            for name in folders.sorted() where !name.hasPrefix(".") {
                let candidate = Self.looseKey(name)
                guard !candidate.isEmpty else { continue }
                guard candidate == loose || candidate.contains(loose) || loose.contains(candidate) else { continue }
                let urls = listPhotos(folderKey: name)
                if !urls.isEmpty {
                    cache[key] = urls
                    return urls
                }
            }
        }
        cache[key] = []
        return []
    }

    private func listPhotos(folderKey key: String) -> [URL] {
        let folder = root.appendingPathComponent(key, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names
            .filter { !$0.hasPrefix(".") }
            .filter { Self.imageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted()
            .map { folder.appendingPathComponent($0) }
    }

    func count(for artist: String) -> Int {
        photos(for: artist).count
    }

    func totalCount() -> Int {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return folders.reduce(0) { partial, name in
            guard !name.hasPrefix(".") else { return partial }
            let path = root.appendingPathComponent(name, isDirectory: true).path
            let files = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            return partial + files.filter { !$0.hasPrefix(".") }.count
        }
    }

    func totalBytes() -> Int64 {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var total: Int64 = 0
        for name in folders where !name.hasPrefix(".") {
            let path = root.appendingPathComponent(name, isDirectory: true).path
            let files = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            for file in files where !file.hasPrefix(".") {
                let attrs = try? FileManager.default.attributesOfItem(atPath: path + "/" + file)
                total += (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            }
        }
        return total
    }

    func sizeText() -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalBytes())
    }

    // MARK: - 写入

    /// 把已经下到本机的图存进相册库（网络搜来的写真走这里，之后能在「本地写真」里单独删）
    @discardableResult
    func add(fileURLs: [URL], artist: String) -> Int {
        var images: [UIImage] = []
        for url in fileURLs {
            if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                images.append(image)
            }
        }
        return add(images: images, artist: artist)
    }

    /// 追加相册照片，最多补到 10 张，返回实际新增数量
    @discardableResult
    func add(images: [UIImage], artist: String) -> Int {
        let key = Self.folderKey(artist)
        guard !key.isEmpty, !images.isEmpty else { return 0 }
        let folder = root.appendingPathComponent(key, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var existing = photos(for: artist).count
        var added = 0
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        for image in images {
            guard existing + added < Self.maxPerArtist else { break }
            guard let data = Self.compressed(image) else { continue }
            let name = String(format: "photo-%013d-%02d.jpg", stamp + added, added)
            let target = folder.appendingPathComponent(name)
            guard (try? data.write(to: target)) != nil else { continue }
            added += 1
        }
        cache.removeValue(forKey: key)
        revision &+= 1
        return added
    }

    func delete(_ url: URL) {
        guard url.path.hasPrefix(root.path) else { return }
        try? FileManager.default.removeItem(at: url)
        cache.removeAll()
        revision &+= 1
    }

    @discardableResult
    func clearAll() -> Int64 {
        let before = totalBytes()
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        cache.removeAll()
        revision &+= 1
        return before
    }

    // MARK: - 备份与恢复
    // 写真图片是文件，不在 UserDefaults 里，不单独打包的话换机恢复后写真会全丢。

    /// 导出全部本地上传的写真：{ 歌手目录名: [压缩后的 base64 图片] }
    func exportForBackup() -> [String: [String]] {
        var result: [String: [String]] = [:]
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in folders.sorted() where !name.hasPrefix(".") {
            var files: [String] = []
            for url in listPhotos(folderKey: name) {
                guard let data = try? Data(contentsOf: url),
                      let image = UIImage(data: data),
                      let jpeg = Self.backupCompressed(image) else { continue }
                files.append(jpeg.base64EncodedString())
            }
            if !files.isEmpty { result[name] = files }
        }
        return result
    }

    func restoreFromBackup(_ payload: [String: Any]) {
        var restored = 0
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        for (folderName, value) in payload {
            guard let list = value as? [String] else { continue }
            let key = Self.folderKey(folderName)
            guard !key.isEmpty else { continue }
            let folder = root.appendingPathComponent(key, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (index, base64) in list.enumerated() {
                guard let data = Data(base64Encoded: base64), UIImage(data: data) != nil else { continue }
                let name = String(format: "restored-%013d-%02d.jpg", stamp, index)
                guard (try? data.write(to: folder.appendingPathComponent(name))) != nil else { continue }
                restored += 1
            }
        }
        cache.removeAll()
        revision &+= 1
        BeansLogger.shared.log("恢复本地上传写真 \(restored) 张", level: .info)
    }

    /// 备份用的压缩：长边压到 1400，够看但不会把备份撑到几百兆
    private static func backupCompressed(_ image: UIImage) -> Data? {
        let maxSide: CGFloat = 1400
        let size = image.size
        guard size.width > 1, size.height > 1 else { return image.jpegData(compressionQuality: 0.7) }
        let scale = min(1, maxSide / max(size.width, size.height))
        guard scale < 1 else { return image.jpegData(compressionQuality: 0.7) }
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.7)
    }

    // MARK: - 内部

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic"]

    /// 歌手名当目录名：去掉分隔符、压掉空格，统一小写，保证同一歌手永远落到同一个目录
    static func folderKey(_ artist: String) -> String {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "" }
        let cleaned = trimmed
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
        return cleaned.isEmpty ? "" : cleaned
    }

    /// 「吉他：吴余涛」→「吴余涛」：冒号前面是职能，不是名字
    static func strippingRolePrefix(_ artist: String) -> String {
        for mark in ["：", ":"] {
            if let range = artist.range(of: mark) {
                let head = artist[artist.startIndex..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let tail = artist[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty, head.count <= 6 {
                    return tail
                }
            }
        }
        return artist
    }

    /// 宽松比对用的名字：去掉括号里的内容、空格和大小写差异
    static func looseKey(_ artist: String) -> String {
        var text = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for pair in [("（", "）"), ("(", ")"), ("【", "】"), ("[", "]")] {
            while let start = text.range(of: pair.0),
                  let end = text.range(of: pair.1, range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        text = text.replacingOccurrences(of: " ", with: "")
        text = text.replacingOccurrences(of: "　", with: "")
        return text.isEmpty ? "" : text
    }

    /// 大图压到长边 2200 以内，够全屏壁纸用，又不至于把沙盒撑大
    private static func compressed(_ image: UIImage) -> Data? {
        let maxSide: CGFloat = 2200
        let longest = max(image.size.width, image.size.height)
        var target = image
        if longest > maxSide {
            let scale = maxSide / longest
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: size)
            target = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return target.jpegData(compressionQuality: 0.9)
    }
}