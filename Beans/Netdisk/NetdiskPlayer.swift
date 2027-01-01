import AVFoundation
import Combine
import Foundation

/// 网盘里点开的音频/视频用自己这套播放器放，和音乐、电台互斥：
/// 开播前先把音乐暂停、电台停掉，避免两个声音一起响。
@MainActor
final class NetdiskPlayer: ObservableObject {
    static let shared = NetdiskPlayer()

    @Published private(set) var queue: [NetdiskFile] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var current: NetdiskFile?
    @Published private(set) var isPlaying = false
    @Published private(set) var loading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var errorText: String?
    /// 交给视频画面用的 AVPlayer
    @Published private(set) var avPlayer: AVPlayer?

    private var statusCancellable: AnyCancellable?
    private var didFallback = false
    /// 地址过期时只自动重取一次，避免死循环
    private var didRetryAddress = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    var isActive: Bool { current != nil }
    var isVideo: Bool { current?.isVideo ?? false }

    var progressText: String {
        "\(Self.timeText(progress)) / \(Self.timeText(duration))"
    }

    static func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// 把当前这一层里能播的排成队列，从点中的那条开始
    func play(files: [NetdiskFile], startAt fileID: String) {
        let playable = files.filter { $0.isPlayable }
        guard let start = playable.firstIndex(where: { $0.id == fileID }) else { return }
        queue = playable
        index = start
        didRetryAddress = false
        loadCurrent()
    }

    func toggle() {
        guard let avPlayer else { return }
        if isPlaying {
            avPlayer.pause()
            isPlaying = false
        } else {
            avPlayer.play()
            isPlaying = true
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        index = (index + 1) % queue.count
        loadCurrent()
    }

    func previous() {
        guard !queue.isEmpty else { return }
        index = (index - 1 + queue.count) % queue.count
        loadCurrent()
    }

    func seek(to seconds: Double) {
        guard let avPlayer, seconds.isFinite else { return }
        avPlayer.seek(to: CMTime(seconds: max(seconds, 0), preferredTimescale: 600))
        progress = seconds
    }

    func stop() {
        teardown()
        current = nil
        queue = []
        index = 0
        isPlaying = false
        progress = 0
        duration = 0
    }

    private func loadCurrent() {
        guard index >= 0, index < queue.count else { return }
        let file = queue[index]
        current = file
        loading = true
        errorText = nil
        progress = 0
        duration = 0
        stopOthers()

        didFallback = false
        Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await NetdiskStore.shared.playbackURL(for: file)
                let config = await NetdiskConfigStore.shared.current()
                var headers = config.headers(defaultUA: XunleiClient.webUA)
                for (key, value) in await NetdiskStore.shared.extraHeaders(for: file) {
                    headers[key] = value
                }
                let allowFallback = config.playMode != "direct"
                self.start(url: url, file: file, useProxy: config.playMode == "proxy", headers: headers, allowFallback: allowFallback)
            } catch {
                self.loading = false
                self.isPlaying = false
                self.errorText = error.localizedDescription
                BeansLogger.shared.log("网盘播放失败：\(error.localizedDescription)", level: .error)
            }
        }
    }

    /// 先直连，直连不行再走自己的转发层（转发用来补 UA 和分段取数据）
    private func start(url: URL, file: NetdiskFile, useProxy: Bool, headers: [String: String], allowFallback: Bool = true) {
        let isWeiyun = WeiyunClient.shared.has(file.id)
        let asset = (useProxy || isWeiyun)
            ? NetdiskStreamProxy.shared.makeAsset(url: url, fileExtension: file.ext, headers: headers)
            : NetdiskStreamProxy.shared.makeDirectAsset(url: url, headers: headers)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 8
        statusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .readyToPlay:
                    self.loading = false
                case .failed:
                    let schemeText = url.scheme ?? "?"
                    let hostText = url.host ?? "?"
                    let detail = "\(item.error?.localizedDescription ?? "这个文件播不了")（\(schemeText)://\(hostText)）"
                    if !useProxy && !self.didFallback && allowFallback {
                        self.didFallback = true
                        BeansLogger.shared.log("网盘：直连失败（\(detail)），改走转发", level: .warn)
                        self.start(url: url, file: file, useProxy: true, headers: headers, allowFallback: false)
                        return
                    }
                    // 本地记下的地址可能过期了：清掉重取一次
                    if !self.didRetryAddress {
                        self.didRetryAddress = true
                        NetdiskPlaybackCache.shared.clear(file.id)
                        BeansLogger.shared.log("网盘：本地地址失效，重新取一次", level: .warn)
                        self.loadCurrent()
                        return
                    }
                    self.errorText = detail
                    self.isPlaying = false
                    self.loading = false
                    BeansLogger.shared.log("网盘播放失败：\(detail)", level: .error)
                default:
                    break
                }
            }
        let fresh = AVPlayer(playerItem: item)
        fresh.automaticallyWaitsToMinimizeStalling = true
        attach(fresh)
        configureSession()
        fresh.play()
        isPlaying = true
        observeEnd()
        Task { [weak self] in
            guard let self else { return }
            if let loaded = try? await asset.load(.duration), loaded.seconds.isFinite, loaded.seconds > 0 {
                self.duration = loaded.seconds
            }
        }
    }

    private func attach(_ fresh: AVPlayer) {
        teardown()
        avPlayer = fresh
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = fresh.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let seconds = time.seconds
            if seconds.isFinite {
                self.progress = seconds
            }
            if self.duration <= 0, let itemDuration = fresh.currentItem?.duration.seconds,
               itemDuration.isFinite, itemDuration > 0 {
                self.duration = itemDuration
            }
        }
    }

    private func teardown() {
        if let timeObserver, let avPlayer {
            avPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        avPlayer?.pause()
        avPlayer = nil
    }

    private func observeEnd() {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        guard let item = avPlayer?.currentItem else { return }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.queue.count > 1 {
                    self.next()
                } else {
                    self.isPlaying = false
                }
            }
        }
    }

    /// 开播前让音乐、电台先安静下来
    private func stopOthers() {
        if let manager = PlayerManager.shared, manager.isPlaying {
            manager.togglePlayPause()
        }
        RadioManager.shared.pause()
    }

    private func configureSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
        } catch {
            BeansLogger.shared.log("网盘播放音频会话设置失败：\(error.localizedDescription)", level: .debug)
        }
    }
}