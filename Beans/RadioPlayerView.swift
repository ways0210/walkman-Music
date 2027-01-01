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
    @State private var showReplay = false
    @State private var showPodcastList = false
    /// 网络电台从进播放页算起的收听时长
    @State private var liveStartedAt = Date()
    @State private var downloadMessage: String?
    @State private var showRecordShare = false
    /// 播放几秒之后再去后台问通道号，不跟起播抢带宽
    @State private var prefetchTask: Task<Void, Never>?
    @StateObject private var downloads = RadioDownloadManager.shared
    @StateObject private var guide = RadioProgramGuide.shared
    @StateObject private var recorder = RadioRecorder.shared
    @StateObject private var podcastStore = PodcastStore.shared
    @ObservedObject private var clock = RadioPlaybackClock.shared

    private var station: RadioStation? { radio.currentStation }
    private var program: RadioProgram? { radio.currentProgram }

    /// 只有真实电台（蜻蜓／央广／回听节目）才给资料页跳转
    private var showsDetail: Bool {
        if let station { return !station.isNetwork }
        return program != nil && !(program?.isPodcast ?? false)
    }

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

    /// 没台标时色块上那个首字用谁的名字
    private var artworkTitle: String {
        if let station, !station.cover.isEmpty { return station.name }
        if let program, !program.cover.isEmpty { return program.title }
        return station?.name ?? program?.title ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Spacer(minLength: 8)

            if showsDetail {
                NavigationLink(value: RadioRoute.detail) {
                    StationCover(urlString: artworkURL, size: 268, title: artworkTitle)
                        .shadow(color: .black.opacity(0.18), radius: 26, y: 14)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 32)
                .accessibilityLabel("查看电台资料")
            } else {
                StationCover(urlString: artworkURL, size: 268, title: artworkTitle)
                    .shadow(color: .black.opacity(0.18), radius: 26, y: 14)
                    .padding(.horizontal, 32)
            }

            Spacer(minLength: 16)

            if showsDetail {
                NavigationLink(value: RadioRoute.detail) {
                    titleBlock
                }
                .buttonStyle(.plain)
            } else {
                titleBlock
            }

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
        // 停在这一页又真的在放，就把自动锁屏压住；暂停或定时停了自动放开
        .modifier(RadioScreenAwakeModifier(isPlaying: radio.isPlaying))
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
        .sheet(isPresented: $showReplay) {
            if let program, !program.broadcastId.isEmpty {
                // 直接就是这个台的往日节目，点一条就换过去播，不再多跳一层
                NavigationStack {
                    RadioReplayListView(
                        channelId: program.broadcastId,
                        stationName: program.stationName,
                        cover: program.cover,
                        onPlay: { showReplay = false }
                    )
                    .environmentObject(radio)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { showReplay = false }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showPodcastList) {
            podcastListSheet
        }
        .onChange(of: radio.currentStation?.resId) { _, _ in
            liveStartedAt = Date()
            schedulePrefetch()
            // 换台就把节目单换成这一台的：不换的话选台之后还在用上一台的时间表
            if let station = radio.currentStation { guide.load(for: station) }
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
            // 央广台的节目单有时赶上刚启动那一下没拉下来，
            // 这里兜一次：空着就重新拉，别再让播放页顶着空白
            if let station {
                // 同台同天已经拉到过就直接用；没拉过或上次是空的才真发请求
                guide.load(for: station)
            }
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
        Text(headerText)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
    }

    private var headerText: String {
        guard let program else { return "正在播放电台" }
        return program.isPodcast ? "正在播放" : "节目回听"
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
            // 这里跟着「正在放什么」换身份：
            // 播客 → 这个专辑的播放列表；回听 → 这个台的往日回听；直播 → 选台
            if program?.isPodcast == true {
                actionItem(title: "播放列表", systemImage: "list.bullet.rectangle") {
                    showPodcastList = true
                }
            } else if let program, !program.broadcastId.isEmpty {
                actionItem(title: "回听", systemImage: "clock.arrow.circlepath") {
                    showReplay = true
                }
            } else {
                actionItem(title: "选台", systemImage: "list.bullet") {
                    showPicker = true
                }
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
        // 下载入口由远程配置统一控制，关掉就整块不出现
        if DownloadEntranceGate.enabled(.radio) {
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
                guard await MainActor.run(body: { LicenseGate.allowDownload() }) else { return }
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

    @ViewBuilder
    private var historySheet: some View {
        if isPodcastMode {
            podcastHistorySheet
        } else {
            stationHistorySheet
        }
    }

    // MARK: 播客的最近播放

    private var podcastHistorySheet: some View {
        NavigationStack {
            List {
                if radio.podcastHistory.isEmpty {
                    Text("还没听过播客节目")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(radio.podcastHistory) { item in
                        Button {
                            // 从历史重播这一集，把上一张专辑的列表清掉，
                            // 免得播放页的「播放列表」和上下集还是上一张专辑的
                            PodcastStore.shared.clear()
                            radio.play(item)
                            showHistory = false
                        } label: {
                            HStack(spacing: 12) {
                                PodcastCover(urlString: item.cover, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.subheadline)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    HStack(spacing: 6) {
                                        Text(item.stationName)
                                        if !item.date.isEmpty {
                                            Text("·")
                                            Text(item.date)
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                if radio.currentProgram?.id == item.id {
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
                        radio.clearPodcastHistory()
                    }
                    .disabled(radio.podcastHistory.isEmpty)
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

    // MARK: 电台的最近播放

    private var stationHistorySheet: some View {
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
                                StationCover(urlString: item.cover, size: 40, title: item.name)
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

    // MARK: - 播客的播放列表

    private var podcastListSheet: some View {
        NavigationStack {
            List {
                if podcastStore.episodes.isEmpty {
                    Text("这个专辑的节目还没取到，回去重新进一次")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(Array(podcastStore.episodes.enumerated()), id: \.element.id) { pair in
                            let episode = pair.element
                            let playing = program?.id == "pod-\(episode.id)"
                            Button {
                                BeansHaptics.tap()
                                podcastStore.play(episodeId: episode.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Text("\(pair.offset + 1)")
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 26, alignment: .trailing)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(episode.title)
                                            .font(.subheadline)
                                            .foregroundStyle(playing ? Color.accentColor : Color.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        if !episode.dateText.isEmpty || episode.duration > 0 {
                                            HStack(spacing: 5) {
                                                if !episode.dateText.isEmpty { Text(episode.dateText) }
                                                if episode.duration > 0 {
                                                    if !episode.dateText.isEmpty { Text("·") }
                                                    Text(minutesText(episode.duration))
                                                }
                                            }
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 6)
                                    if playing {
                                        Image(systemName: radio.isPlaying ? "waveform" : "pause.fill")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("\(podcastStore.currentShow?.name ?? "") · 共 \(podcastStore.episodes.count) 集")
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("播放列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showPodcastList = false }
                }
            }
        }
    }

    private func minutesText(_ seconds: Int) -> String {
        let m = seconds / 60
        return m >= 60 ? "\(m / 60) 小时 \(m % 60) 分" : "\(m) 分钟"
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
                    } else if isPodcastMode {
                        // 播客是点播，这里放倍速和循环，直播/回听那套对它没意义
                        podcastRateLoopChip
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
                    programTitle: programName,
                    directURL: station.directURL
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

    /// 先把台放起来，等 5 秒再悄悄问录音通道号 —— 只问当前这一个台。
    /// 这样既不跟起播抢带宽，用户点录音时也基本是直接就绪的。
    private func schedulePrefetch() {
        prefetchTask?.cancel()
        guard let station, !station.isNetwork, !station.isCentral else { return }
        let resId = station.resId
        prefetchTask = Task {
            try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            guard radio.isPlaying, radio.currentStation?.resId == resId else { return }
            RadioRecorder.prefetchChannelId(resId: resId)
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
        if radio.currentProgram != nil, clock.duration > 0 {
            // 回听：可以拖动的真进度
            VStack(spacing: 2) {
                Slider(
                    value: Binding(
                        get: { min(max(clock.time, 0), max(clock.duration, 1)) },
                        set: { radio.seek(to: $0) }
                    ),
                    in: 0...max(clock.duration, 1)
                )
                .tint(Color.accentColor)
                HStack {
                    Text(clockText(clock.time))
                    Spacer()
                    Text(clockText(clock.duration))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        } else if station?.isNetwork == true {
            // 网络电台是纯直播流，没有节目单，用「正在直播 + 已听多久」这种直播条
            networkLiveArea
        } else if program == nil {
            liveProgressArea
        }
    }

    /// 网络电台的直播进度：一条满格的直播条 + 本次听了多久
    private var networkLiveArea: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let listened = max(0, Int(context.date.timeIntervalSince(liveStartedAt)))
            VStack(spacing: 8) {
                LiveScrubBar(ratio: 1, label: "LIVE")
                HStack(spacing: 6) {
                    Circle()
                        .fill(radio.isPlaying ? Color.red : Color.secondary)
                        .frame(width: 6, height: 6)
                    Text(radio.isPlaying ? "直播中" : "已暂停")
                    Text("·")
                    Text("已听 \(liveClock(listened))")
                        .monospacedDigit()
                    Spacer(minLength: 0)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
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
            } else {
                // 节目单一条都没有（拉失败了），别留一块纯空白
                VStack(spacing: 8) {
                    LiveScrubBar(ratio: 0, label: nil)
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if guide.isEmpty {
                            Button {
                                if let station { guide.forceLoad(for: station) }
                            } label: {
                                Text("正在直播·节目单没取到，点这里重拉")
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                        } else {
                            // 有编排、只是这会儿正好没排节目（或者刚过零点还没换表）
                            Text("正在直播·这一时段暂无编排")
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption2)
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

    private var isPodcastMode: Bool { program?.isPodcast == true }

    private var rateText: String {
        let r = radio.playbackRate
        if r == 1 { return "1x" }
        if r == 2 || r == 3 { return "\(Int(r))x" }
        return String(format: "%.2gx", Double(r))
    }

    /// 播客播放页的倍速 + 循环胶囊
    private var podcastRateLoopChip: some View {
        HStack(spacing: 6) {
            Button {
                BeansHaptics.tap()
                let options: [Float] = [0.75, 1, 1.5, 2, 3]
                let index = options.firstIndex(of: radio.playbackRate) ?? 1
                radio.setPlaybackRate(options[(index + 1) % options.count])
            } label: {
                Text(rateText)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 1, height: 10)

            Button {
                BeansHaptics.tap()
                podcastStore.advanceRepeatMode()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: podcastStore.repeatMode.icon)
                        .font(.system(size: 9, weight: .bold))
                    Text(podcastStore.repeatMode.title)
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var transportControls: some View {
        // 播客是五颗键：快退 5、上一集、播放、下一集、快进 5。
        // 两个 5 秒键单独摆到最外两端，跟上一集/下一集之间留足空隙，不好误碰。
        if isPodcastMode {
            HStack(spacing: 0) {
                skipButton(seconds: -5, icon: "gobackward.5")
                Spacer(minLength: 36)
                previousButton(size: 20)
                Spacer(minLength: 22)
                playTransportButton
                Spacer(minLength: 22)
                nextButton(size: 20)
                Spacer(minLength: 36)
                skipButton(seconds: 5, icon: "goforward.5")
            }
            .padding(.horizontal, 14)
        } else {
            // 电台就三颗键，聚在中间就行。这里用固定间距，
            // 不能放可拉伸的 Spacer，否则上一台/下一台会被撑到屏幕最边上。
            HStack(spacing: 46) {
                previousButton(size: 24)
                playTransportButton
                nextButton(size: 24)
            }
            .padding(.horizontal, 24)
        }
    }

    private func previousButton(size: CGFloat) -> some View {
        Button {
            if isPodcastMode {
                PodcastStore.shared.step(-1)
            } else {
                radio.previousStation()
            }
        } label: {
            Image(systemName: "backward.end.fill")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(canGoPrevious ? Color.primary : Color.secondary.opacity(0.35))
        }
        .buttonStyle(.plain)
        .disabled(!canGoPrevious)
    }

    private var playTransportButton: some View {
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
    }

    private func nextButton(size: CGFloat) -> some View {
        Button {
            if isPodcastMode {
                PodcastStore.shared.step(1)
            } else {
                radio.nextStation()
            }
        } label: {
            Image(systemName: "forward.end.fill")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(canGoNext ? Color.primary : Color.secondary.opacity(0.35))
        }
        .buttonStyle(.plain)
        .disabled(!canGoNext)
    }

    private var canGoPrevious: Bool {
        isPodcastMode ? PodcastStore.shared.canStep(-1) : radio.canStep
    }

    private var canGoNext: Bool {
        isPodcastMode ? PodcastStore.shared.canStep(1) : radio.canStep
    }

    private func skipButton(seconds: Double, icon: String) -> some View {
        Button {
            BeansHaptics.tap()
            radio.skip(by: seconds)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.primary)
        }
        .buttonStyle(.plain)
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
