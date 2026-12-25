import SwiftUI

/// 电台资料页：台标、热度、简介、节目单/回听。
///
/// 地方台的节目录音来自蜻蜓的 lcache（最近一周左右），按节目单里那一档的起止时间拼地址，
/// 央广的节目录音来自官方云听接口，永久有效。
struct RadioDetailView: View {
    @EnvironmentObject private var radio: RadioManager
    @StateObject private var downloads = RadioDownloadManager.shared

    @State private var detail: RadioChannelDetail?
    @State private var channelId: String?
    @State private var weekly: [Int: [RadioProgramItem]] = [:]
    @State private var replayDays: [RadioReplayService.Day] = RadioReplayService.recentDays()
    @State private var selectedDayKey: String = RadioReplayService.recentDays().first?.dateKey ?? ""
    /// key = "yyyyMMdd|节目 id"，value = 已确认可播的录音地址
    @State private var replayURLs: [String: URL] = [:]
    @State private var probing = false

    @State private var centralItems: [RadioProgramItem] = []
    @State private var centralDayOffset: Int = 1
    @State private var isLoading = true
    @State private var loadingEcho = false
    @State private var showFullSummary = false

    private var station: RadioStation? { radio.currentStation }
    private var isCentral: Bool { station?.isCentral ?? false }

