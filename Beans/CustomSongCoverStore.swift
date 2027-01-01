import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum CustomCoverMediaKind: Equatable {
    case image
    case gif
    case video
}

enum CustomCoverMedia {
    static func kind(for url: URL) -> CustomCoverMediaKind {
        if url.pathExtension.lowercased() == "gif" {
            return .gif
        }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .movie) {
            return .video
        }
        return .image
    }

    static func usesAnimatedRenderer(for url: URL?) -> Bool {
        guard let url, url.isFileURL else { return false }
        switch kind(for: url) {
        case .gif, .video: return true
        case .image: return false
        }
    }

    static func previewImage(at url: URL) -> UIImage? {
        switch kind(for: url) {
        case .image, .gif:
            return UIImage(contentsOfFile: url.path)
        case .video:
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            return try? UIImage(cgImage: generator.copyCGImage(at: .zero, actualTime: nil))
        }
    }

    /// System media surfaces expect square artwork. Normalize video frames before handing them
    /// to Now Playing so portrait source dimensions do not leak into the compact artwork layout.
    static func systemArtworkImage(at url: URL) -> UIImage? {
        guard let source = previewImage(at: url) else { return nil }
        let normalized = normalizedImage(source)
        let sourceSize = normalized.size
        guard sourceSize.width > 0, sourceSize.height > 0 else { return normalized }

        let side = min(max(sourceSize.width, sourceSize.height), 1600)
        let targetSize = CGSize(width: side, height: side)
        let scale = max(targetSize.width / sourceSize.width, targetSize.height / sourceSize.height)
        let drawSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let origin = CGPoint(
            x: (targetSize.width - drawSize.width) / 2,
            y: (targetSize.height - drawSize.height) / 2
        )
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            normalized.draw(in: CGRect(origin: origin, size: drawSize))
        }
    }

    private static func normalizedImage(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    static func animatedGIF(at url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return UIImage(contentsOfFile: url.path) }

        let frameLimit = min(count, 120)
        var images: [UIImage] = []
        var duration: TimeInterval = 0
        for index in 0..<frameLimit {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            images.append(UIImage(cgImage: cgImage))
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue
                ?? 0.08
            duration += max(delay, 0.04)
        }
        guard !images.isEmpty else { return nil }
        return UIImage.animatedImage(with: images, duration: max(duration, 0.08 * Double(images.count)))
    }
}

final class CustomSongCoverStore: ObservableObject {
    static let shared = CustomSongCoverStore()

    @Published private(set) var revision = 0

    private struct Entry: Codable, Equatable {
        let filename: String
        let sourceCoverURL: String?
        let videoAudioEnabled: Bool?
    }

    private let legacyDefaultsKey = "beans.player.customSongCovers.v1"
    private let defaultsKey = "beans.player.customSongCovers.v2"
    private let directory: URL
    private var entries: [String: Entry]
    /// 列表每行的 body 都会问一次「这张封面是不是自定义的 / 有没有本地文件」。
    /// 原来每次都去磁盘 stat + 线性扫全表，一屏几十行、每帧一次，滑起来就卡。
    /// 这里把答案留在内存，只有增删改的时候才清掉重算。
    private var storedFileCache: [String: Bool] = [:]
    private var sourceLookupCache: [String: String] = [:]
    private var directoryFiles: Set<String>?

