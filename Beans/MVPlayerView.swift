import SwiftUI
import AVFoundation
import MediaPlayer
import UIKit

/// 播放页上的 MV 小入口：只有匹配到高相关的视频才出现。
struct MVEntryButton: View {
    @ObservedObject private var center = MVEntryCenter.shared
    @EnvironmentObject private var player: PlayerManager

    var body: some View {
        Group {
            if let mv = center.match {
                Button {
                    BeansHaptics.tap()
                    center.isPlayerPresented = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("MV")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放 \(mv.title) 的 MV")
                .fullScreenCover(isPresented: $center.isPlayerPresented) {
                    if let current = center.match {
                        MVPlayerScreen(mv: current)
                            .environmentObject(player)
                    }
                }
            }
        }
    }
}

/// 全屏 MV 页：黑底、等比铺满、控件少量，退出后音乐接着放。
struct MVPlayerScreen: View {
    let mv: BiliMV
    /// 搜索页传来的连播队列（含起点）；为空就按单条播放
    var queue: [BiliMV] = []
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = MVPlaybackModel()
    @State private var wasMusicPlaying = false
    @State private var isLandscape = false
    @State private var forcedLandscape = false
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
    @StateObject private var volumeBridge = MVVolumeBridge()
    @StateObject private var danmaku = DanmakuEngine()
    @State private var showDanmakuSettings = false
    @State private var badgeX: Double = MVPlayerScreen.loadBadgeX()
    @State private var badgeY: Double = MVPlayerScreen.loadBadgeY()
    @State private var badgeDragging = false
    @State private var badgeAnchor: CGPoint = .zero
    @State private var lastOrientationToggleAt = Date.distantPast
    @State private var playIndex = 0
    @State private var closedByUser = false

    private var currentMV: BiliMV {
        queue.indices.contains(playIndex) ? queue[playIndex] : mv
    }

    /// 手动关掉：连播就地停止，不再往后放
    private func closePlayer() {
        closedByUser = true
        dismiss()
    }

    /// 一条放完：队列里还有就接着放下一个，放完最后一条再退出
    private func advanceOrDismiss() {
        guard !closedByUser else { return }
        guard queue.count > 1, playIndex + 1 < queue.count else {
            dismiss()
            return
        }
        playIndex += 1
        let next = currentMV
        model.progress = 0
        model.duration = 0
        danmaku.reset(at: 0)
        Task {
            await model.load(mv: next)
            if model.cid > 0 {
                await danmaku.load(cid: model.cid)
            }
        }
    }

    var body: some View {
        GeometryReader { geometry in
        ZStack {
            Color.black.ignoresSafeArea()

            MVVideoLayerView(player: model.avPlayer)
                .ignoresSafeArea()

            if danmaku.isEnabled, danmaku.total > 0 {
                DanmakuOverlay(live: danmaku.live, size: screenSize)
                    .zIndex(1)
            }

            // 手势层放在控件下面，点按钮不会误触发
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .gesture(playerGesture)
                .zIndex(2)

            if model.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.1)
                    if !model.cacheHint.isEmpty {
                        Text(model.cacheHint)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 30)
                    }
                }
            }