    var body: some View {
        List {
            headerSection

            if isCentral {
                echoSection
            } else {
                scheduleSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(station?.name ?? "电台")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onChange(of: centralDayOffset) { _, _ in
            Task { await loadEcho() }
        }
    }

    // MARK: - 头部资料

    private var headerSection: some View {
        Section {
            HStack(spacing: 14) {
                StationCover(urlString: detail?.cover ?? station?.cover ?? "", size: 76)

                VStack(alignment: .leading, spacing: 6) {
                    Text(detail?.title ?? station?.name ?? "电台")
                        .font(.headline)
                        .lineLimit(2)

                    if let audience = detail?.audience, audience > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "flame.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                            Text(formatted(audience))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let rank = detail?.rank, rank > 0, let title = detail?.rankTitle, !title.isEmpty {
                        Text("\(title)类电台排名第 \(rank)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)

            if let summary = detail?.summary, !summary.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(showFullSummary ? nil : 3)
                        .animation(.easeInOut(duration: 0.2), value: showFullSummary)

                    Button(showFullSummary ? "收起" : "展开") {
                        showFullSummary.toggle()
                    }
                    .font(.caption)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("电台资料")
        }
    }

    // MARK: - 央广回听

    private var echoSection: some View {
        Section {
            Picker("日期", selection: $centralDayOffset) {
                Text("今天").tag(1)
                Text("昨天").tag(2)
                Text("前天").tag(3)
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            if loadingEcho {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在取节目…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if centralItems.isEmpty {
                Text("这一天还没有可回听的节目")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(centralItems) { item in
                    programRow(item, playable: true)
                }
            }
        } header: {
            Text("节目回听")
        } footer: {
            Text("央广的节目录音永久保存，点一下就能回听。")
        }
    }

    // MARK: - 地方台节目单 + 回听

    private var scheduleSection: some View {
        Section {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在取节目单…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if weekly.isEmpty {
                Text("这个台暂时没有节目单")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                dayChips

                if probing {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在找这一天的录音…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(currentPrograms) { item in
                    replayRow(item)
                }
            }
        } header: {
            Text("节目单 · 回听")
        } footer: {
            Text("有播放按钮的档可以回听，点一下从这一档的开头放起。蜻蜓的录音大约保留最近一周，今天还没播完的档暂时没有。")
        }
    }

    private var dayChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(replayDays) { day in
                    Button {
                        guard selectedDayKey != day.dateKey else { return }
                        selectedDayKey = day.dateKey
                        Task { await loadReplay(for: day) }
                    } label: {
                        Text(day.label)
                            .font(.footnote.weight(selectedDayKey == day.dateKey ? .semibold : .regular))
                            .foregroundStyle(selectedDayKey == day.dateKey ? Color.accentColor : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(
                                    selectedDayKey == day.dateKey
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

    private var selectedDay: RadioReplayService.Day? {
        replayDays.first { $0.dateKey == selectedDayKey }
    }

    private var currentPrograms: [RadioProgramItem] {
        guard let day = selectedDay else { return [] }
        return weekly[day.weekday] ?? []
    }

    private func replayRow(_ item: RadioProgramItem) -> some View {
        let live = isLive(item)
        let key = "\(selectedDayKey)|\(item.id)"
        let url = replayURLs[key]

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.body)
                        .lineLimit(1)
                    if live {
                        Text("直播中")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.red))
                    }
                }
                Text(item.timeRange)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if live {
                Button {
                    if let station { radio.play(station) }
                } label: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.red)
                }
                .buttonStyle(.plain)
            } else if let url {
                HStack(spacing: 10) {
                    Button {
                        playReplay(item, url: url)
                    } label: {
                        Image(systemName: "play.circle")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)

                    downloadControl(replayItem(item, url: url))
                }
            } else if probing {
                ProgressView()
                    .frame(width: 22, height: 22)
            } else {
                Text(item.end.isEmpty ? "无回放" : "无录音")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 央广行

    private func programRow(_ item: RadioProgramItem, playable: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                guard playable else { return }
                playProgram(item)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.title)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if isLive(item) {
                                Text("直播中")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.red))
                            }
                        }
                        Text(item.timeRange)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)

            if playable {
                downloadControl(item)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func downloadControl(_ item: RadioProgramItem) -> some View {
        if let local = downloads.localURL(for: item.id) {
            Menu {
                ShareLink(item: local) {
                    Label("导出到别处", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    downloads.remove(item.id)
                } label: {
                    Label("删除下载", systemImage: "trash")
                }
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.green)
            }
        } else if downloads.isDownloading(item.id) {
            ProgressView()
                .frame(width: 20, height: 20)
        } else {
            Button {
                Task { await startDownload(item) }
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 动作

    private func playProgram(_ item: RadioProgramItem) {
        radio.play(
            RadioProgram(
                id: item.id,
                title: item.title,
                stationName: station?.name ?? "",
                broadcastId: CentralRadio.contentId(from: station?.resId ?? "") ?? "",
                date: echoDateString,
                audioURL: item.audioURL,
                duration: 0,
                cover: station?.cover ?? ""
            )
        )
    }

    /// 把地方台的一档节目包成可播放/可下载的回听条目
    private func replayItem(_ item: RadioProgramItem, url: URL) -> RadioProgramItem {
        RadioProgramItem(
            id: replayIdentifier(item),
            title: item.title,
            start: item.start,
            end: item.end,
            audioURL: url.absoluteString
        )
    }

    private func replayIdentifier(_ item: RadioProgramItem) -> String {
        "qt-\(channelId ?? "")-\(selectedDayKey)-\(item.id)"
    }

    private func playReplay(_ item: RadioProgramItem, url: URL) {
        radio.play(
            RadioProgram(
                id: replayIdentifier(item),
                title: item.title,
                stationName: station?.name ?? "",
                broadcastId: channelId ?? "",
                date: replayDateString,
                audioURL: url.absoluteString,
                duration: durationSeconds(item),
                cover: detail?.cover ?? station?.cover ?? ""
            )
        )
    }

    private func startDownload(_ item: RadioProgramItem) async {
        guard let remote = URL(string: item.audioURL) else { return }
        await downloads.download(
            id: item.id,
            title: item.title,
            stationName: station?.name ?? "",
            date: isCentral ? echoDateString : replayDateString,
            cover: station?.cover ?? "",
            remote: remote
        )
    }

    private func durationSeconds(_ item: RadioProgramItem) -> Int {
        guard let s = seconds(item.start), let e = seconds(item.end), e > s else { return 0 }
        return e - s
    }

    private func seconds(_ text: String) -> Int? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    /// 这一档是不是正在直播（只有今天才可能）
    private func isLive(_ item: RadioProgramItem) -> Bool {
        let isToday = isCentral ? (centralDayOffset == 1) : (selectedDay?.isToday ?? false)
        guard isToday, !item.start.isEmpty, !item.end.isEmpty else { return false }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let now = formatter.string(from: Date())
        return now >= String(item.start.prefix(5)) && now < String(item.end.prefix(5))
    }

    /// 这一档是不是已经播完了（播完才可能有录音）
    private func hasEnded(_ item: RadioProgramItem) -> Bool {
        guard let end = seconds(item.end) else { return false }
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let now = (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
        return end <= now
    }

    // MARK: - 加载

    private func load() async {
        guard let station else { return }
        isLoading = true

        if CentralRadio.contentId(from: station.resId) != nil {
            isLoading = false
            await loadEcho()
            return
        }

        guard let cid = await RadioMetaService.channelId(forResId: station.resId) else {
            isLoading = false
            return
        }
        channelId = cid
        async let detailTask = RadioMetaService.detail(channelId: cid)
        async let billsTask = RadioMetaService.weeklyPlaybills(channelId: cid)
        let (d, b) = await (detailTask, billsTask)
        detail = d
        weekly = b
        isLoading = false

        if let today = replayDays.first {
            await loadReplay(for: today)
        }
    }

    /// 探这一天每一档到底有没有录音
    private func loadReplay(for day: RadioReplayService.Day) async {
        guard let channelId else { return }
        let items = weekly[day.weekday] ?? []
        guard !items.isEmpty else {
            probing = false
            return
        }

        probing = true
        var found: [String: URL] = [:]
        let cid = channelId
        let dateKey = day.dateKey
        let isToday = day.isToday
        var jobs: [(id: String, start: String, end: String)] = []
        for item in items where !(isToday && !hasEnded(item)) {
            jobs.append((item.id, item.start, item.end))
        }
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
        replayURLs.merge(found) { _, new in new }
        probing = false
    }

    private func loadEcho() async {
        guard let station, let contentId = CentralRadio.contentId(from: station.resId) else { return }
        loadingEcho = true
        centralItems = await RadioMetaService.centralPrograms(contentId: contentId, date: echoDateString)
        loadingEcho = false
    }

    private var echoDateString: String {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: -(centralDayOffset - 1), to: Date()) ?? Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 地方台回听用的日期（就是选中的那一天）
    private var replayDateString: String {
        guard let day = selectedDay else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day.date)
    }

    private func formatted(_ value: Int) -> String {
        if value >= 10000 {
            return String(format: "%.1f 万", Double(value) / 10000)
        }
        return "\(value)"
    }
}