    private init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansCustomSongCovers", isDirectory: true)
        entries = Self.loadEntries(defaultsKey: defaultsKey, legacyDefaultsKey: legacyDefaultsKey)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        pruneMissingFiles()
    }

    private func invalidateCoversCache() {
        storedFileCache.removeAll()
        sourceLookupCache.removeAll()
        directoryFiles = nil
    }

    private var knownFiles: Set<String> {
        if let directoryFiles { return directoryFiles }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let set = Set(names)
        directoryFiles = set
        return set
    }

    // MARK: - 备份与恢复（自选封面/写真也是文件，要跟着备份走）

    func exportForBackup() -> [[String: String]] {
        var result: [[String: String]] = []
        for (key, entry) in entries {
            let url = directory.appendingPathComponent(entry.filename)
            guard let data = try? Data(contentsOf: url) else { continue }
            result.append([
                "songKey": key,
                "filename": entry.filename,
                "sourceURL": entry.sourceCoverURL ?? "",
                "data": data.base64EncodedString(),
            ])
        }
        return result
    }

    func restoreFromBackup(_ payload: [[String: Any]]) {
        var restored = 0
        var merged = entries
        for item in payload {
            guard let songKey = item["songKey"] as? String,
                  let filename = item["filename"] as? String,
                  let base64 = item["data"] as? String,
                  let data = Data(base64Encoded: base64) else { continue }
            let target = directory.appendingPathComponent(filename)
            guard (try? data.write(to: target)) != nil else { continue }
            let source = (item["sourceURL"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            merged[songKey] = Entry(filename: filename, sourceCoverURL: source, videoAudioEnabled: nil)
            restored += 1
        }
        entries = merged
        persist()
        revision &+= 1
        BeansLogger.shared.log("恢复自选封面/写真 \(restored) 个", level: .info)
    }

    func url(for song: Song?) -> URL? {
        guard let song, var entry = entries[song.identityKey] else { return nil }
        let url = directory.appendingPathComponent(entry.filename)
        guard knownFiles.contains(entry.filename) else { return nil }
        if entry.sourceCoverURL == nil, let sourceCoverURL = song.coverURL?.absoluteString {
            entry = Entry(
                filename: entry.filename,
                sourceCoverURL: sourceCoverURL,
                videoAudioEnabled: entry.videoAudioEnabled
            )
            entries[song.identityKey] = entry
            persist()
        }
        return url
    }

    func resolvedURL(for sourceURL: URL?) -> URL? {
        guard let sourceURL else { return nil }
        let sourceKey = Self.sourceCoverKey(for: sourceURL)
        if let cached = sourceLookupCache[sourceURL.absoluteString] {
            return cached.isEmpty ? sourceURL : URL(fileURLWithPath: cached)
        }
        var matchedFilename: String?
        for entry in entries.values {
            guard let storedURL = entry.sourceCoverURL else { continue }
            if storedURL == sourceURL.absoluteString || Self.sourceCoverKey(for: storedURL) == sourceKey {
                matchedFilename = entry.filename
                break
            }
        }
        guard let filename = matchedFilename, knownFiles.contains(filename) else {
            sourceLookupCache[sourceURL.absoluteString] = ""
            return sourceURL
        }
        let customURL = directory.appendingPathComponent(filename)
        sourceLookupCache[sourceURL.absoluteString] = customURL.path
        return customURL
    }

    func isStoredCover(_ url: URL?) -> Bool {
        guard let url, url.isFileURL else { return false }
        return knownFiles.contains(url.lastPathComponent)
    }

    func hasCover(for song: Song?) -> Bool {
        url(for: song) != nil
    }

    func isVideoCover(for song: Song?) -> Bool {
        guard let url = url(for: song) else { return false }
        return CustomCoverMedia.kind(for: url) == .video
    }

    func videoAudioEnabled(for url: URL?) -> Bool {
        guard let url else { return false }
        return entries.values.first(where: { $0.filename == url.lastPathComponent })?.videoAudioEnabled ?? false
    }

    func setVideoAudioEnabled(_ enabled: Bool, for song: Song?) {
        guard let song, let entry = entries[song.identityKey] else { return }
        entries[song.identityKey] = Entry(
            filename: entry.filename,
            sourceCoverURL: entry.sourceCoverURL,
            videoAudioEnabled: enabled
        )
        persist()
        revision &+= 1
        NotificationCenter.default.post(name: .beansCustomSongCoverDidChange, object: song.identityKey)
    }

    func saveCover(from sourceURL: URL, for song: Song) throws {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let sourceData = try Data(contentsOf: sourceURL)
        guard !sourceData.isEmpty else { throw CustomSongCoverError.invalidMedia }

        let mediaKind = CustomCoverMedia.kind(for: sourceURL)
        let filename: String
        let dataToWrite: Data
        switch mediaKind {
        case .image:
            guard let jpeg = preparedJPEG(from: sourceData) else {
                throw CustomSongCoverError.invalidMedia
            }
            filename = UUID().uuidString.lowercased() + ".jpg"
            dataToWrite = jpeg
        case .gif, .video:
            let ext = sourceURL.pathExtension.isEmpty
                ? (mediaKind == .gif ? "gif" : "mp4")
                : sourceURL.pathExtension.lowercased()
            filename = UUID().uuidString.lowercased() + "." + ext
            dataToWrite = sourceData
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(filename)
        try dataToWrite.write(to: destination, options: .atomic)

        let entry = Entry(
            filename: filename,
            sourceCoverURL: song.coverURL?.absoluteString,
            videoAudioEnabled: false
        )
        if let previous = entries.updateValue(entry, forKey: song.identityKey), previous.filename != filename {
            let previousURL = directory.appendingPathComponent(previous.filename)
            try? FileManager.default.removeItem(at: previousURL)
            BeansImageFileCache.remove(previousURL.path)
        }
        persist()
        BeansImageFileCache.remove(destination.path)
        revision &+= 1
        NotificationCenter.default.post(name: .beansCustomSongCoverDidChange, object: song.identityKey)
    }

    func removeCover(for song: Song?) {
        guard let song, let entry = entries.removeValue(forKey: song.identityKey) else { return }
        let url = directory.appendingPathComponent(entry.filename)
        try? FileManager.default.removeItem(at: url)
        BeansImageFileCache.remove(url.path)
        persist()
        revision &+= 1
        NotificationCenter.default.post(name: .beansCustomSongCoverDidChange, object: song.identityKey)
    }

    private static func loadEntries(defaultsKey: String, legacyDefaultsKey: String) -> [String: Entry] {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            return decoded
        }
        let legacy = UserDefaults.standard.dictionary(forKey: legacyDefaultsKey) as? [String: String] ?? [:]
        return legacy.mapValues { Entry(filename: $0, sourceCoverURL: nil, videoAudioEnabled: false) }
    }

    private func persist() {
        invalidateCoversCache()
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    private func pruneMissingFiles() {
        let retained = entries.filter { _, entry in
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(entry.filename).path)
        }
        guard retained != entries else { return }
        entries = retained
        persist()
    }

    private static func sourceCoverKey(for url: URL) -> String {
        sourceCoverKey(for: url.absoluteString)
    }

    private static func sourceCoverKey(for rawURL: String) -> String {
        guard var components = URLComponents(string: rawURL),
              let host = components.host?.lowercased() else {
            return rawURL
        }
        components.query = nil
        components.fragment = nil
        var path = components.percentEncodedPath
        // QQ's cover host encodes requested dimensions in the path, while the album id remains stable.
        path = path.replacingOccurrences(
            of: "R[0-9]+x[0-9]+M",
            with: "RM",
            options: .regularExpression
        )
        return host + path
    }

    private func preparedJPEG(from data: Data) -> Data? {
        guard let source = UIImage(data: data) else { return nil }
        let longestSide = max(source.size.width, source.size.height)
        let targetSize: CGSize
        if longestSide > 1600 {
            let scale = 1600 / longestSide
            targetSize = CGSize(width: source.size.width * scale, height: source.size.height * scale)
        } else {
            targetSize = source.size
        }
        let image: UIImage
        if targetSize != source.size {
            image = UIGraphicsImageRenderer(size: targetSize).image { _ in
                source.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        } else {
            image = source
        }
        return image.jpegData(compressionQuality: 0.84)
    }
}

enum CustomSongCoverError: LocalizedError {
    case invalidMedia

    var errorDescription: String? {
        switch self {
        case .invalidMedia: return "请选择有效的图片、GIF 或视频"
        }
    }
}

extension Notification.Name {
    static let beansCustomSongCoverDidChange = Notification.Name("beans.customSongCoverDidChange")
}

struct CustomSongCoverPicker: View {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    var body: some View {
        CustomSongCoverPhotoPicker(onPick: onPick, onCancel: onCancel)
    }
}

private struct CustomSongCoverPhotoPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider,
                  let identifier = preferredTypeIdentifier(for: provider) else {
                onCancel()
                return
            }
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { [weak self] sourceURL, _ in
                guard let self, let sourceURL,
                      let copiedURL = self.copyToTemporaryDirectory(sourceURL, typeIdentifier: identifier) else {
                    DispatchQueue.main.async { self?.onCancel() }
                    return
                }
                DispatchQueue.main.async { self.onPick(copiedURL) }
            }
        }

        private func preferredTypeIdentifier(for provider: NSItemProvider) -> String? {
            provider.registeredTypeIdentifiers.first {
                UTType($0)?.conforms(to: .movie) == true
            } ?? provider.registeredTypeIdentifiers.first {
                UTType($0)?.conforms(to: .image) == true
            }
        }

        private func copyToTemporaryDirectory(_ sourceURL: URL, typeIdentifier: String) -> URL? {
            let type = UTType(typeIdentifier)
            let ext = sourceURL.pathExtension.isEmpty
                ? (type?.preferredFilenameExtension ?? "dat")
                : sourceURL.pathExtension
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("beans-cover-" + UUID().uuidString.lowercased())
                .appendingPathExtension(ext)
            do {
                try FileManager.default.copyItem(at: sourceURL, to: destination)
                return destination
            } catch {
                return nil
            }
        }
    }
}