            if model.failed {
                VStack(spacing: 14) {
                    Text("这条视频暂时播不了")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                    if !model.failureHint.isEmpty {
                        Text(model.failureHint)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    Button {
                        closePlayer()
                    } label: {
                        Text("关闭")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 9)
                            .background(.white.opacity(0.92), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .zIndex(40)
            }

            if model.showControls && !model.failed {
                controls
                    .transition(.opacity)
                    .zIndex(30)
            }

            if let hud {
                hudOverlay(hud)
                    .allowsHitTesting(false)
            }

            MVVolumeHost(bridge: volumeBridge)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)

            if danmaku.total > 0, screenSize.width > 1 {
                danmakuBadge
                    .position(
                        x: min(max(badgeX, 0.06), 0.94) * screenSize.width,
                        y: min(max(badgeY, 0.06), 0.94) * screenSize.height
                    )
                    .zIndex(25)
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .onAppear { applyGeometry(geometry.size) }
        .onChange(of: geometry.size) { applyGeometry($0) }
        }
        .statusBarHidden(true)
        .contentShape(Rectangle())
        .task {
            if player.isPlaying {
                wasMusicPlaying = true
                player.togglePlayPause()
            }
            model.onFinished = { advanceOrDismiss() }
            await model.load(mv: currentMV)
            if model.cid > 0 {
                await danmaku.load(cid: model.cid)
            }
        }
        .onChange(of: model.progress) { value in
            danmaku.tick(time: value, size: screenSize, playing: model.isPlaying)
        }
        .onChange(of: model.isPlaying) { playing in
            if !playing {
                danmaku.reset(at: model.progress)
            }
        }
        .sheet(isPresented: $showDanmakuSettings) {
            DanmakuSettingsSheet(engine: danmaku)
                .presentationDetents([.height(320)])
                .presentationDragIndicator(.visible)
        }
        .onDisappear {
            model.stop()
            if forcedLandscape {
                MVScreenOrientation.set(.portrait)
            }
            guard wasMusicPlaying else { return }
            // 视频的播放器释放要一帧时间，抢音频会话得等它让出来，
            // 否则音乐看着在播、其实一点声音都没有（要手动暂停再播才有声）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                player.resumeAfterVideoPlayback()
                // 偶尔视频那边还会多占一会儿，0.9 秒后再确认一次：
                // 界面显示在播但其实没出声的话，再顶一次
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    player.ensureAudibleAfterVideo()
                }
            }
        }
    }

    private var controls: some View {
        VStack {
            HStack {
                Button {
                    BeansHaptics.tap()
                    closePlayer()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 12)

                Text(currentMV.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)

                Spacer(minLength: 12)

                Button {
                    BeansHaptics.tap()
                    toggleOrientation()
                    model.scheduleHide()
                } label: {
                    Image(systemName: isLandscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isLandscape ? "转回竖屏" : "横屏全屏")
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)

            Spacer()

            HStack(spacing: 12) {
                Button {
                    BeansHaptics.tap()
                    model.togglePlay()
                    model.scheduleHide()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)

                Text(Self.timeText(model.progress))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 38, alignment: .leading)

                MVProgressBar(progress: model.progress, duration: model.duration) { value in
                    model.seek(to: value)
                    model.scheduleHide()
                }

                Text(Self.timeText(model.duration))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 38, alignment: .trailing)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 26)
        }
    }

    private var danmakuBadge: some View {
        Text("弹")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white.opacity(danmaku.isEnabled ? 0.95 : 0.45))
            .frame(width: 30, height: 30)
            .background(
                .black.opacity(badgeDragging ? 0.6 : 0.4),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(.white.opacity(badgeDragging ? 0.5 : 0.14), lineWidth: 0.6)
            )
            .scaleEffect(badgeDragging ? 1.12 : 1)
            .contentShape(Rectangle())
            .gesture(badgeGesture)
            .accessibilityLabel(danmaku.isEnabled ? "弹幕已开，点按设置" : "弹幕已关，点按设置")
    }

    /// 点一下开设置面板，按住拖动换位置（位置会记住）。
    private var badgeGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                let moved = max(abs(value.translation.width), abs(value.translation.height))
                if !badgeDragging {
                    guard moved > 6 else { return }
                    badgeDragging = true
                    badgeAnchor = CGPoint(
                        x: badgeX * screenSize.width,
                        y: badgeY * screenSize.height
                    )
                    BeansHaptics.tap()
                }
                guard screenSize.width > 1, screenSize.height > 1 else { return }
                let rawX = badgeAnchor.x + value.translation.width
                let rawY = badgeAnchor.y + value.translation.height
                badgeX = Double(min(max(rawX, 24), screenSize.width - 24) / screenSize.width)
                badgeY = Double(min(max(rawY, 34), screenSize.height - 34) / screenSize.height)
            }
            .onEnded { _ in
                if badgeDragging {
                    badgeDragging = false
                    Self.saveBadge(x: badgeX, y: badgeY)
                } else {
                    BeansHaptics.tap()
                    showDanmakuSettings = true
                }
            }
    }

    private static func loadBadgeX() -> Double {
        let value = UserDefaults.standard.double(forKey: "beans.danmaku.badgeX")
        return value > 0.02 && value < 0.98 ? value : 0.93
    }

    private static func loadBadgeY() -> Double {
        let value = UserDefaults.standard.double(forKey: "beans.danmaku.badgeY")
        return value > 0.02 && value < 0.98 ? value : 0.88
    }

    private static func saveBadge(x: Double, y: Double) {
        UserDefaults.standard.set(x, forKey: "beans.danmaku.badgeX")
        UserDefaults.standard.set(y, forKey: "beans.danmaku.badgeY")
    }

    private var playerGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard !model.failed else { return }

                let dx = value.translation.width
                let dy = value.translation.height
                let distance = max(abs(dx), abs(dy))

                // 手指还没怎么动：先酝酿长按（只在横屏）
                if distance <= 10 {
                    if holdTask == nil && !holding && dragMode == .none {
                        holdTask = Task {
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            guard !Task.isCancelled else { return }
                            await MainActor.run {
                                guard isLandscape else { return }
                                holding = true
                                model.setTurbo(true)
                                hud = .speed
                            }
                        }
                    }
                    return
                }

                // 一动就取消长按，避免滑亮度/音量时误触倍速
                holdTask?.cancel()
                holdTask = nil
                if holding {
                    holding = false
                    model.setTurbo(false)
                    if hud == .speed { hud = nil }
                }

                if dragMode == .none {
                    let horizontal = abs(dx) > abs(dy)
                    if !horizontal && !isLandscape {
                        // 竖屏只认左右滑调进度，上下滑不接管
                        return
                    }
                    hudTask?.cancel()
                    if model.isTurbo {
                        model.setTurbo(false)
                        hud = nil
                    }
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

    /// 单击显隐控件，双击暂停/继续。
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
                withAnimation(.easeInOut(duration: 0.2)) {
                    model.showControls.toggle()
                }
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
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 20, weight: .semibold))
                MVHUDBar(value: level)
                Text("\(Int(level * 100))%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
            case .volume(let level):
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 20, weight: .semibold))
                MVHUDBar(value: level)
                Text("\(Int(level * 100))%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
            case .seek(let target, let total):
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 18, weight: .semibold))
                Text("\(Self.timeText(target)) / \(Self.timeText(total))")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
            case .speed:
                Image(systemName: "bolt.fill")
                    .font(.system(size: 18, weight: .semibold))
                Text("2× 倍速")
                    .font(.system(size: 13, weight: .semibold))
            }
        }
        .foregroundStyle(.white.opacity(0.95))
        .frame(width: 108)
        .padding(.vertical, 14)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// 屏幕尺寸变了（尤其强制横竖屏切换）时，重排尺寸并让弹幕重新分轨道。
    private func applyGeometry(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        let previous = screenSize
        screenSize = size
        if Date().timeIntervalSince(lastOrientationToggleAt) > 0.9 {
            isLandscape = size.width > size.height
        }
        if abs(previous.width - size.width) > 1 || abs(previous.height - size.height) > 1 {
            danmaku.reset(at: model.progress)
        }
    }

    private func toggleOrientation() {
        let goingLandscape = !isLandscape
        lastOrientationToggleAt = Date()
        MVScreenOrientation.set(goingLandscape ? .landscapeRight : .portrait, sceneWidth: screenSize.width)
        forcedLandscape = goingLandscape
        model.showControls = true
        withAnimation(.easeInOut(duration: 0.2)) {
            isLandscape = goingLandscape
        }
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

private struct MVProgressBar: View {
    let progress: Double
    let duration: Double
    let onSeek: (Double) -> Void

    @State private var dragging = false
    @State private var dragValue: Double = 0

    var body: some View {
        GeometryReader { geo in
            let total = max(duration, 0.001)
            let value = dragging ? dragValue : progress
            let ratio = min(max(value / total, 0), 1)
            let knob: CGFloat = dragging ? 11 : 8

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.22))
                    .frame(height: 3)
                Capsule()
                    .fill(.white.opacity(0.92))
                    .frame(width: max(0, geo.size.width * ratio), height: 3)
                Circle()
                    .fill(.white)
                    .frame(width: knob, height: knob)
                    .offset(x: max(0, geo.size.width * ratio - knob / 2))
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragging = true
                        let x = min(max(value.location.x, 0), geo.size.width)
                        dragValue = Double(x / max(geo.size.width, 1)) * total
                    }
                    .onEnded { _ in
                        onSeek(dragValue)
                        dragging = false
                    }
            )
        }
        .frame(height: 22)
    }
}

