import SwiftUI
import AVFoundation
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
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = MVPlaybackModel()
    @State private var wasMusicPlaying = false
    @State private var isLandscape = false
    @State private var forcedLandscape = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MVVideoLayerView(player: model.avPlayer)
                .ignoresSafeArea()

            if model.isLoading {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
            }

            if model.failed {
                VStack(spacing: 14) {
                    Text("这条视频暂时播不了")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                    Button {
                        dismiss()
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
            }

            if model.showControls && !model.failed {
                controls
                    .transition(.opacity)
            }
        }
        .statusBarHidden(true)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) {
                model.showControls.toggle()
            }
            if model.showControls { model.scheduleHide() }
        }
        .task {
            if player.isPlaying {
                wasMusicPlaying = true
                player.togglePlayPause()
            }
            model.onFinished = { dismiss() }
            await model.load(bvid: mv.bvid)
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { isLandscape = geometry.size.width > geometry.size.height }
                    .onChange(of: geometry.size) { size in
                        isLandscape = size.width > size.height
                    }
            }
        }
        .onDisappear {
            model.stop()
            if forcedLandscape {
                MVScreenOrientation.set(.portrait)
            }
            if wasMusicPlaying && !player.isPlaying {
                player.togglePlayPause()
            }
        }
    }

    private var controls: some View {
        VStack {
            HStack {
                Button {
                    BeansHaptics.tap()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 12)

                Text(mv.title)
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

    private func toggleOrientation() {
        let goingLandscape = !isLandscape
        MVScreenOrientation.set(goingLandscape ? .landscapeRight : .portrait)
        forcedLandscape = goingLandscape
        withAnimation(.easeInOut(duration: 0.2)) {
            isLandscape = goingLandscape
        }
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
    @Published var failed = false
    @Published var showControls = true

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

    func load(bvid: String) async {
        isLoading = true
        failed = false

        guard let detail = await BiliMVClient.shared.detail(bvid: bvid) else {
            fail()
            return
        }
        guard let url = await BiliMVClient.shared.playURL(bvid: bvid, cid: detail.cid) else {
            fail()
            return
        }

        let item = AVPlayerItem(url: url)
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.play()
        isPlaying = true
        isLoading = false
        if detail.duration > 0 { duration = Double(detail.duration) }
        scheduleHide()
    }

    private func fail() {
        isLoading = false
        failed = true
        showControls = true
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
    static func set(_ mask: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let scene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        UIViewController.attemptRotationToDeviceOrientation()
    }
}
