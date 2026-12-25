import SwiftUI

/// 电台资料页：台标、热度、简介、节目单。
///
/// 地方台的节目单来自蜻蜓，只能看不能听（蜻蜓不给地方台录音）；
/// 央广的节目来自官方接口，录音永久有效，可以直接回听。
struct RadioDetailView: View {
    @EnvironmentObject private var radio: RadioManager

    @State private var detail: RadioChannelDetail?
    @State private var days: [RadioDayPrograms] = []
    @State private var selectedDay: Int = 1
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
                    Button {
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
                    } label: {
                        programRow(item, playable: true)
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("节目回听")
        } footer: {
            Text("央广的节目录音永久保存，点一下就能回听。")
        }
    }

    // MARK: - 地方台节目单

    private var scheduleSection: some View {
        Section {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在取节目单…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if days.isEmpty {
                Text("这个台暂时没有节目单")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Picker("日期", selection: $selectedDay) {
                    ForEach(days) { day in
                        Text(day.label).tag(day.dayIndex)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

                if let day = days.first(where: { $0.dayIndex == selectedDay }) {
                    ForEach(day.programs) { item in
                        programRow(item, playable: false)
                    }
                }
            }
        } header: {
            Text("节目单")
        } footer: {
            Text("节目单来自蜻蜓 FM。地方台只提供节目时间，不提供录音，所以这里只能看、不能回听。")
        }
    }

    private func programRow(_ item: RadioProgramItem, playable: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(item.timeRange)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if playable {
                Image(systemName: "play.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.vertical, 2)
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

        guard let channelId = await RadioMetaService.channelId(forResId: station.resId) else {
            isLoading = false
            return
        }
        async let detailTask = RadioMetaService.detail(channelId: channelId)
        async let billsTask = RadioMetaService.playbills(channelId: channelId)
        let (d, b) = await (detailTask, billsTask)
        detail = d
        days = b
        isLoading = false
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

    private func formatted(_ value: Int) -> String {
        if value >= 10000 {
            return String(format: "%.1f 万", Double(value) / 10000)
        }
        return "\(value)"
    }
}
