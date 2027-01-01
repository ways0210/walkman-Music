import SwiftUI
import Combine
import AVFoundation

/// 剪铃声的请求：从「本地歌曲」或「下载管理」带过来的一条完整音频文件
struct RingtoneRequest: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let artist: String
}

/// 剪铃声面板：整首歌是一条可拖的区间条，两头把手随便拖；
/// 也能一边听一边「设为起点 / 设为终点」打点；时间还能 ±0.1 秒微调。
/// 淡入淡出是否启用、多长、默认铃声秒数都记在设置里，一次设定一直有效。
struct RingtoneMakerSheet: View {
    let request: RingtoneRequest

    /// 试听来源：不播 / 播选中的这一段 / 播真剪出来的成品
    private enum PreviewMode {
        case none, segment, product
    }

    @Environment(\.dismiss) private var dismiss
    @State private var duration: Double = 0
    @State private var start: Double = 0
    @State private var end: Double = RingtoneMakerService.defaultLength
    @State private var analyzing = true
    @State private var saving = false
    @State private var message: String?
    @State private var player: AVPlayer?
    @State private var playhead: Double = 0
    @State private var playing = false
    @State private var previewMode: PreviewMode = .none
    /// 成品试听用的临时文件，以及它是按哪一组参数剪的（改参数就作废重剪）
    @State private var previewFile: URL?
    @State private var previewKey = ""
    @State private var buildingPreview = false
    /// 「我的铃声」列表
    @State private var showLibrary = false
    /// 拖中段整体平移时的锚点，起手时记一次，拖动过程都按它算
    @State private var panAnchor: (start: Double, end: Double)?

    // 淡入淡出与默认时长：一次设定就一直有效，所以落在 UserDefaults 里
    @AppStorage(RingtoneMakerService.FadeKeys.fadeInEnabled) private var fadeInEnabled = true
    @AppStorage(RingtoneMakerService.FadeKeys.fadeInLength) private var fadeInLength = RingtoneMakerService.defaultFadeIn
    @AppStorage(RingtoneMakerService.FadeKeys.fadeOutEnabled) private var fadeOutEnabled = true
    @AppStorage(RingtoneMakerService.FadeKeys.fadeOutLength) private var fadeOutLength = RingtoneMakerService.defaultFadeOut
    @AppStorage(RingtoneMakerService.FadeKeys.defaultLength) private var defaultRingtoneLength = RingtoneMakerService.defaultLength

    private var length: Double { max(0, end - start) }
    private var currentKey: String { String(format: "%.1f-%.1f-%.2f-%.2f", start, end, fadeInEnabled ? fadeInLength : 0, fadeOutEnabled ? fadeOutLength : 0) }
    private var previewDirty: Bool { previewFile == nil || previewKey != currentKey }

    /// 选区允许的最短/最长：正常是 10–40 秒，整首歌比 10 秒还短的就把全曲当铃声
    private var minLen: Double { min(RingtoneMakerService.minLength, max(0.5, duration)) }
    private var maxLen: Double {
        guard duration > 0 else { return RingtoneMakerService.maxLength }
        return min(RingtoneMakerService.maxLength, duration)
    }

    private var fade: RingtoneMakerService.Fade {
        RingtoneMakerService.Fade(
            fadeIn: fadeInEnabled ? fadeInLength : nil,
            fadeOut: fadeOutEnabled ? fadeOutLength : nil
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 42, height: 5)
                .padding(.top, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    rangeBlock
                    playbackBlock
                    nudgeBlock
                    previewBlock
                    fadeBlock
                    hint
                    if let message {
                        Text(message)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansAmber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 12)
            }

            saveButton
        }
        .background(Color.beansBackground.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .sheet(isPresented: $showLibrary) {
            RingtoneLibraryView()
        }
        .task { await prepare() }
        .onDisappear {
            stopPlayback()
            cleanupPreviewFile()
        }
        .onReceive(Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()) { _ in
            guard let current = player else { return }
            let seconds = current.currentTime().seconds
            if seconds.isFinite { playhead = max(0, seconds) }

            if playing {
                let total = current.currentItem?.duration.seconds ?? 0
                if total.isFinite, total > 0, seconds >= total - 0.08 {
                    current.pause()
                    playing = false
                    previewMode = .none
                }
            }
            if previewMode == .segment, seconds >= end - 0.05 {
                current.seek(to: CMTime(seconds: start, preferredTimescale: 600))
            }
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("剪为铃声")
                    .font(BeansFont.appFont(19, .bold))
                    .foregroundStyle(Color.beansLabel)
                Text(request.title)
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
                if analyzing {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.7)
                        Text("正在找副歌…")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                }
            }

