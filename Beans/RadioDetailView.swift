import SwiftUI

/// 电台资料页：台标、热度、简介、今天的节目单。
///
/// 电台每天编排差不多，所以节目单只列当天，不铺一周；
/// 想补听播过的档，走右上角的「回听」。
struct RadioDetailView: View {
    @EnvironmentObject private var radio: RadioManager
    @StateObject private var downloads = RadioDownloadManager.shared
    @StateObject private var reminders = RadioReminderCenter.shared

    /// 进来时把台存一份：播回听节目时 currentStation 会被清空，
    /// 不能一直读 RadioManager，否则播放回听再回来看就全空了。
    @State private var subject: RadioStation?
    @State private var detail: RadioChannelDetail?
    @State private var channelId: String?
    @State private var weekly: [Int: [RadioProgramItem]] = [:]

    @State private var centralItems: [RadioProgramItem] = []
    /// 正在把某一档临时下到本地、准备播的那一条
    @State private var preparingId: String?
    @State private var centralDayOffset: Int = 1
    @State private var isLoading = true
    @State private var loadingEcho = false
    @State private var showFullSummary = false

    private var isCentral: Bool { subject?.isCentral ?? false }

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
        .navigationTitle(subject?.name ?? "电台")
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
                StationCover(urlString: detail?.cover ?? subject?.cover ?? "", size: 76,
                             title: detail?.title ?? subject?.name ?? "电台")