struct CustomCoverMediaView: UIViewRepresentable {
    let url: URL
    let isMuted: Bool

    func makeUIView(context: Context) -> CustomCoverMediaUIView {
        let view = CustomCoverMediaUIView()
        view.configure(url: url, isMuted: isMuted)
        return view
    }

    func updateUIView(_ uiView: CustomCoverMediaUIView, context: Context) {
        uiView.configure(url: url, isMuted: isMuted)
    }
}

final class CustomCoverMediaUIView: UIView {
    private let imageView = UIImageView()
    private let videoHost = UIView()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var videoLayer: AVPlayerLayer?
    private var currentURL: URL?
    private var currentKind: CustomCoverMediaKind?
    private var activeObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        videoHost.clipsToBounds = true
        addSubview(imageView)
        addSubview(videoHost)
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.resumePlaybackIfNeeded()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            player?.pause()
        } else {
            resumePlaybackIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.transform = .identity
        videoHost.transform = .identity
        imageView.frame = bounds
        videoHost.frame = bounds
        videoLayer?.frame = videoHost.bounds
    }

    func configure(url: URL, isMuted: Bool) {
        let kind = CustomCoverMedia.kind(for: url)
        guard currentURL != url || currentKind != kind || (kind == .video && player == nil) else {
            player?.isMuted = isMuted
            resumePlaybackIfNeeded()
            return
        }
        currentURL = url
        currentKind = kind
        imageView.stopAnimating()
        imageView.image = nil
        player?.pause()
        player = nil
        looper = nil
        videoLayer = nil
        videoHost.layer.sublayers?.forEach { $0.removeFromSuperlayer() }

        switch kind {
        case .image:
            imageView.isHidden = false
            videoHost.isHidden = true
            imageView.image = UIImage(contentsOfFile: url.path)
        case .gif:
            imageView.isHidden = false
            videoHost.isHidden = true
            imageView.image = CustomCoverMedia.animatedGIF(at: url)
            imageView.startAnimating()
        case .video:
            imageView.isHidden = true
            videoHost.isHidden = false
            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = isMuted
            player.actionAtItemEnd = .none
            player.automaticallyWaitsToMinimizeStalling = false
            self.player = player
            looper = AVPlayerLooper(player: player, templateItem: item)
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            videoHost.layer.addSublayer(layer)
            videoLayer = layer
            player.playImmediately(atRate: 1.0)
        }
        setNeedsLayout()
    }

    private func resumePlaybackIfNeeded() {
        guard currentKind == .video, window != nil else { return }
        player?.playImmediately(atRate: 1.0)
    }
}
