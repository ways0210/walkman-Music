import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import UIKit

/// 网盘视频的全屏播放页：手势、横屏、倍速、播放列表，都跟 MV 那页一个手感
struct NetdiskVideoScreen: View {
    let playlist: [NetdiskFile]
    let startID: String

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = NetdiskVideoModel()
    @StateObject private var volumeBridge = MVVolumeBridge()

    @State private var index = 0
    @State private var isLandscape = false
    @State private var screenSize: CGSize = .zero
    @State private var dragMode: MVDragMode = .none
    @State private var dragStartProgress: Double = 0
    @State private var dragSeekTarget: Double = 0
    @State private var dragStartBrightness: Double = 0
    @State private var dragStartVolume: Double = 0
    @State private var hud: MVHUD?
    @State private var hudTask: Task<Void, Never>?
    @State private var holdTask: Task<Void, Never>?
    @State private var tapTask: Task<Void, Never>?
    @State private var lastTapAt = Date.distantPast
    @State private var holding = false
    @State private var showPlaylist = false
    @State private var scrub: Double?
    @State private var lastOrientationToggleAt = Date.distantPast

    private var current: NetdiskFile {
        playlist.indices.contains(index) ? playlist[index] : playlist.first ?? NetdiskFile(id: "", name: "", isFolder: false, size: 0, modified: nil)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()

                NDVideoLayer(player: model.player)
                    .ignoresSafeArea()

                // 手势层放在控件下面
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .gesture(playerGesture)
                    .zIndex(2)

                if model.loading {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.2)
                        .zIndex(4)
                }