                VStack(alignment: .leading, spacing: 6) {
                    Text(detail?.title ?? subject?.name ?? "电台")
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
                    centralRow(item)
                }
            }
        } header: {
            Text("节目回听")
        } footer: {
            Text("央广的节目录音永久保存，点一下就能回听。")
        }
    }

    // MARK: - 地方台：今天的节目

    private var scheduleSection: some View {
        Section {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在取节目单…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if todayPrograms.isEmpty {
                Text("这个台暂时没有节目单")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(todayPrograms) { item in
                    todayRow(item)
                }
            }
        } header: {
            HStack(spacing: 8) {
                Text("今天的节目")
                Spacer(minLength: 0)
                if let channelId {
                    NavigationLink(
                        value: RadioRoute.replay(
                            channelId: channelId,
                            name: subject?.name ?? "",
                            cover: detail?.cover ?? subject?.cover ?? ""
                        )
                    ) {
                        Text("回听")
                            .font(.footnote.weight(.medium))
                    }
                }
            }
        } footer: {
            Text("电台每天编排差不多，这里只列今天。想补听前几天播过的，点右上角「回听」；想追还没开始的节目，点右边的铃铛，开播前一分钟提醒你。")
        }
    }

    private var todayPrograms: [RadioProgramItem] {
        let weekday = Calendar.current.component(.weekday, from: Date())
        return weekly[weekday] ?? []
    }

    private func todayRow(_ item: RadioProgramItem) -> some View {
        let live = isLive(item)
        let canRemind = !live && channelId != nil
            && startSeconds(item.start) > RadioProgramGuide.secondsSinceMidnight()
        let rid = reminderId(item)

        return HStack(spacing: 6) {
            Button {
                if let subject { radio.play(subject) }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.title)
                                .font(.body)
                                .foregroundStyle(live ? Color.red : Color.primary)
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
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.red)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canRemind {
                Button {
                    reminders.toggle(reminder(item))
                } label: {
                    Image(systemName: reminders.isOn(rid) ? "bell.fill" : "bell")
                        .font(.system(size: 16))
                        .foregroundStyle(reminders.isOn(rid) ? Color.orange : Color.secondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }

    private var todayKey: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private func reminderId(_ item: RadioProgramItem) -> String {
        "\(channelId ?? "")|\(todayKey)|\(item.start)"
    }

    private func startSeconds(_ text: String) -> Int {
        RadioProgramGuide.seconds(text) ?? Int.max
    }

    private func reminder(_ item: RadioProgramItem) -> RadioReminder {
        RadioReminder(
            id: reminderId(item),
            stationResId: subject?.resId ?? "",
            stationName: subject?.name ?? "",
            cover: detail?.cover ?? subject?.cover ?? "",
            channelId: channelId ?? "",
            programTitle: item.title,
            date: todayKey,
            start: RadioProgramGuide.seconds(item.start) ?? 0,
            end: RadioProgramGuide.seconds(item.end) ?? 0
        )
    }

    // MARK: - 央广行

    private func centralRow(_ item: RadioProgramItem) -> some View {
        HStack(spacing: 12) {
            Button {
                playCentral(item)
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

            if preparingId == item.id {
                ProgressView()
                    .frame(width: 20, height: 20)
            } else {
                Button {
                    playCentral(item)
                } label: {
                    Image(systemName: isPlayingCentral(item) ? "pause.circle.fill" : "play.circle")
                        .font(.system(size: 23))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播这一档")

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

    private func playCentral(_ item: RadioProgramItem) {
        // 央广这个接口只给整包文件，播放器没法在线流播（一拉就卡住不出声），
        // 所以点播放先落到临时区，下完用本地文件播。
        // 正式下载还是走右边的下载按钮，那个才进「下载管理」。
        if let local = RadioDownloadStore.localURL(for: item.id) {
            playCentralLocal(item, url: local)
            return
        }
        guard let remote = URL(string: item.audioURL) else {
            radio.errorMessage = "这一档的录音地址不对"
            return
        }
        if let temp = RadioReplayTempCache.localURL(id: item.id, remote: remote) {
            playCentralLocal(item, url: temp)
            return
        }
        preparingId = item.id
        Task { @MainActor in
            let local = await RadioReplayTempCache.fetch(remote: remote, id: item.id)
            if preparingId == item.id { preparingId = nil }
            guard let local else {
                radio.errorMessage = "这一档没下下来，稍后再试"
                return
            }
            playCentralLocal(item, url: local)
        }
    }

    /// 已经在本地的（正式下载或临时区），直接把 file 地址交给播放器
    private func playCentralLocal(_ item: RadioProgramItem, url: URL) {
        radio.play(
            RadioProgram(
                id: item.id,
                title: item.title,
                stationName: subject?.name ?? "",
                broadcastId: CentralRadio.contentId(from: subject?.resId ?? "") ?? "",
                date: echoDateString,
                audioURL: url.absoluteString,
                duration: 0,
                cover: subject?.cover ?? ""
            )
        )
    }

    /// 是不是正在放这一档
    private func isPlayingCentral(_ item: RadioProgramItem) -> Bool {
        radio.currentProgram?.id == item.id && radio.isPlaying
    }

    private func startDownload(_ item: RadioProgramItem) async {
        guard await MainActor.run(body: { LicenseGate.allowDownload() }) else { return }
        guard let remote = URL(string: item.audioURL) else { return }
        await downloads.download(
            id: item.id,
            title: item.title,
            stationName: subject?.name ?? "",
            date: echoDateString,
            cover: subject?.cover ?? "",
            remote: remote
        )
    }

    /// 这一档是不是正在直播（只有今天才可能）
    private func isLive(_ item: RadioProgramItem) -> Bool {
        let isToday = isCentral ? (centralDayOffset == 1) : true
        guard isToday, !item.start.isEmpty, !item.end.isEmpty else { return false }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let now = formatter.string(from: Date())
        return now >= String(item.start.prefix(5)) && now < String(item.end.prefix(5))
    }

    // MARK: - 加载

    private func load() async {
        if subject == nil { subject = radio.currentStation ?? radio.lastStation }
        guard let station = subject else {
            isLoading = false
            return
        }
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
    }

    private func loadEcho() async {
        guard let station = subject, let contentId = CentralRadio.contentId(from: station.resId) else { return }
        loadingEcho = true
        let items = await RadioMetaService.centralPrograms(contentId: contentId, date: echoDateString)
        // 回听列表只列真能听的：还没播到的节目官方不给录音地址，列出来也点不动
        centralItems = items.filter { !$0.audioURL.isEmpty }
        // 「今天」这一档顺手灌给节目单，播放页马上就有「正在播什么 / 接下来什么」，
        // 不用等它自己再请求一次（那条路偶尔会赶上刚启动，一次没拉到就空着）
        if centralDayOffset == 1, !items.isEmpty {
            RadioProgramGuide.shared.adopt(items, resId: station.resId)
        }
        loadingEcho = false
    }

    private var echoDateString: String {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: -(centralDayOffset - 1), to: Date()) ?? Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func formatted(_ value: Int) -> String {
        if value >= 10000 {
            return String(format: "%.1f 万", Double(value) / 10000)
        }
        return "\(value)"
    }
}
