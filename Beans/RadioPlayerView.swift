import SwiftUI

/// 电台播放界面。
///
/// 直播没有进度条、不能倒退（服务器只保留最近几十秒），
/// 所以这里用「正在直播」标识代替进度条，左右两边是切台而不是切歌。
struct RadioPlayerView: View {
    @EnvironmentObject private var radio: RadioManager
    @Environment(\.dismiss) private var dismiss
    @State private var showSleepPicker = false
    @State private var sleepHour = 0
    @State private var sleepMinute = 30
    @State private var showHistory = false
    @State private var showPicker = false
    @State private var downloadMessage: String?
    @State private var showRecordShare = false
    @StateObject private var downloads = RadioDownloadManager.shared
    @StateObject private var guide = RadioProgramGuide.shared
    @StateObject private var recorder = RadioRecorder.shared

    private var station: RadioStation? { radio.currentStation }
    private var program: RadioProgram? { radio.currentProgram }

    private var titleText: String {
        if let station { return station.name }
        if let program { return program.title }
        return "电台"
    }

    private var subtitleText: String {
        if let station {
            var parts: [String] = []
            if !station.frequency.isEmpty { parts.append(station.frequency) }
            if !station.city.isEmpty { parts.append(station.city) } else if !station.province.isEmpty { parts.append(station.province) }
            return parts.joined(separator: " · ")
        }
        if let program { return program.stationName }
        return ""
    }