                if let failed = model.failed {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.yellow)
                        Text(failed)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 30)
                        Button("再试一次") {
                            Task { await loadCurrent() }
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.18), in: Capsule())
                    }
                    .zIndex(5)
                }

                if let hud {
                    hudOverlay(hud).zIndex(6)
                }

                if model.showControls {
                    controlsOverlay.zIndex(3)
                }

                if showPlaylist {
                    playlistDrawer.zIndex(7)
                }

                MVVolumeHost(bridge: volumeBridge)
                    .frame(width: 2, height: 2)
                    .opacity(0.01)
            }
            .onAppear {
                screenSize = geometry.size
                isLandscape = geometry.size.width > geometry.size.height
                if let startIndex = playlist.firstIndex(where: { $0.id == startID }) {
                    index = startIndex
                }
                Task { await loadCurrent() }
            }
            .onChange(of: geometry.size) { _, size in
                guard size.width > 1, size.height > 1 else { return }
                screenSize = size
                if Date().timeIntervalSince(lastOrientationToggleAt) > 0.9 {
                    isLandscape = size.width > size.height
                }
            }
            .onDisappear {
                model.teardown()
                MVScreenOrientation.set(.portrait)
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }

    // MARK: - 控件

    private var controlsOverlay: some View {
        VStack {
            HStack(alignment: .center, spacing: 12) {
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.35), in: Circle())
                }
                Text(current.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button {
                    toggleOrientation()
                } label: {
                    Image(systemName: isLandscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.35), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, isLandscape ? 10 : 48)

            Spacer()

            HStack(spacing: 16) {
                Text(Self.timeText(model.progress))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                Slider(
                    value: Binding(
                        get: { scrub ?? model.progress },
                        set: { scrub = $0 }
                    ),
                    in: 0...max(model.duration, 1),
                    onEditingChanged: { editing in
                        if !editing, let target = scrub {
                            model.seek(to: target)
                            scrub = nil
                        }
                    }
                )
                .tint(.white)
                Text(Self.timeText(model.duration))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                Button {
                    BeansHaptics.tap()
                    withAnimation(.easeInOut(duration: 0.2)) { showPlaylist.toggle() }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.35), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, isLandscape ? 12 : 40)
        }
    }

    private var playlistDrawer: some View {
        HStack {
            Spacer()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("播放列表（\(playlist.count)）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showPlaylist = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(playlist.enumerated()), id: \.element.id) { pair in
                            Button {
                                BeansHaptics.tap()
                                index = pair.offset
                                withAnimation(.easeInOut(duration: 0.2)) { showPlaylist = false }
                                Task { await loadCurrent() }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: pair.offset == index ? "waveform" : "play.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(pair.offset == index ? Color.accentColor : .white.opacity(0.55))
                                        .frame(width: 16)
                                    Text(pair.element.name)
                                        .font(.system(size: 12))
                                        .foregroundStyle(pair.offset == index ? Color.accentColor : .white.opacity(0.9))
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(width: 260)
            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.trailing, 14)
            .padding(.vertical, isLandscape ? 60 : 120)
        }
    }

    // MARK: - 手势

    private var playerGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let distance = max(abs(dx), abs(dy))

                if distance <= 10 {
                    if holdTask == nil && !holding && dragMode == .none {
                        holdTask = Task {
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            guard !Task.isCancelled else { return }
                            await MainActor.run {
                                holding = true
                                model.setTurbo(true)
                                hud = .speed
                            }
                        }
                    }
                    return
                }

                holdTask?.cancel()
                holdTask = nil
                if holding {
                    holding = false
                    model.setTurbo(false)
                    if hud == .speed { hud = nil }
                }

                if dragMode == .none {
                    hudTask?.cancel()
                    let horizontal = abs(dx) > abs(dy)
                    if horizontal {
                        dragMode = .seek
                        dragStartProgress = model.progress
                        dragSeekTarget = model.progress
                    } else if value.startLocation.x < screenSize.width / 2 {
                        dragMode = .brightness
                        dragStartBrightness = Double(UIScreen.main.brightness)
                    } else {
                        dragMode = .volume
                        dragStartVolume = Double(AVAudioSession.sharedInstance().outputVolume)
                    }
                }

                switch dragMode {
                case .seek:
                    let span = max(model.duration, 1) * 0.5
                    let delta = (dx / max(screenSize.width, 1)) * span
                    let target = min(max(dragStartProgress + delta, 0), max(model.duration, 1))
                    dragSeekTarget = target
                    hud = .seek(target: target, duration: model.duration)
                case .brightness:
                    let delta = (-dy / max(screenSize.height, 1)) * 1.4
                    let level = min(max(dragStartBrightness + delta, 0), 1)
                    UIScreen.main.brightness = CGFloat(level)
                    hud = .brightness(level)
                case .volume:
                    let delta = (-dy / max(screenSize.height, 1)) * 1.4
                    let level = min(max(dragStartVolume + delta, 0), 1)
                    volumeBridge.set(level: Float(level))
                    hud = .volume(level)
                case .none:
                    break
                }
            }
            .onEnded { value in
                holdTask?.cancel()
                holdTask = nil

                if holding {
                    holding = false
                    model.setTurbo(false)
                    if hud == .speed { hud = nil }
                    return
                }

                if dragMode != .none {
                    if dragMode == .seek {
                        model.seek(to: dragSeekTarget)
                        model.showControls = true
                        model.scheduleHide()
                    }
                    dragMode = .none
                    hideHUDAfterDelay()
                    return
                }

                let moved = max(abs(value.translation.width), abs(value.translation.height))
                guard moved <= 10 else { return }
                handleTap()
            }
    }

    private func handleTap() {
        let now = Date()
        if now.timeIntervalSince(lastTapAt) < 0.32 {
            lastTapAt = .distantPast
            tapTask?.cancel()
            BeansHaptics.tap()
            model.togglePlay()
            model.showControls = true
            model.scheduleHide()
            return
        }
        lastTapAt = now
        tapTask?.cancel()
        tapTask = Task {
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { model.showControls.toggle() }
                if model.showControls { model.scheduleHide() }
            }
        }
    }

    private func hideHUDAfterDelay() {
        hudTask?.cancel()
        hudTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) { hud = nil }
            }
        }
    }

    @ViewBuilder
    private func hudOverlay(_ value: MVHUD) -> some View {
        VStack(spacing: 8) {
            switch value {
            case .brightness(let level):
                Image(systemName: "sun.max.fill").font(.system(size: 20, weight: .semibold))
                NDHUDBar(value: level)
                Text("\(Int(level * 100))%").font(.system(size: 11, weight: .semibold).monospacedDigit())
            case .volume(let level):
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 20, weight: .semibold))
                NDHUDBar(value: level)
                Text("\(Int(level * 100))%").font(.system(size: 11, weight: .semibold).monospacedDigit())
            case .seek(let target, let total):
                Image(systemName: "arrow.left.and.right").font(.system(size: 18, weight: .semibold))
                Text("\(Self.timeText(target)) / \(Self.timeText(total))")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
            case .speed:
                Image(systemName: "bolt.fill").font(.system(size: 18, weight: .semibold))
                Text("2× 倍速").font(.system(size: 13, weight: .semibold))
            }
        }
        .foregroundStyle(.white.opacity(0.95))
        .frame(width: 108)
        .padding(.vertical, 14)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 动作

    private func loadCurrent() async {
        await model.load(current, onFinish: { advance() })
    }

    private func advance() {
        guard index + 1 < playlist.count else {
            close()
            return
        }
        index += 1
        Task { await loadCurrent() }
    }

    private func close() {
        model.teardown()
        dismiss()
    }

    private func toggleOrientation() {
        let goingLandscape = !isLandscape
        lastOrientationToggleAt = Date()
        MVScreenOrientation.set(goingLandscape ? .landscapeRight : .portrait, sceneWidth: screenSize.width)
        model.showControls = true
        withAnimation(.easeInOut(duration: 0.2)) { isLandscape = goingLandscape }
        model.scheduleHide()
    }

    private static func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        let minutes = total / 60
        let rest = total % 60
        if minutes >= 60 {
            return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, rest)
        }
        return String(format: "%02d:%02d", minutes, rest)
    }
}