            Spacer(minLength: 0)

            // 右上角：「我的铃声」历史列表
            Button {
                BeansHaptics.select()
                showLibrary = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "bell.badge")
                        .font(.system(size: 15, weight: .semibold))
                    Text("我的铃声")
                        .font(BeansFont.appFont(10, .medium))
                }
                .foregroundStyle(Color.beansAmber)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.beansAmber.opacity(0.14)))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 区间条（整首可拖）

    private var rangeBlock: some View {
        VStack(spacing: 10) {
            HStack {
                Text("整首")
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text("\(Precise.time(start)) → \(Precise.time(end))  ·  \(Precise.seconds(length))")
                    .font(BeansFont.appFont(11, .semibold))
                    .foregroundStyle(Color.beansAmber)
            }

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.beansComment.opacity(0.16))
                        .frame(height: 6)
                        .frame(maxHeight: .infinity, alignment: .center)

                    Capsule()
                        .fill(Color.beansAmber.opacity(0.30))
                        .frame(width: max(0, position(end, width) - position(start, width)), height: 6)
                        .offset(x: position(start, width))
                        .frame(maxHeight: .infinity, alignment: .center)

                    // 中段整体平移：按住选中那一段直接拖，整段窗口在整首歌上滑，长度不变
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: max(1, position(end, width) - position(start, width)), height: 26)
                        .offset(x: position(start, width))
                        .contentShape(Rectangle())
                        .gesture(panGesture(width: width))

                    // 播放头
                    Capsule()
                        .fill(Color.beansLabel.opacity(0.55))
                        .frame(width: 2, height: 18)
                        .offset(x: position(playhead, width))
                        .frame(maxHeight: .infinity, alignment: .center)

                    handleView
                        .offset(x: position(start, width) - 11)
                        .gesture(handleDrag(isStart: true, width: width))
                    handleView
                        .offset(x: position(end, width) - 11)
                        .gesture(handleDrag(isStart: false, width: width))
                }
                .frame(height: 26)
                .coordinateSpace(name: "ringtoneRange")
            }
            .frame(height: 26)
            .disabled(analyzing || duration <= 0)

            HStack(spacing: 6) {
                Text("按住中间那段能整段拖到歌里任意位置；拖两边圆点改长度；也能边听边点「设为起点 / 设为终点」")
                    .font(BeansFont.appFont(10))
                    .foregroundStyle(Color.beansComment)
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(Color.beansCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var handleView: some View {
        Circle()
            .fill(Color.beansAmber)
            .frame(width: 22, height: 22)
            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 2))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .contentShape(Circle())
    }

    /// 把秒数换成条上的横向坐标
    private func position(_ seconds: Double, _ width: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        let ratio = min(max(0, seconds), duration) / duration
        return CGFloat(ratio) * width
    }

    private func handleDrag(isStart: Bool, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("ringtoneRange"))
            .onChanged { value in
                guard duration > 0 else { return }
                let seconds = Double(value.location.x / width) * duration
                if isStart {
                    setStart(seconds)
                } else {
                    setEnd(seconds)
                }
            }
    }

    // MARK: - 整首播放 / 打点

    private var playbackBlock: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    toggleWholePlayback()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(playing ? "暂停" : "整首播放")
                            .font(BeansFont.appFont(12, .semibold))
                    }
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.beansAmber.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .disabled(analyzing || duration <= 0)

                Text("\(Precise.time(playhead)) / \(Precise.time(duration))")
                    .font(BeansFont.appFont(11).monospacedDigit())
                    .foregroundStyle(Color.beansComment)
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                markButton("设为起点", icon: "arrow.right.to.line") {
                    setStart(playhead)
                }
                markButton("设为终点", icon: "arrow.left.to.line") {
                    setEnd(playhead)
                }
            }
            .disabled(analyzing || duration <= 0)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(Color.beansCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func markButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.select()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(BeansFont.appFont(12, .semibold))
            }
            .foregroundStyle(Color.beansLabel)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(Capsule().fill(Color.beansComment.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 微调

    private var nudgeBlock: some View {
        VStack(spacing: 10) {
            HStack {
                Text("起点")
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                nudgeButton("−1s") { nudgeStart(-1) }
                nudgeButton("−0.1s") { nudgeStart(-0.1) }
                nudgeButton("+0.1s") { nudgeStart(0.1) }
                nudgeButton("+1s") { nudgeStart(1) }
            }
            HStack {
                Text("终点")
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                nudgeButton("−1s") { nudgeEnd(-1) }
                nudgeButton("−0.1s") { nudgeEnd(-0.1) }
                nudgeButton("+0.1s") { nudgeEnd(0.1) }
                nudgeButton("+1s") { nudgeEnd(1) }
            }
        }
        .disabled(analyzing || duration <= 0)
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(Color.beansCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func nudgeButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.select()
            action()
        } label: {
            Text(title)
                .font(BeansFont.appFont(11, .semibold))
                .foregroundStyle(Color.beansAmber)
                .frame(minWidth: 48, minHeight: 28)
                .background(Capsule().fill(Color.beansAmber.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 试听

    private var previewBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                pillButton(
                    title: previewMode == .segment ? "停止" : "试听选段",
                    icon: previewMode == .segment ? "stop.fill" : "play.fill",
                    busy: false
                ) {
                    toggleSegmentPreview()
                }
                pillButton(
                    title: previewMode == .product ? "停止" : (previewDirty ? "生成并试听成品" : "试听成品"),
                    icon: previewMode == .product ? "stop.fill" : "waveform",
                    busy: buildingPreview
                ) {
                    playProductPreview()
                }
            }
            Text("「试听选段」直接播这一段，快；「试听成品」是真的剪出来再播，淡入淡出和最终效果都在里面。")
                .font(BeansFont.appFont(10))
                .foregroundStyle(Color.beansComment)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pillButton(
        title: String,
        icon: String,
        busy: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView().scaleEffect(0.7)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(BeansFont.appFont(12, .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.beansAmber)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(Color.beansAmber.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .disabled(analyzing || duration <= 0 || busy)
    }

    // MARK: - 淡入淡出

    private var fadeBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("淡入淡出")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text("一次设定，以后都按这个来")
                    .font(BeansFont.appFont(10))
                    .foregroundStyle(Color.beansComment)
            }

            Toggle(isOn: $fadeInEnabled) {
                Text("开头淡入")
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansLabel)
            }
            .tint(Color.beansAmber)
            if fadeInEnabled {
                HStack(spacing: 10) {
                    Slider(
                        value: $fadeInLength,
                        in: RingtoneMakerService.minFade...RingtoneMakerService.maxFade,
                        step: 0.01
                    )
                    .tint(Color.beansAmber)
                    Text(String(format: "%.2fs", fadeInLength))
                        .font(BeansFont.appFont(11).monospacedDigit())
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 46, alignment: .trailing)
                }
            }

            Toggle(isOn: $fadeOutEnabled) {
                Text("结尾淡出")
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansLabel)
            }
            .tint(Color.beansAmber)
            if fadeOutEnabled {
                HStack(spacing: 10) {
                    Slider(
                        value: $fadeOutLength,
                        in: RingtoneMakerService.minFade...RingtoneMakerService.maxFade,
                        step: 0.01
                    )
                    .tint(Color.beansAmber)
                    Text(String(format: "%.2fs", fadeOutLength))
                        .font(BeansFont.appFont(11).monospacedDigit())
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 46, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(Color.beansCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("剪好存在「我的铃声」里（右上角进），能单个或批量导出、删除。文件是苹果认的 .m4r：电脑拖进 Finder 就是系统铃声，手机上用库乐队打开也能直接导出成铃声。注意系统铃声最长 40 秒，超过的部分系统设铃声时会自己截掉。")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var saveButton: some View {
        Button {
            Task { await save() }
        } label: {
            HStack(spacing: 8) {
                if saving {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "bell.badge.fill")
                }
                Text(saving ? "正在剪…" : "保存到我的铃声")
            }
            .font(BeansFont.appFont(15, .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Capsule().fill(Color.beansAmber))
        }
        .buttonStyle(.plain)
        .disabled(saving || analyzing || duration <= 0)
        .opacity(saving || analyzing || duration <= 0 ? 0.6 : 1)
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
    }

    // MARK: - 区间逻辑

    /// 设起点。以前是硬夹在 [end-maxLen, end-minLen] 里，起点往左一拖就顶住不动、
    /// 「设为起点」按了也没反应——因为对面那个头没让路。现在起点说了算，
    /// 区间超长了就把终点往后推，不够短就把终点往前收。
    private func setStart(_ value: Double) {
        guard duration > 0 else { return }
        let newStart = round1(min(max(0, value), max(0, duration - minLen)))
        start = newStart
        if end > newStart + maxLen {
            end = round1(min(duration, newStart + maxLen))
        }
        if end < newStart + minLen {
            end = round1(min(duration, newStart + minLen))
        }
        stopPreviewOnly()
    }

    /// 设终点。终点说了算，起点往前后让路，道理同上。
    private func setEnd(_ value: Double) {
        guard duration > 0 else { return }
        let newEnd = round1(min(max(start + minLen, value), duration))
        end = newEnd
        if newEnd - start > maxLen {
            start = round1(max(0, newEnd - maxLen))
        }
        if newEnd - start < minLen {
            start = round1(max(0, newEnd - minLen))
        }
        stopPreviewOnly()
    }

    /// 拖中间那一段：整个区间一起平移，长度不变，
    /// 想剪整首的哪个位置直接把窗口滑过去，不用先拖一个头再拖另一个头。
    private func panGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("ringtoneRange"))
            .onChanged { value in
                guard duration > 0 else { return }
                if panAnchor == nil {
                    panAnchor = (start, end)
                }
                guard let anchor = panAnchor else { return }
                let span = max(minLen, anchor.end - anchor.start)
                let delta = Double(value.translation.width / width) * duration
                var newStart = anchor.start + delta
                newStart = min(max(0, newStart), max(0, duration - span))
                start = round1(newStart)
                end = round1(min(duration, newStart + span))
                stopPreviewOnly()
            }
            .onEnded { _ in
                panAnchor = nil
            }
    }

    private func nudgeStart(_ delta: Double) {
        setStart(round1(start + delta))
    }

    private func nudgeEnd(_ delta: Double) {
        setEnd(round1(end + delta))
    }

    private func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    // MARK: - 播放

    private func prepare() async {
        guard duration <= 0 else { return }
        let asset = AVURLAsset(url: request.url)
        let loaded = max(0, (try? await asset.load(.duration))?.seconds ?? 0)
        guard loaded > 0 else {
            analyzing = false
            message = "读不出这个文件的时长，可能文件已经没了"
            return
        }
        duration = loaded

        // 默认铃声长度用上次设的那个；短音频就整段
        var wantLength = defaultRingtoneLength
        if wantLength < RingtoneMakerService.minLength || wantLength > RingtoneMakerService.maxLength {
            wantLength = RingtoneMakerService.defaultLength
        }
        wantLength = min(wantLength, max(0.5, loaded))

        let suggested = await RingtoneMakerService.suggestStart(
            url: request.url,
            length: wantLength,
            duration: loaded
        )
        let safeStart = min(max(0, suggested), max(0, loaded - wantLength))
        start = round1(safeStart)
        end = round1(min(loaded, safeStart + wantLength))
        analyzing = false
    }

    /// 整首播放：从播放头位置继续
    private func toggleWholePlayback() {
        if playing {
            stopPlayback()
            return
        }
        BeansHaptics.select()
        startPlayback(seekTo: playhead, mode: .none)
    }

    /// 试听选段：跳到这里播，到终点就回到起点循环
    private func toggleSegmentPreview() {
        if previewMode == .segment {
            stopPlayback()
            return
        }
        BeansHaptics.select()
        startPlayback(seekTo: start, mode: .segment)
    }

    /// 每次播放都新建一个 AVPlayer：旧的实例留着会把上一条播放状态带过来
    private func startPlayback(seekTo seconds: Double, mode: PreviewMode) {
        player?.pause()
        let p = AVPlayer()
        p.replaceCurrentItem(with: AVPlayerItem(url: request.url))
        p.seek(
            to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { _ in
            p.play()
        }
        player = p
        playhead = max(0, seconds)
        playing = true
        previewMode = mode
    }

    private func stopPlayback() {
        player?.pause()
        playing = false
        previewMode = .none
    }

    /// 改区间时只停掉试听，不动播放头
    private func stopPreviewOnly() {
        if previewMode != .none {
            player?.pause()
            playing = false
            previewMode = .none
        }
    }

    /// 试听成品：按当前参数真剪一份临时文件出来再播
    private func playProductPreview() {
        if previewMode == .product {
            stopPlayback()
            return
        }
        BeansHaptics.select()
        Task { @MainActor in
            if previewDirty {
                buildingPreview = true
                cleanupPreviewFile()
                previewFile = try? await RingtoneMakerService.export(
                    source: request.url,
                    start: start,
                    length: length,
                    title: request.title,
                    fade: fade
                )
                previewKey = currentKey
                buildingPreview = false
            }
            guard let file = previewFile else {
                message = "试听没剪出来，换个位置再试"
                return
            }
            message = nil
            player?.pause()
            let p = AVPlayer()
            p.replaceCurrentItem(with: AVPlayerItem(url: file))
            p.play()
            player = p
            playhead = 0
            playing = true
            previewMode = .product
        }
    }

    private func cleanupPreviewFile() {
        if let file = previewFile {
            try? FileManager.default.removeItem(at: file)
        }
        previewFile = nil
        previewKey = ""
    }

    // MARK: - 保存

    private func save() async {
        guard !saving else { return }
        saving = true
        message = nil
        stopPlayback()
        do {
            // 成品试听剪过、参数也没改，直接拿这一份入库，不重复剪
            let reused = previewFile != nil && previewKey == currentKey
            let file: URL
            if reused, let cached = previewFile {
                file = cached
            } else {
                file = try await RingtoneMakerService.export(
                    source: request.url,
                    start: start,
                    length: length,
                    title: request.title,
                    fade: fade
                )
            }
            let saved = RingtoneLibrary.save(audio: file, title: request.title)
            if !reused {
                try? FileManager.default.removeItem(at: file)
            }
            // 这次的铃声长度也记下来，下次直接按这个开
            defaultRingtoneLength = length
            BeansHaptics.medium()
            if let saved {
                message = "已存进「我的铃声」：\(saved.lastPathComponent)"
            } else {
                message = "存进「我的铃声」失败了，换个位置再试一次"
            }
            saving = false
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            dismiss()
            return
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "保存失败，换个位置再试一次"
        }
        saving = false
    }
}

/// 时间显示：铃声道具里那种「分:秒.十分之一」，看着比整秒精确
private enum Precise {
    static func time(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        let minute = tenths / 600
        let second = (tenths / 10) % 60
        let tenth = tenths % 10
        return String(format: "%d:%02d.%d", minute, second, tenth)
    }

    static func seconds(_ value: Double) -> String {
        String(format: "%.1f 秒", value)
    }
}