    private var artworkURL: String {
        station?.cover ?? program?.cover ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Spacer(minLength: 8)

            NavigationLink(value: RadioRoute.detail) {
                StationCover(urlString: artworkURL, size: 268)
                    .shadow(color: .black.opacity(0.18), radius: 26, y: 14)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 32)
            .accessibilityLabel("查看电台资料")

            Spacer(minLength: 16)

            NavigationLink(value: RadioRoute.detail) {
                titleBlock
            }
            .buttonStyle(.plain)

            Spacer(minLength: 24)

            progressArea
                .padding(.horizontal, 24)
                .padding(.bottom, 14)

            transportControls

            actionBar
                .padding(.top, 26)

            if recorder.isRecording {
                recordingBar
                    .padding(.top, 12)
            }

            Spacer(minLength: 16)

            if let message = radio.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .sheet(isPresented: $showSleepPicker) {
            sleepPickerSheet
        }
        .sheet(isPresented: $showHistory) {
            historySheet
        }
        .sheet(isPresented: $showPicker) {
            // 和「最近播放」一样大的窗口，只是内容换成全部电台
            RadioStationPickerView()
                .environmentObject(radio)
        }
        .onChange(of: recorder.finishedURL) { _, url in
            guard url != nil else { return }
            showRecordShare = true
        }
        .sheet(isPresented: $showRecordShare, onDismiss: { cleanupRecording() }) {
            if let url = recorder.finishedURL {
                ShareSheet(items: [url])
            }
        }
        .alert(
            "录音",
            isPresented: Binding(
                get: { recorder.message != nil },
                set: { if !$0 { recorder.message = nil } }
            )
        ) {
            Button("知道了", role: .cancel) { recorder.message = nil }
        } message: {
            Text(recorder.message ?? "")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { downloadMessage != nil },
                set: { if !$0 { downloadMessage = nil } }
            )
        ) {
            Button("知道了", role: .cancel) { downloadMessage = nil }
        } message: {
            Text(downloadMessage ?? "")
        }
        .onAppear {
            // 错误提示只出现一次
            if radio.errorMessage != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                    radio.errorMessage = nil
                }
            }
        }
    }

    // MARK: - 头部

    private var header: some View {
        Text(program == nil ? "正在播放电台" : "节目回听")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
    }

    private var sleepPickerSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 0) {
                    Picker("小时", selection: $sleepHour) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text("\(hour) 小时").tag(hour)
                        }
                    }
                    .pickerStyle(.wheel)
                    .frame(maxWidth: .infinity)

                    Picker("分钟", selection: $sleepMinute) {
                        ForEach(0..<60, id: \.self) { minute in
                            Text("\(minute) 分").tag(minute)
                        }
                    }
                    .pickerStyle(.wheel)
                    .frame(maxWidth: .infinity)
                }

                Button {
                    let total = sleepHour * 60 + sleepMinute
                    radio.startSleepTimer(minutes: max(total, 1))
                    showSleepPicker = false
                } label: {
                    Text("开始计时")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)

                if radio.hasSleepTimer {
                    Button("关掉定时（当前还剩 \(radio.sleepRemainingText)）") {
                        radio.cancelSleepTimer()
                        showSleepPicker = false
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .navigationTitle("定时关闭")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { showSleepPicker = false }
                }
            }
        }
        .presentationDetents([.height(330)])
    }

    // MARK: - 底部功能条

    private var actionBar: some View {
        HStack(alignment: .top, spacing: 0) {
            actionItem(title: "选台", systemImage: "list.bullet") {
                showPicker = true
            }

            actionItem(
                title: radio.hasSleepTimer ? radio.sleepRemainingText : "定时",
                systemImage: "timer",
                tint: radio.hasSleepTimer ? Color.accentColor : Color.secondary
            ) {
                showSleepPicker = true
            }

            actionItem(title: "最近播放", systemImage: "clock.arrow.circlepath") {
                showHistory = true
            }

            favoriteActionItem

            downloadActionItem
        }
        .padding(.horizontal, 8)
    }

    private func actionItem(
        title: String,
        systemImage: String,
        tint: Color = .secondary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .medium))
                    .frame(height: 20)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var downloadActionItem: some View {
        let isDownloaded = program.map { downloads.isDownloaded($0.id) } ?? false
        let isBusy = program.map { downloads.isDownloading($0.id) } ?? false

        actionItem(
            title: isDownloaded ? "已下载" : (isBusy ? "下载中" : "下载"),
            systemImage: isDownloaded ? "checkmark.circle.fill" : "arrow.down.circle",
            tint: isDownloaded ? Color.accentColor : Color.secondary
        ) {
            guard let program, let remote = URL(string: program.audioURL), !program.audioURL.isEmpty else {
                downloadMessage = "直播节目不支持下载，只有回听节目可以下载。"
                return
            }
            if downloads.isDownloaded(program.id) {
                downloadMessage = "这个节目已经下载过了，可以在电台首页的「下载管理」里找到。"
                return
            }
            Task {
                await downloads.download(
                    id: program.id,
                    title: program.title,
                    stationName: program.stationName,
                    date: program.date,
                    cover: program.cover,
                    remote: remote
                )
            }
        }
    }

    @ViewBuilder
    private var favoriteActionItem: some View {
        if let station {
            let liked = radio.isFavorite(station)
            actionItem(
                title: liked ? "已收藏" : "收藏",
                systemImage: liked ? "heart.fill" : "heart",
                tint: liked ? Color.red : Color.secondary
            ) {
                radio.toggleFavorite(station)
            }
        } else if let program {
            let liked = radio.isFavorite(program)
            actionItem(
                title: liked ? "已收藏" : "收藏",
                systemImage: liked ? "heart.fill" : "heart",
                tint: liked ? Color.red : Color.secondary
            ) {
                radio.toggleFavorite(program)
            }
        } else {
            Color.clear.frame(maxWidth: .infinity)
        }
    }

    // MARK: - 最近播放（弹出）

    private var historySheet: some View {
        NavigationStack {
            List {
                if radio.history.isEmpty {
                    Text("还没有听过的台")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(radio.history) { item in
                        Button {
                            radio.play(item)
                            showHistory = false
                        } label: {
                            HStack(spacing: 12) {
                                StationCover(urlString: item.cover, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.body)
                                        .lineLimit(1)
                                    Text(item.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                if radio.currentStation?.resId == item.resId {
                                    Image(systemName: radio.isPlaying ? "waveform" : "pause.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("最近播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清空") {
                        radio.clearHistory()
                    }
                    .disabled(radio.history.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        showHistory = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 标题

    private var titleBlock: some View {
        VStack(spacing: 8) {
            Text(titleText)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 28)

            Text(subtitleText)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    if program == nil {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.red)
                    } else {
                        // 听回听的时候给一条回直播的捷径，省得退回主界面再点一次
                        if let last = radio.lastStation {
                            Button {
                                radio.play(last)
                            } label: {
                                Text("直播")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)

                            Rectangle()
                                .fill(Color.secondary.opacity(0.3))
                                .frame(width: 1, height: 10)
                        }
                        Text("回听")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color(.secondarySystemBackground)))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 2)
            .overlay(alignment: .trailing) {
                // 录音只对直播有意义，回听直接下载就行
                if program == nil {
                    recordButton
                        .padding(.trailing, 24)
                }
            }
        }
    }

    // MARK: - 录音

    /// 直播才有的录音入口，位置在 LIVE 右边、进度条上方
    @ViewBuilder
    private var recordButton: some View {
        if recorder.isRecording {
            Button {
                recorder.stop()
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(.white)
                        .frame(width: 6, height: 6)
                    Text(recordClock(recorder.seconds))
                        .monospacedDigit()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.red))
            }
            .buttonStyle(.plain)
        } else if recorder.isPreparing {
            Button {
                recorder.cancel()
            } label: {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("接通中")
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color.red)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.red.opacity(0.12)))
            }
            .buttonStyle(.plain)
        } else {
            Button {
                guard let station else { return }
                let programName = guide.current(at: Date())?.title ?? ""
                recorder.start(
                    resId: station.resId,
                    name: station.name,
                    cover: station.cover,
                    programTitle: programName
                )
            } label: {
                Image(systemName: "record.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.red.opacity(0.85))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("录一段直播")
        }
    }

    /// 录音中底部的小窗：录了多久、占多大，点停止就走分享
    private var recordingBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 1) {
                Text("正在录音")
                    .font(.footnote.weight(.semibold))
                Text("\(recordClock(recorder.seconds)) · \(sizeText(recorder.bytes))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button {
                recorder.stop()
            } label: {
                Text("停止")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.red))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .padding(.horizontal, 24)
    }

    private func recordClock(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    /// 分享完就把临时录音删掉，App 里不留备份
    private func cleanupRecording() {
        if let url = recorder.finishedURL {
            try? FileManager.default.removeItem(at: url)
        }
        recorder.finishedURL = nil
    }

    private func sizeText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB]
        return formatter.string(fromByteCount: bytes)
    }

    // MARK: - 进度

    @ViewBuilder
    private var progressArea: some View {
        if radio.currentProgram != nil, radio.duration > 0 {
            // 回听：可以拖动的真进度
            VStack(spacing: 2) {
                Slider(
                    value: Binding(
                        get: { min(max(radio.currentTime, 0), max(radio.duration, 1)) },
                        set: { radio.seek(to: $0) }
                    ),
                    in: 0...max(radio.duration, 1)
                )
                .tint(Color.accentColor)

                HStack {
                    Text(clockText(radio.currentTime))
                    Spacer()
                    Text(clockText(radio.duration))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        } else if program == nil {
            liveProgressArea
        }
    }

    /// 直播没法拖，就把这一档节目播到哪了显示出来；
    /// 节目单中间有空档时，改成下一档的倒计时
    private var liveProgressArea: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = RadioProgramGuide.secondsSinceMidnight(context.date)

            if let slot = guide.current(at: context.date) {
                let played = min(max(0, now - slot.start), slot.duration)
                let ratio = slot.duration > 0 ? Double(played) / Double(slot.duration) : 0
                let remain = max(0, slot.end - now)

                VStack(spacing: 8) {
                    LiveScrubBar(
                        ratio: ratio,
                        label: "\(liveClock(played))/\(max(1, slot.duration / 60))"
                    )
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Text("\(slot.title)·时长\(max(1, slot.duration / 60))分钟还剩\(remain / 60)分钟")
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            } else if let next = guide.next(after: context.date) {
                let wait = max(0, next.start - now)
                VStack(spacing: 8) {
                    LiveScrubBar(ratio: 0, label: nil)
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Text("接下来：\(next.title)·\(wait / 60) 分钟后开始")
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// 定时器按秒算出来的「已播 分:秒」，超过一小时也照实显示分钟数，70:30 就是 70 分 30 秒
    private func liveClock(_ seconds: Int) -> String {
        let total = max(0, seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func clockText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    private var transportControls: some View {
        HStack(spacing: 34) {
            Button {
                radio.previousStation()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(radio.canStep ? Color.primary : Color.secondary.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!radio.canStep)

            Button {
                radio.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 78, height: 78)
                    if radio.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: radio.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                radio.nextStation()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(radio.canStep ? Color.primary : Color.secondary.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!radio.canStep)
        }
        .padding(.horizontal, 24)
    }

}

// MARK: - 直播进度条（蜻蜓那种带时间气泡）

/// 一根细进度条，进度点上骑一个黑色小胶囊显示「已播/总分钟」。
/// 气泡到两端会自动贴边，不会跑出轨道。
private struct LiveScrubBar: View {
    let ratio: Double
    /// nil 表示不显示气泡（比如节目空档时）
    let label: String?

    @State private var bubbleWidth: CGFloat = 64

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let clamped = min(max(ratio, 0), 1)
            let headX = width * clamped

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))
                    .frame(height: 4)

                Capsule()
                    .fill(Color.red.opacity(0.75))
                    .frame(width: max(2, headX), height: 4)

                if let label {
                    Text(label)
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.82)))
                        .fixedSize()
                        .background(
                            GeometryReader { inner in
                                Color.clear.preference(key: LiveBubbleWidthKey.self, value: inner.size.width)
                            }
                        )
                        // 气泡中心对准进度点，两端贴边不出界
                        .offset(x: min(max(headX - bubbleWidth / 2, 0), max(0, width - bubbleWidth)))
                }
            }
            .frame(height: 24)
            .onPreferenceChange(LiveBubbleWidthKey.self) { bubbleWidth = $0 }
        }
        .frame(height: 24)
    }
}

private struct LiveBubbleWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 64
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