// MARK: - 播放器模型

@MainActor
final class NetdiskVideoModel: ObservableObject {
    let player = AVPlayer()
    @Published var progress: Double = 0
    @Published var duration: Double = 0
    @Published var loading = true
    @Published var failed: String?
    @Published var showControls = true
    @Published var isPlaying = false

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusCancellable: AnyCancellable?
    private var hideTask: Task<Void, Never>?
    private var onFinish: (() -> Void)?
    private var currentFile: NetdiskFile?
    /// 地址过期时只自动重取一次，避免死循环
    private var didRetryAddress = false

    func load(_ file: NetdiskFile, onFinish: @escaping () -> Void, resetRetry: Bool = true) async {
        self.onFinish = onFinish
        self.currentFile = file
        if resetRetry { didRetryAddress = false }
        loading = true
        failed = nil
        progress = 0
        duration = 0
        stopOthers()
        configureSession()

        do {
            let url = try await NetdiskStore.shared.playbackURL(for: file)
            let config = await NetdiskConfigStore.shared.current()
            var headers = config.headers(defaultUA: XunleiClient.webUA)
            for (key, value) in await NetdiskStore.shared.extraHeaders(for: file) {
                headers[key] = value
            }
            let asset = NetdiskStreamProxy.shared.makeAsset(url: url, fileExtension: file.ext, headers: headers)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 8
            observe(item, url: url)
            player.replaceCurrentItem(with: item)
            player.play()
            isPlaying = true
            showControls = true
            scheduleHide()
        } catch {
            NetdiskPlaybackCache.shared.clear(file.id)
            failed = error.localizedDescription
            loading = false
        }
    }

    private func observe(_ item: AVPlayerItem, url: URL) {
        statusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .readyToPlay:
                    self.loading = false
                    if item.duration.seconds.isFinite, item.duration.seconds > 0 {
                        self.duration = item.duration.seconds
                    }
                case .failed:
                    self.loading = false
                    // 本地记下的地址可能过期了：清掉，重新向网盘要一次
                    if !self.didRetryAddress, let file = self.currentFile {
                        self.didRetryAddress = true
                        NetdiskPlaybackCache.shared.clear(file.id)
                        BeansLogger.shared.log("网盘视频：取本地地址失败，重新取一次", level: .warn)
                        if let callback = self.onFinish {
                            Task { await self.load(file, onFinish: callback, resetRetry: false) }
                        }
                        return
                    }
                    let host = url.host ?? "?"
                    self.failed = "\(item.error?.localizedDescription ?? "这个视频播不了")（\(url.scheme ?? "?")://\(host)）"
                default:
                    break
                }
            }

        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self else { return }
            let seconds = time.seconds
            if seconds.isFinite, seconds >= 0 { self.progress = seconds }
            if self.duration <= 0 {
                let total = self.player.currentItem?.duration.seconds ?? 0
                if total.isFinite, total > 0 { self.duration = total }
            }
            self.isPlaying = self.player.timeControlStatus == .playing
        }

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.onFinish?()
        }
    }

    func togglePlay() {
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
            showControls = true
        } else {
            player.play()
            isPlaying = true
            scheduleHide()
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        progress = seconds
    }

    func setTurbo(_ on: Bool) {
        player.rate = on ? 2.0 : 1.0
    }

    func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { self.showControls = false }
            }
        }
    }

    func teardown() {
        hideTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusCancellable = nil
    }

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
            BeansLogger.shared.log("网盘视频会话设置失败：\(error.localizedDescription)", level: .debug)
        }
    }
}

// MARK: - 图层与小部件

private struct NDVideoLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> NDPlayerUIView {
        let view = NDPlayerUIView()
        view.backgroundColor = .black
        view.player = player
        return view
    }

    func updateUIView(_ uiView: NDPlayerUIView, context: Context) {
        uiView.player = player
    }
}

private final class NDPlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    var player: AVPlayer? {
        get { playerLayer.player }
        set {
            playerLayer.player = newValue
            playerLayer.videoGravity = .resizeAspect
        }
    }
}

private struct NDHUDBar: View {
    let value: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.22)).frame(width: 64, height: 3)
            Capsule().fill(.white.opacity(0.9)).frame(width: 64 * min(max(value, 0), 1), height: 3)
        }
    }
}

private struct MVVolumeHost: UIViewRepresentable {
    let bridge: MVVolumeBridge

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        view.showsRouteButton = false
        view.alpha = 0.01
        func bind() {
            if let slider = view.subviews.compactMap({ $0 as? UISlider }).first {
                bridge.attach(slider)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { bind() }
            }
        }
        DispatchQueue.main.async { bind() }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}