private struct MVVideoLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> MVPlayerLayerUIView {
        let view = MVPlayerLayerUIView()
        view.backgroundColor = .black
        view.player = player
        return view
    }

    func updateUIView(_ uiView: MVPlayerLayerUIView, context: Context) {
        uiView.player = player
    }
}

private final class MVPlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var player: AVPlayer? {
        get { playerLayer?.player }
        set { playerLayer?.player = newValue }
    }

    private var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer?.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        playerLayer?.videoGravity = .resizeAspect
    }
}

final class MVPlaybackModel: ObservableObject {
    let avPlayer = AVPlayer()

    @Published var isPlaying = false
    @Published var progress: Double = 0
    @Published var duration: Double = 0
    @Published var isLoading = true
    @Published private(set) var cid: Int = 0
    @Published var failed = false
    /// 失败时给用户看的一句话原因（QQ 取不到地址 / B 站也没兜住等）
    @Published var failureHint: String = ""
    /// 加载中的一句说明（QQ 视频缓存到百分之几之类）
    @Published var cacheHint: String = ""
    @Published var showControls = true
    @Published var isTurbo = false

    var onFinished: (() -> Void)?

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var hideTask: Task<Void, Never>?

    init() {
        avPlayer.actionAtItemEnd = .pause
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let seconds = time.seconds
            if seconds.isFinite, seconds >= 0 { self.progress = seconds }
            if let total = self.avPlayer.currentItem?.duration.seconds, total.isFinite, total > 0 {
                self.duration = total
            }
            self.isPlaying = self.avPlayer.timeControlStatus == .playing
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.isPlaying = false
            self?.showControls = true
            self?.onFinished?()
        }
    }

    /// 标题常常是「周杰伦2004无与伦比演唱会《七里香》旋律一响，青春回来了」这种长句，
    /// 整句拿去搜 B 站什么都搜不到，先取书名号里的歌名，再不行就截前一段。
    private static func coreSongName(_ title: String) -> String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = clean.range(of: "《"),
           let close = clean.range(of: "》", range: open.upperBound..<clean.endIndex) {
            let inner = String(clean[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !inner.isEmpty, inner.count <= 30 { return inner }
        }
        let head = clean.split(whereSeparator: { "【】[]|｜—_-".contains($0) }).first.map(String.init) ?? clean
        let trimmed = head.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 20 ? String(trimmed.prefix(20)) : trimmed
    }

    func load(mv: BiliMV) async {
        // 自己网盘里的视频：地址现取，带 cookie，取不到再按以前的路子兜底
        if mv.isNetdisk, let fileID = mv.netdiskFileId {
            if await loadNetdisk(fileID: fileID) { return }
            failureHint = "网盘这条没取到地址，正在换一条"
            if await loadMatchedFallback(mv) { return }
            failureHint = "网盘这条暂时播不了"
            fail()
            return
        }
        if mv.isNetease, let id = mv.neteaseId {
            if await loadNetease(id: id) { return }
            if let fallback = mv.fallbackBvid, !fallback.isEmpty, await load(bvid: fallback) { return }
            // 官方源取不到就去 B 站严格找同一首，找不到就老实报错，
            // 不再像以前那样随手播一条不相关的视频
            failureHint = "网易云这条没取到地址，正在 B 站找同一首"
            if await loadMatchedFallback(mv) { return }
            failureHint = "这条官方 MV 取不到播放地址，换成 B 站来源再看"
            fail()
            return
        }
        // QQ 音乐官方 MV：开一个看不见的网页把地址抠出来，再交给原生播放器
        if mv.isQQ, let vid = mv.qqVid {
            if await loadQQMusic(vid: vid) { return }
            // QQ 的片源经常给不出地址，先用同一个歌名去酷狗碰一次（酷狗基本都能播）
            failureHint = "QQ 音乐这条没取到地址，正在换酷狗同一首"
            if await loadKugouMatched(mv) { return }
            failureHint = "酷狗也没有，正在 B 站找同一首"
            if await loadMatchedFallback(mv) { return }
            failureHint = "QQ 音乐、酷狗和 B 站都没取到能播的地址"
            fail()
            return
        }
        // 酷狗：网页版给的是标准 mp4，取到地址直接播
        if mv.isKugou, let hash = mv.kugouHash {
            if await loadKugou(hash: hash) { return }
            failureHint = "酷狗这条没取到地址，正在 B 站找同一首"
            if await loadMatchedFallback(mv) { return }
            failureHint = "酷狗和 B 站都没取到能播的地址"
            fail()
            return
        }
        if await load(bvid: mv.bvid) { return }
        failureHint = "B 站这条播放地址失效，正在换一条"
        if await loadMatchedFallback(mv) { return }
        failureHint = "B 站这条暂时播不了"
        fail()
    }

    /// QQ 取不到地址时的第二选择：拿歌名去酷狗找同一首，时长差太多的直接不要
    private func loadKugouMatched(_ mv: BiliMV) async -> Bool {
        let song = Self.coreSongName(mv.title)
        let artist = BiliMVMatcher.primaryArtist(mv.author)
        let keyword = artist.isEmpty ? song : "\(song) \(artist)"
        let items = await KugouMVService.shared.search(keyword: keyword, limit: 8)
        let wanted = BiliMVMatcher.normalize(song)
        guard !wanted.isEmpty else { return false }

        var best: (gap: Int, item: KugouMVItem)?
        for item in items {
            let title = BiliMVMatcher.normalize(item.title)
            guard !title.isEmpty,
                  title.contains(wanted) || wanted.contains(title) else { continue }
            var gap = 999
            if mv.durationSeconds > 30, item.duration > 0 {
                gap = abs(item.duration - mv.durationSeconds)
                if gap > 60 { continue }
            }
            if gap < (best?.gap ?? .max) { best = (gap, item) }
        }
        guard let hash = best?.item.hash, !hash.isEmpty else { return false }
        cacheHint = "正在取酷狗的视频地址…"
        return await loadKugou(hash: hash)
    }

    /// 兜底也要过匹配门槛：宁可不播，也不播一条跟这首歌无关的视频
    private func loadMatchedFallback(_ mv: BiliMV) async -> Bool {
        guard let bvid = await BiliMVClient.shared.firstMatchedPlayable(
            title: Self.coreSongName(mv.title),
            artist: BiliMVMatcher.primaryArtist(mv.author),
            duration: Double(mv.durationSeconds)
        ) else { return false }
        return await load(bvid: bvid)
    }

    private func loadQQMusic(vid: String) async -> Bool {
        isLoading = true
        failed = false
        cacheHint = "正在取 QQ 音乐的视频地址…"
        for attempt in 0..<2 {
            // 地址存在磁盘上，有效期内直接用；播不出来第二次强制重新取
            let split = await QQMusicMVService.shared.source(vid: vid, refresh: attempt > 0)
            if let split, let asset = QQMVProxy.shared.makeAsset(split: split, vid: vid) {
                let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
                if !tracks.isEmpty {
                    startPlaying(asset)
                    return true
                }
                BeansLogger.shared.log("QQ MV 第 \(attempt + 1) 次地址没拿到画面", level: .warn)
                // 代理没走通时，先退回直接播网页给的原始地址
                if attempt == 0, await playDirect(split.playlist) { return true }
            }
            QQMusicMVService.shared.dropStoredSplit(vid: vid)
            cacheHint = "正在重新取 QQ 音乐的地址…"
        }
        cacheHint = ""
        failureHint = "QQ 音乐这条没取到能播的地址，已换 B 站再试"
        isLoading = false
        return false
    }

    /// 酷狗：网页版播放器给的是标准 mp4，取到地址直接交给播放器
    private func loadKugou(hash: String) async -> Bool {
        isLoading = true
        failed = false
        cacheHint = "正在取酷狗的视频地址…"
        for attempt in 0..<2 {
            guard let url = await KugouMVService.shared.playURL(hash: hash, refresh: attempt > 0) else {
                continue
            }
            let asset = AVURLAsset(url: url)
            let playable = (try? await asset.load(.isPlayable)) ?? false
            if playable {
                startPlaying(asset)
                return true
            }
            BeansLogger.shared.log("酷狗 MV 第 \(attempt + 1) 次地址播不了", level: .warn)
            KugouMVService.shared.dropCached(hash: hash)
            cacheHint = "正在重新取酷狗的视频地址…"
        }
        cacheHint = ""
        isLoading = false
        return false
    }

    /// 直接播网页给的原始清单（少数能出画面的条目走这条）
    private func playDirect(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        guard playable else { return false }
        let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard !tracks.isEmpty else { return false }
        startPlaying(asset)
        return true
    }

    /// 网盘来源：微云的地址带签名和 cookie，交给转发层补头再播
    private func loadNetdisk(fileID: String) async -> Bool {
        isLoading = true
        failed = false
        do {
            let (url, _) = try await WeiyunClient.shared.playURL(for: fileID)
            let config = await NetdiskConfigStore.shared.current()
            var headers = config.headers(defaultUA: XunleiClient.webUA)
            if let cookie = WeiyunClient.shared.cookieHeader(for: fileID), !cookie.isEmpty {
                headers["Cookie"] = cookie
            }
            let ext = (url.absoluteString as NSString).pathExtension.isEmpty ? "mp4" : (url.absoluteString as NSString).pathExtension
            let asset = NetdiskStreamProxy.shared.makeAsset(url: url, fileExtension: ext, headers: headers)
            startPlaying(asset)
            return true
        } catch {
            isLoading = false
            BeansLogger.shared.log("网盘 MV 取址失败：\(error.localizedDescription)", level: .warn)
            return false
        }
    }

    private func startPlaying(_ asset: AVURLAsset) {
        cid = 0
        let item = AVPlayerItem(asset: asset)
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.play()
        isPlaying = true
        isLoading = false
        failureHint = ""
        cacheHint = ""
        scheduleHide()
    }

    private func loadNetease(id: Int) async -> Bool {
        isLoading = true
        failed = false
        let fetched = try? await NetEaseAPI.shared.mvPlayURL(id: id)
        guard let url = fetched ?? nil else {
            isLoading = false
            return false
        }
        cid = 0
        let item = AVPlayerItem(url: url)
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.play()
        isPlaying = true
        isLoading = false
        failureHint = ""
        scheduleHide()
        return true
    }

    @discardableResult
    func load(bvid: String) async -> Bool {
        isLoading = true
        failed = false

        guard !bvid.isEmpty else {
            isLoading = false
            return false
        }
        guard let detail = await BiliMVClient.shared.detail(bvid: bvid) else {
            isLoading = false
            return false
        }
        guard let url = await BiliMVClient.shared.playURL(bvid: bvid, cid: detail.cid) else {
            isLoading = false
            return false
        }

        cid = detail.cid
        let item = AVPlayerItem(url: url)
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.play()
        isPlaying = true
        isLoading = false
        failureHint = ""
        if detail.duration > 0 { duration = Double(detail.duration) }
        scheduleHide()
        return true
    }

    private func fail() {
        isLoading = false
        failed = true
        showControls = true
    }

    /// 长按加速：按住 2×，松开回 1×。
    func setTurbo(_ on: Bool) {
        guard !failed, !isLoading else { return }
        if on {
            if avPlayer.timeControlStatus == .playing { avPlayer.rate = 2.0 }
            isTurbo = true
        } else {
            isTurbo = false
            if avPlayer.timeControlStatus != .paused, avPlayer.currentItem != nil {
                avPlayer.rate = 1.0
            }
        }
    }

    func togglePlay() {
        guard !failed else { return }
        if avPlayer.timeControlStatus == .playing {
            avPlayer.pause()
            isPlaying = false
            showControls = true
            hideTask?.cancel()
        } else {
            avPlayer.play()
            isPlaying = true
            scheduleHide()
        }
    }

    func seek(to seconds: Double) {
        guard !failed else { return }
        let clamped = min(max(seconds, 0), duration > 0 ? duration : seconds)
        avPlayer.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        progress = clamped
    }

    func scheduleHide() {
        hideTask?.cancel()
        guard isPlaying else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.isPlaying else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.showControls = false
                }
            }
        }
    }

    func stop() {
        hideTask?.cancel()
        hideTask = nil
        avPlayer.pause()
        // 关键：视频播完/退出时把 item 摘掉，AVPlayer 才会立刻把音频会话还回来。
        // 只 pause 不放 item 的话，它会继续占着这会儿的播放通道，
        // 音乐这边看着在播、其实一点声都没有（要手动暂停再播才有声）
        avPlayer.replaceCurrentItem(with: nil)
        if let timeObserver {
            avPlayer.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }
}

/// 只给 MV 页用的方向控制：让系统把当前窗口摆到指定方向。
enum MVScreenOrientation {
    static func set(_ mask: UIInterfaceOrientationMask, sceneWidth: CGFloat = 0) {
        apply(mask)

        // 偶发第一次请求被系统忽略，再补两次
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            apply(mask)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            apply(mask)
        }
    }

    private static func apply(_ mask: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let scene else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        UIViewController.attemptRotationToDeviceOrientation()
    }
}


enum MVDragMode {
    case none, seek, brightness, volume
}

enum MVHUD: Equatable {
    case brightness(Double)
    case volume(Double)
    case seek(target: Double, duration: Double)
    case speed
}

private struct MVHUDBar: View {
    let value: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.22)).frame(width: 64, height: 3)
            Capsule().fill(.white.opacity(0.9)).frame(width: 64 * min(max(value, 0), 1), height: 3)
        }
    }
}

final class MVVolumeBridge: ObservableObject {
    private weak var slider: UISlider?

    func attach(_ slider: UISlider) {
        self.slider = slider
    }

    func set(level: Float) {
        slider?.value = min(max(level, 0), 1)
    }
}

/// 藏一个系统音量条，接管右侧上下滑动的音量。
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
