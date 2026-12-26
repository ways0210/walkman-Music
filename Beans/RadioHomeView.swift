import SwiftUI

/// 电台入口页。
///
/// 三块内容，跟歌曲完全分开：
/// 1. 我的电台——收藏的台，横向大卡片，点一下就换台；
/// 2. 我的节目——收藏的回听节目（央广录音，永久有效）；
/// 3. 全国电台——省份默认折叠，点开是城市，再点开才是台。
/// 电台内部的页面路由
enum RadioRoute: Hashable {
    case player
    case detail
    case downloads
    case settings
    case region(String)
    /// 回听：某台过去几天的节目录音
    case replay(channelId: String, name: String, cover: String)
}

struct RadioHomeView: View {
    @EnvironmentObject private var radio: RadioManager
    @StateObject private var downloads = RadioDownloadManager.shared

    @State private var searchText = ""
    @State private var path: [RadioRoute] = []
    @State private var showFavorites = false
    @State private var showHistoryPanel = false
    @State private var showDownloadsPanel = false
    /// 长按导出的分享面板
    @State private var showExport = false
    @State private var exportItems: [Any] = []
    @State private var exportingId: String?

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasNowPlaying: Bool {
        radio.currentStation != nil || radio.currentProgram != nil
    }

    /// 正在播的台属于哪个地区：中央台用空字符串表示，和 .region("") 对齐
    private var highlightedRegion: String? {
        guard let station = radio.currentStation else { return nil }
        return station.isCentral ? "" : station.province
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
                List {
                    if isSearching {
                        searchSection
                    } else {
                        quickPanelSection
                        if showFavorites {
                            favoriteContentSection
                        }
                        if showHistoryPanel {
                            historyContentSection
                        }
                        regionGridSection
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle("电台")
                .navigationBarTitleDisplayMode(.large)
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "台名、城市或频率")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            radio.exit()
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 16, weight: .semibold))
                                Text("返回")
                            }
                        }
                        .accessibilityLabel("返回音乐")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            BeansHaptics.tap()
                            path.append(.settings)
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 16, weight: .medium))
                        }
                        .accessibilityLabel("电台设置")
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if hasNowPlaying {
                        miniPlayer
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if radio.currentStation != nil && !isSearching {
                        locateButton(proxy: proxy)
                    }
                }
                .navigationDestination(for: RadioRoute.self) { route in
                    switch route {
                    case .player:
                        RadioPlayerView()
                            .environmentObject(radio)
                    case .detail:
                        RadioDetailView()
                            .environmentObject(radio)
                    case .downloads:
                        RadioDownloadListView {
                            if path.last != .player { path.append(.player) }
                        }
                        .environmentObject(radio)
                    case .settings:
                        RadioSettingsView()
                    case .region(let province):
                        RadioRegionView(province: province) { station, context in
                            tune(to: station, context: context)
                        }
                        .environmentObject(radio)
                    case .replay(let channelId, let name, let cover):
                        RadioReplayListView(channelId: channelId, stationName: name, cover: cover)
                            .environmentObject(radio)
                    }
                }
            }
        }
        .sheet(isPresented: $showExport) {
            ShareSheet(items: exportItems)
        }
    }

    // MARK: - 底部正在播放的小条

    private var miniPlayer: some View {
        HStack(spacing: 10) {
            Button {
                openPlayer()
            } label: {
                HStack(spacing: 10) {
                    StationCover(urlString: miniCover, size: 42)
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

            Button { radio.previousStation() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 15))
                    .frame(width: 30, height: 34)
            }
            .buttonStyle(.plain)
            .disabled(!radio.canStep)

            Button { radio.togglePlayPause() } label: {
                Image(systemName: radio.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17))
                    .frame(width: 32, height: 34)
            }
            .buttonStyle(.plain)

            Button { radio.nextStation() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15))
                    .frame(width: 30, height: 34)
            }
            .buttonStyle(.plain)
            .disabled(!radio.canStep)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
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

    // MARK: - 定位按钮

    private func locateButton(proxy: ScrollViewProxy) -> some View {
        Button {
            guard let station = radio.currentStation else { return }
            BeansHaptics.tap()
            path.append(.region(station.isCentral ? "" : station.province))
        } label: {
            Image(systemName: "scope")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.accentColor))
                .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
        }
        .padding(.trailing, 18)
        .padding(.bottom, 88)
        .accessibilityLabel("定位到正在播放的电台")
    }

    // MARK: - 搜索结果

    private var searchSection: some View {
        Section {
            let results = radio.search(searchText)
            if results.isEmpty {
                Text("没找到这个台，换个关键词试试")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(results.prefix(60)) { station in
                    stationRow(station, context: results)
                }
                if results.count > 60 {
                    Text("还有 \(results.count - 60) 个结果，把关键词再写具体一点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("搜索结果 \(radio.search(searchText).count) 个")
        }
    }

    // MARK: - 三个快捷面板

    private var quickPanelSection: some View {
        Section {
            HStack(spacing: 10) {
                quickButton(
                    title: "我的收藏",
                    systemImage: "heart.fill",
                    tint: .pink,
                    count: radio.favoriteStations.count + radio.favoritePrograms.count,
                    expanded: $showFavorites
                )
                quickButton(
                    title: "最近播放",
                    systemImage: "clock.arrow.circlepath",
                    tint: .blue,
                    count: radio.history.count,
                    expanded: $showHistoryPanel
                )
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 5, trailing: 16))
            .listRowBackground(Color.clear)

            Button {
                BeansHaptics.tap()
                path.append(.downloads)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.green)
                    Text("下载管理")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 2)
                    Text("\(downloads.items.count)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 10, trailing: 16))
            .listRowBackground(Color.clear)
        }
    }

    private func quickButton(
        title: String,
        systemImage: String,
        tint: Color,
        count: Int,
        expanded: Binding<Bool>
    ) -> some View {
        Button {
            BeansHaptics.tap()
            withAnimation(.easeInOut(duration: 0.2)) {
                expanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                Text("\(count)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 我的收藏（展开）

    private var favoriteContentSection: some View {
        Section {
            if radio.favoriteStations.isEmpty && radio.favoritePrograms.isEmpty {
                Text("还没有收藏。去下面的地区里挑一个台，进播放页点心形收藏。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                if !radio.favoriteStations.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(radio.favoriteStations) { station in
                                Button {
                                    tune(to: station, context: radio.favoriteStations)
                                } label: {
                                    FavoriteStationCard(
                                        station: station,
                                        isPlaying: radio.currentStation?.resId == station.resId && radio.isPlaying
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(height: 168)
                }

                ForEach(radio.favoritePrograms) { program in
                    Button {
                        radio.play(program)
                        if path.last != .player { path.append(.player) }
                    } label: {
                        HStack(spacing: 12) {
                            StationCover(urlString: program.cover, size: 42)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(program.title)
                                    .font(.body)
                                    .lineLimit(1)
                                Text("\(program.stationName) · \(program.timeRangeText)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("我的收藏")
        }
    }

    // MARK: - 最近播放（展开）

    private var historyContentSection: some View {
        Section {
            if radio.history.isEmpty {
                Text("还没有听过的台")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(radio.history.prefix(15))) { station in
                    stationRow(station, context: radio.history)
                }
            }
        } header: {
            HStack {
                Text("最近播放")
                Spacer()
                if !radio.history.isEmpty {
                    Button("清空") {
                        radio.clearHistory()
                    }
                    .font(.caption)
                }
            }
        }
    }

    // MARK: - 下载管理（展开）

    private var downloadContentSection: some View {
        Section {
            if downloads.items.isEmpty {
                Text("还没有下载的节目。去电台资料页的「回听」里下，下完就能离线听。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(downloads.items) { item in
                    HStack(spacing: 8) {
                        Button {
                            playDownload(item)
                        } label: {
                            HStack(spacing: 12) {
                                StationCover(urlString: item.cover, size: 42)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.body)
                                        .lineLimit(1)
                                    Text("\(item.stationName) · \(item.date)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if !item.canPlayInside {
                                        Text("App 里放不了，导出到别处听")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 4) {
                                    if exportingId == item.id {
                                        ProgressView()
                                            .frame(width: 20, height: 20)
                                    } else if item.canPlayInside {
                                        Image(systemName: "play.circle.fill")
                                            .font(.system(size: 22))
                                            .foregroundStyle(Color.accentColor)
                                    } else {
                                        Image(systemName: "exclamationmark.circle")
                                            .font(.system(size: 20))
                                            .foregroundStyle(Color.secondary.opacity(0.6))
                                    }
                                    if let size = RadioDownloadStore.sizeText(for: item.id) {
                                        Text(size)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Menu {
                            Button {
                                Task { await exportDownload(item) }
                            } label: {
                                Label("导出到文件", systemImage: "square.and.arrow.up")
                            }
                            Button(role: .destructive) {
                                downloads.remove(item.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.secondary)
                                .frame(width: 30, height: 30)
                                .contentShape(Rectangle())
                        }
                    }
                }

                Button {
                    path.append(.downloads)
                } label: {
                    HStack {
                        Text("全部导出 / 全部删除")
                            .font(.subheadline)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            HStack {
                Text("下载管理")
                Spacer()
                if !downloads.items.isEmpty {
                    Text("\(downloads.items.count) 个 · \(downloads.totalSizeText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("电台下载和歌曲下载完全分开，只在这里能看到。点右边的 ⋯ 可以导出或删除。")
        }
    }

    // MARK: - 地区网格

    private var regionGridSection: some View {
        Section {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                spacing: 10
            ) {
                Button {
                    path.append(.region(""))
                } label: {
                    RegionTile(
                        name: "中央台",
                        count: CentralRadio.stations.count,
                        highlighted: highlightedRegion == ""
                    )
                }
                .buttonStyle(.plain)

                ForEach(RadioStationCatalog.provinces, id: \.self) { province in
                    Button {
                        path.append(.region(province))
                    } label: {
                        RegionTile(
                            name: province,
                            count: RadioStationCatalog.stations(in: province).count,
                            highlighted: highlightedRegion == province
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        } footer: {
            Text("共 \(RadioStationCatalog.all.count) 个地方台 + \(CentralRadio.stations.count) 个央广频率。点一个地区进去选台，台表内置在本地，选台不用联网。")
        }
    }

    // MARK: - 行

    private func stationRow(_ station: RadioStation, context: [RadioStation] = []) -> some View {
        Button {
            tune(to: station, context: context)
        } label: {
            HStack(spacing: 12) {
                StationCover(urlString: station.cover, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(station.name)
                        .font(.body)
                        .lineLimit(1)
                    Text(station.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if radio.currentStation?.resId == station.resId {
                    Image(systemName: radio.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 交互

    private func tune(to station: RadioStation, context: [RadioStation] = []) {
        radio.setContext(context.isEmpty ? [station] : context)
        radio.play(station)
        if path.last != .player { path.append(.player) }
    }

    private func openPlayer() {
        if path.last != .player { path.append(.player) }
    }

    /// 放已下载的节目（走本地文件，不碰网络）
    private func playDownload(_ item: RadioDownloadItem) {
        // 放不了的就不跳转，免得进去只看到一句「放不了」
        guard item.canPlayInside else { return }
        radio.play(
            RadioProgram(
                id: item.id,
                title: item.title,
                stationName: item.stationName,
                broadcastId: "",
                date: item.date,
                audioURL: "",
                duration: 0,
                cover: item.cover
            )
        )
        if path.last != .player { path.append(.player) }
    }

    /// 长按导出：先把 aac 封成标准 m4a，再交给系统分享
    private func exportDownload(_ item: RadioDownloadItem) async {
        exportingId = item.id
        if let url = await RadioExportService.prepare(item) {
            exportItems = [url]
            showExport = true
        }
        exportingId = nil
    }
}

// MARK: - 收藏电台的大卡片

private struct FavoriteStationCard: View {
    let station: RadioStation
    let isPlaying: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StationCover(urlString: station.cover, size: 116)
                .overlay(alignment: .bottomTrailing) {
                    if isPlaying {
                        Image(systemName: "waveform")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(Circle().fill(Color.accentColor))
                            .padding(6)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(station.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(station.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 116, alignment: .leading)
        }
    }
}

// MARK: - 台标

struct StationCover: View {
    let urlString: String
    var size: CGFloat = 48

    init(urlString: String, size: CGFloat = 48) {
        self.urlString = urlString
        self.size = size
    }

    init(station: RadioStation, size: CGFloat = 48) {
        self.urlString = station.cover
        self.size = size
    }

    private var corner: CGFloat { size * 0.2 }

    var body: some View {
        Group {
            if let url = URL(string: urlString), !urlString.isEmpty {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(Color.secondary.opacity(0.12))
            .overlay {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(.secondary)
            }
    }
}
