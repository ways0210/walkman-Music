import SwiftUI

/// 回听：某台过去几天的节目录音。
///
/// 节目单只显示当天（电台编排每天差不多），想听播过的档就进这里。
/// 录音来自蜻蜓的 lcache，一周左右，能播也能下下来。
struct RadioReplayListView: View {
    let channelId: String
    let stationName: String
    let cover: String
    /// 点一条开始播之后要做什么（放在弹层里时用来顺手把弹层收掉）
    var onPlay: (() -> Void)? = nil

    @EnvironmentObject private var radio: RadioManager
    @StateObject private var downloads = RadioDownloadManager.shared

    @State private var days: [RadioReplayService.Day] = RadioReplayService.recentDays()
    @State private var selectedKey: String = ""
    @State private var weekly: [Int: [RadioProgramItem]] = [:]
    @State private var urls: [String: URL] = [:]
    @State private var loading = true
    @State private var probing = false

    private var selectedDay: RadioReplayService.Day? {
        days.first { $0.dateKey == selectedKey }
    }

    private var currentPrograms: [RadioProgramItem] {
        guard let day = selectedDay else { return [] }
        return weekly[day.weekday] ?? []
    }

    var body: some View {
        List {
            Section {
                dayChips

                if loading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在取节目单…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else if currentPrograms.isEmpty {
                    Text("这一天没有节目")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    if probing {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在找这天的录音…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(currentPrograms) { item in
                        row(item)
                    }
                }
            } footer: {
                Text("有播放按钮的档可以回听，能拖进度、也能下载。蜻蜓的录音大约保留最近一周。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("回听 · \(stationName)")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if radio.currentStation != nil || radio.currentProgram != nil {
                miniBar
            }
        }
        .task { await load() }
    }

    // MARK: - 底部小窗

    private var miniBar: some View {
        HStack(spacing: 10) {
            NavigationLink(value: RadioRoute.player) {
                HStack(spacing: 10) {
                    StationCover(urlString: miniCover, size: 40, title: miniTitle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(miniTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(miniSubtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)

            Button { radio.togglePlayPause() } label: {
                Image(systemName: radio.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 2)
    }

    private var miniCover: String {
        radio.currentStation?.cover ?? radio.currentProgram?.cover ?? ""
    }

    private var miniTitle: String {
        if let station = radio.currentStation { return station.name }
        if let program = radio.currentProgram { return program.title }
        return ""
    }

    private var miniSubtitle: String {
        if let station = radio.currentStation { return station.subtitle }
        if let program = radio.currentProgram { return program.stationName }
        return ""
    }

    private var dayChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(days) { day in
                    Button {
                        guard selectedKey != day.dateKey else { return }
                        selectedKey = day.dateKey
                        Task { await probe(day) }
                    } label: {
                        Text(day.label)
                            .font(.footnote.weight(selectedKey == day.dateKey ? .semibold : .regular))
                            .foregroundStyle(selectedKey == day.dateKey ? Color.accentColor : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(
                                    selectedKey == day.dateKey
                                        ? Color.accentColor.opacity(0.16)
                                        : Color.secondary.opacity(0.12)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
    }

    private func row(_ item: RadioProgramItem) -> some View {
        let key = "\(selectedKey)|\(item.id)"
        let url = urls[key]
        let identifier = replayIdentifier(item)
        let playing = radio.currentProgram?.id == identifier && radio.isPlaying

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.body)
                        .foregroundStyle(playing ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                    if playing {
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(item.timeRange)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if let url {
                Button {
                    play(item, url: url)
                } label: {
                    Image(systemName: playing ? "waveform.circle.fill" : "play.circle")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)

                downloadControl(item, url: url)
            } else if probing {
                ProgressView()
                    .frame(width: 22, height: 22)
            } else {
                Text("无录音")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func downloadingIndicator(_ identifier: String) -> some View {
        if let fraction = downloads.progressValue(for: identifier), fraction > 0 {
            VStack(alignment: .trailing, spacing: 3) {
                ProgressView(value: min(max(fraction, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(.green)
                    .frame(width: 56)
                Text("\(Int((min(max(fraction, 0), 1)) * 100))%")
                    .font(.system(size: 9, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.green)
            }
            .frame(width: 56)
        } else {
            ProgressView()
                .frame(width: 20, height: 20)
        }
    }

    @ViewBuilder
    private func downloadControl(_ item: RadioProgramItem, url: URL) -> some View {
        let identifier = replayIdentifier(item)
        if let local = downloads.localURL(for: identifier) {
            Menu {
                ShareLink(item: local) {
                    Label("导出到别处", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    downloads.remove(identifier)
                } label: {
                    Label("删除下载", systemImage: "trash")
                }
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.green)
            }
        } else if downloads.isDownloading(identifier) {
            downloadingIndicator(identifier)
        } else {
            Button {
                Task {
                    guard await MainActor.run(body: { LicenseGate.allowDownload() }) else { return }
                    await downloads.download(
                        id: identifier,
                        title: item.title,
                        stationName: stationName,
                        date: dateString,
                        cover: cover,
                        remote: url
                    )
                }
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 动作

    private func play(_ item: RadioProgramItem, url: URL) {
        radio.play(
            RadioProgram(
                id: replayIdentifier(item),
                title: item.title,
                stationName: stationName,
                broadcastId: channelId,
                date: dateString,
                audioURL: url.absoluteString,
                duration: duration(item),
                cover: cover
            )
        )
        onPlay?()
    }

    private func replayIdentifier(_ item: RadioProgramItem) -> String {
        "qt-\(channelId)-\(selectedKey)-\(item.id)"
    }

    private var dateString: String {
        guard let day = selectedDay else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day.date)
    }

    private func duration(_ item: RadioProgramItem) -> Int {
        guard let s = seconds(item.start), let e = seconds(item.end), e > s else { return 0 }
        return e - s
    }

    private func seconds(_ text: String) -> Int? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    // MARK: - 加载

    private func load() async {
        if selectedKey.isEmpty {
            // 默认停在昨天：回听一般是想补听刚播过的
            selectedKey = days.count > 1 ? days[1].dateKey : (days.first?.dateKey ?? "")
        }
        loading = true
        weekly = await RadioMetaService.weeklyPlaybills(channelId: channelId)
        loading = false
        if let day = selectedDay {
            await probe(day)
        }
    }

    private func probe(_ day: RadioReplayService.Day) async {
        let items = weekly[day.weekday] ?? []
        guard !items.isEmpty else { return }

        probing = true
        let cid = channelId
        let dateKey = day.dateKey
        var jobs: [(id: String, start: String, end: String)] = []
        for item in items where !(day.isToday && !hasEnded(item)) {
            jobs.append((item.id, item.start, item.end))
        }

        var found: [String: URL] = [:]
        await withTaskGroup(of: (String, URL?).self) { group in
            for job in jobs {
                group.addTask {
                    let url = await RadioReplayService.resolve(
                        channelId: cid,
                        dateKey: dateKey,
                        start: job.start,
                        end: job.end
                    )
                    return (dateKey + "|" + job.id, url)
                }
            }
            for await (key, url) in group {
                if let url { found[key] = url }
            }
        }
        urls.merge(found) { _, new in new }
        probing = false
    }

    private func hasEnded(_ item: RadioProgramItem) -> Bool {
        guard let end = seconds(item.end) else { return false }
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let now = (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
        return end <= now
    }
}
