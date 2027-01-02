import SwiftUI
import AVKit
import UIKit

// MARK: - 视频层

/// 画面层。用系统的 AVPlayerViewController 来渲染，不自己拿 AVPlayerLayer 铺。
/// 自己铺那层没有尺寸概念，容器一塌就只剩声音、画面全黑——别走回头路。
/// 系统控制条关掉，外面的标题、关闭、全屏按钮还是我们自己画。
struct LiveVideoLayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = false
        controller.view.backgroundColor = .black
        controller.videoGravity = .resizeAspect
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
    }
}

// MARK: - 频道列表

struct LiveTVView: View {
    @EnvironmentObject private var player: PlayerManager

    @State private var nowPlaying: [String: String] = [:]
    @State private var selected: TVChannel?
    @State private var refreshTask: Task<Void, Never>?
    @State private var showSettings = false
    @State private var revision = 0
    @State private var groupFilter: String?
    /// 顶部搜索：只按台名过滤，不打网络
    @State private var searchText = ""
    /// 只看收藏
    @State private var favoritesOnly = false
    /// 台列表缓存一份在这里。每次重绘都去读本地存储解码一遍会卡，尤其订阅源几百个台的时候
    @State private var allChannels: [TVChannel] = []

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                groupRail
                ScrollView {
                    if shownChannels.isEmpty {
                        emptyHint
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(shownChannels) { channel in
                                Button {
                                    open(channel)
                                } label: {
                                    LiveChannelCard(
                                        channel: channel,
                                        nowPlaying: nowPlaying[LiveTVStore.channelKey(channel.name)]
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        LiveFavoriteStore.toggle(channel.name)
                                        BeansHaptics.tap()
                                        revision += 1
                                    } label: {
                                        Label(LiveFavoriteStore.isFavorite(channel.name) ? "取消收藏" : "加入收藏",
                                              systemImage: LiveFavoriteStore.isFavorite(channel.name) ? "heart.slash" : "heart")
                                    }
                                }
                            }
                        }
                        .id(revision)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .padding(.bottom, 24)
                    }
                }
                .refreshable {
                    // 下拉就把远程配置、内置订阅、订阅源台表、节目单一起走一遍，
                    // 不用退出去重进
                    await manualRefresh()
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("直播")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .foregroundStyle(Color.beansAmber)
                }
            }
        }
        .task {
            // 进直播先问一句远程配置要不要更新，跟电台那边共用同一套时间策略
            await RadioCatalogStore.refreshIfNeeded()
            // 远程配置里带的常驻订阅源（作者每天重建那种），第一次见到就装进订阅列表
            LiveTVUserStore.installBuiltinSubscriptions()
            await MainActor.run { reloadChannels() }
            // 订阅源超过 6 小时没刷的，后台顺手刷一遍：作者那边加了台这边自动跟上。
            // 第一次要逐条验源，几百条会跑一两分钟，别挡着先看现有的台。
            Task {
                await LiveTVUserStore.syncStaleSubscriptions()
                await MainActor.run { reloadChannels() }
            }
            await loadNowPlaying()
            startAutoRefresh()
        }
        .onDisappear {
            refreshTask?.cancel()
            refreshTask = nil
        }
        .sheet(isPresented: $showSettings) {
            LiveTVSettingsSheet {
                reloadChannels()
                Task { await loadNowPlaying() }
            }
        }
        .fullScreenCover(item: $selected, onDismiss: {
            revision += 1
        }) { channel in
            LiveTVPlayerView(
                channel: channel,
                allChannels: allChannels,
                onPick: { picked in
                    selected = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        selected = picked
                    }
                }
            )
        }
    }

    private func reloadChannels() {
        allChannels = LiveTVStore.channels
        // 分组筛的组没了就退回全部，不然会白屏
        if let groupFilter, !groups.contains(groupFilter) {
            self.groupFilter = nil
        }
    }

    /// 下拉刷新：远程配置 → 内置订阅 → 所有订阅源强制重拉 → 节目单。
    /// 平时进页面只刷超过 6 小时的源，这里是不管多久都刷一遍。
    private func manualRefresh() async {
        await RadioCatalogStore.refreshNow()
        LiveTVUserStore.installBuiltinSubscriptions()
        await MainActor.run { reloadChannels() }
        await LiveTVUserStore.syncStaleSubscriptions(force: true)
        await MainActor.run { reloadChannels() }
        await loadNowPlaying()
    }

    private var groups: [String] {
        var seen: [String] = []
        for channel in allChannels {
            let group = channel.group ?? "其他"
            if !seen.contains(group) { seen.append(group) }
        }
        let order = ["中央台", "卫视", "地方台", "自定义"]
        return seen.sorted { a, b in
            let ia = order.firstIndex(of: a) ?? order.count
            let ib = order.firstIndex(of: b) ?? order.count
            if ia != ib { return ia < ib }
            return a < b
        }
    }

    private var shownChannels: [TVChannel] {
        var list = allChannels
        if favoritesOnly {
            list = list.filter { LiveFavoriteStore.isFavorite($0.name) }
        } else if let groupFilter {
            list = list.filter { ($0.group ?? "其他") == groupFilter }
        }
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !keyword.isEmpty {
            list = list.filter { $0.name.lowercased().contains(keyword) }
        }
        return list
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            TextField("搜台名，比如 CCTV1、湖南", text: $searchText)
                .font(.system(size: 14))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private var emptyHint: some View {
        VStack(spacing: 8) {
            Image(systemName: favoritesOnly ? "heart" : "magnifyingglass")
                .font(.system(size: 26))
            Text(favoritesOnly
                 ? "还没收藏台，在播放页点小心心，或者在列表上长按卡片"
                 : "没找到这个台，换个词试试")
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
        .padding(.horizontal, 30)
    }

    private var groupRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                groupChip(nil, title: "全部", count: allChannels.count)
                favoriteChip
                ForEach(groups, id: \.self) { group in
                    groupChip(group, title: group, count: channelCount(in: group))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(Color(.systemGroupedBackground))
    }

    /// 每个分类底下有多少个台，直接标在分类名后面
    private func channelCount(in group: String) -> Int {
        allChannels.reduce(0) { $0 + (($1.group ?? "其他") == group ? 1 : 0) }
    }

    private var favoriteCount: Int {
        let names = allChannels.map { $0.name }
        return names.reduce(0) { $0 + (LiveFavoriteStore.isFavorite($1) ? 1 : 0) }
    }

    private func chipLabel(_ title: String, count: Int, highlighted: Bool) -> some View {
        HStack(spacing: 3) {
            Text(title)
                .font(.system(size: 13, weight: highlighted ? .semibold : .regular))
            Text("\(count)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .opacity(highlighted ? 0.9 : 0.5)
        }
        .foregroundStyle(highlighted ? Color.white : Color.primary)
        .lineLimit(1)
    }

    private var favoriteChip: some View {
        Button {
            BeansHaptics.tap()
            favoritesOnly.toggle()
            if favoritesOnly { groupFilter = nil }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: favoritesOnly ? "heart.fill" : "heart")
                    .font(.system(size: 11))
                chipLabel("收藏", count: favoriteCount, highlighted: favoritesOnly)
            }
            .foregroundStyle(favoritesOnly ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(favoritesOnly
                        ? Color.beansAmber
                        : Color.beansAmber.opacity(0.10))
            .overlay(
                Capsule().stroke(
                    Color.beansAmber.opacity(favoritesOnly ? 0 : 0.18),
                    lineWidth: 0.6
                )
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func groupChip(_ group: String?, title: String, count: Int) -> some View {
        Button {
            BeansHaptics.tap()
            favoritesOnly = false
            groupFilter = group
        } label: {
            chipLabel(title, count: count, highlighted: groupFilter == group)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(groupFilter == group
                            ? Color.beansAmber
                            : Color.beansAmber.opacity(0.10))
                .overlay(
                    Capsule().stroke(
                        Color.beansAmber.opacity(groupFilter == group ? 0 : 0.18),
                        lineWidth: 0.6
                    )
                )
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func open(_ channel: TVChannel) {
        // 一个音频出声：视频一开，音乐和电台都让位
        if player.isPlaying { player.togglePlayPause() }
        RadioManager.shared.pause()
        selected = channel
    }

    private func startAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(30, LiveTVStore.refreshInterval)) * 1_000_000_000)
                if Task.isCancelled { return }
                await loadNowPlaying()
            }
        }
    }

    /// 卡片上「正在播」：央视有 code 的走 CNTV 接口，卫视和地方台走第三方整份 XMLTV。
    /// 台名归一当 key，同一个台不管挂了几条线路都共用一条节目单。
    private func loadNowPlaying() async {
        var result: [String: String] = [:]

        let xmltv = await LiveTVXMLTV.load()
        for channel in allChannels where (channel.code ?? "").isEmpty {
            let key = LiveTVStore.channelKey(channel.name)
            if let slot = xmltv[key]?.first(where: { $0.isOnAir }) {
                result[key] = slot.title
            }
        }

        let list = allChannels.filter { ($0.code ?? "").isEmpty == false }
        guard !list.isEmpty else {
            await MainActor.run { nowPlaying = result }
            return
        }
        let batchSize = 6
        var index = 0
        while index < list.count {
            let slice = Array(list[index..<min(index + batchSize, list.count)])
            let batch = await withTaskGroup(of: (String, String?).self) { group -> [(String, String?)] in
                for channel in slice {
                    group.addTask {
                        let key = LiveTVStore.channelKey(channel.name)
                        let title = await LiveTVStore.nowPlaying(code: channel.code ?? "")
                        return (key, title)
                    }
                }
                var out: [(String, String?)] = []
                for await item in group { out.append(item) }
                return out
            }
            for (key, title) in batch {
                if let title { result[key] = title }
            }
            index += batchSize
            if index < list.count {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        await MainActor.run {
            nowPlaying = result
        }
    }
}

// MARK: - 频道卡片

private struct LiveChannelCard: View {
    let channel: TVChannel
    let nowPlaying: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.9))
                if let logo = channel.logo, let url = URL(string: logo) {
                    // 换成带磁盘缓存的台标：第二次启动不再从头下一遍
                    LiveLogoView(url: url, shortName: shortName)
                        .padding(22)
                } else {
                    tvPlaceholder
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(channel.name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.top, 8)

            Text(nowPlaying ?? "　")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.top, 2)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var tvPlaceholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "tv")
                .font(.system(size: 26))
                .foregroundStyle(.white.opacity(0.75))
            Text(shortName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
        }
    }

    private var shortName: String {
        channel.name.split(separator: " ").first.map(String.init) ?? channel.name
    }
}

/// 带磁盘缓存的台标。缓存命中就直接出图，没命中才下，下完落盘下次不用再拉。
private struct LiveLogoView: View {
    let url: URL
    let shortName: String

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                placeholder
            }
        }
        .task(id: url) {
            if let hit = LiveLogoCache.shared.cached(url) {
                image = hit
                return
            }
            image = await LiveLogoCache.shared.load(url)
        }
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "tv")
                .font(.system(size: 26))
                .foregroundStyle(.white.opacity(0.75))
            Text(shortName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
        }
    }
}

// MARK: - 直播设置

struct LiveTVSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var subscriptions: [LiveTVSubscription] = LiveTVSubscriptionStore.all
    @State private var singleChannels: [TVChannel] = []
    @State private var name = ""
    @State private var url = ""
    @State private var pulling = false
    @State private var importing = false
    @State private var refreshingId: String?
    @State private var message: String?

    var onChange: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if subscriptions.isEmpty {
                        Text("还没贴过列表。下面贴一个 .m3u 地址，台会自己读出来，作者更新了也能跟着刷。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(subscriptions) { sub in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 10) {
                                    Text(sub.name)
                                        .font(.system(size: 15, weight: .medium))
                                    if isBuiltin(sub) {
                                        Text("内置")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Color.beansAmber)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.beansAmber.opacity(0.15))
                                            .clipShape(Capsule())
                                    }
                                    Spacer()
                                    Button {
                                        refresh(sub)
                                    } label: {
                                        if refreshingId == sub.id {
                                            ProgressView()
                                        } else {
                                            Image(systemName: "arrow.clockwise")
                                                .foregroundStyle(Color.beansAmber)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(refreshingId != nil)
                                }
                                Text(detailText(sub))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if !isBuiltin(sub) {
                                    Button(role: .destructive) {
                                        deleteSubscription(sub)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("订阅源（.m3u 列表）")
                } footer: {
                    Text("台是每次现拉的：进直播页时超过 6 小时没刷的会自动刷一遍，也能点右边的圈手动刷。作者那边加了台、换了地址，刷新就能跟上，不用重新贴。带「内置」标签的那个是远程配置下发的，只给刷新不给删；自己贴的往左滑能连台带源一起删。")
                }

                Section {
                    TextField("名称（不填也行，我自己起名）", text: $name)
                        .textInputAutocapitalization(.never)
                    TextField("地址：一条 m3u8 流，或者一个 .m3u 播放列表", text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button {
                        addChannel()
                    } label: {
                        HStack {
                            Label(importing ? "正在读这个地址…" : "加进来", systemImage: "plus.circle.fill")
                            Spacer()
                            if importing { ProgressView() }
                        }
                    }
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || importing)
                } header: {
                    Text("加台 / 贴播放列表")
                } footer: {
                    Text("一条 m3u8 流：加一个台。\n一个 .m3u 列表：存成订阅源，把里面的台按它自己的分组铺开，重复的跳过。")
                }

                Section {
                    if singleChannels.isEmpty {
                        Text("没有单独加的台")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(singleChannels) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).font(.system(size: 15, weight: .medium))
                                Text(item.stream)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .onDelete { index in
                            for i in index { LiveTVUserStore.remove(id: singleChannels[i].id) }
                            reload()
                            onChange()
                        }
                    }
                } header: {
                    Text("单独加的台")
                } footer: {
                    Text("往左滑可以删。这些台只存在本机，远程配置怎么改都不会动它。")
                }

                Section {
                    Button {
                        pullRemote()
                    } label: {
                        HStack {
                            Label(pulling ? "正在拉取…" : "现在重新拉一次配置", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if pulling { ProgressView() }
                        }
                    }
                    .disabled(pulling)
                } header: {
                    Text("央视台和远程台")
                } footer: {
                    Text("现在一共 \(LiveTVStore.channels.count) 个台。进直播时会自动按设置里的拉取策略更新一次，这里可以手动立刻拉。")
                }

                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("直播设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { reload() }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(Color.beansAmber)
                }
            }
        }
    }

    private func detailText(_ sub: LiveTVSubscription) -> String {
        var parts = ["\(sub.count) 个台"]
        if let lastAt = sub.lastAt, lastAt > 0 {
            let formatter = DateFormatter()
            formatter.dateFormat = "MM-dd HH:mm"
            parts.append("上次刷 " + formatter.string(from: Date(timeIntervalSince1970: lastAt)))
        } else {
            parts.append("还没刷成功过")
        }
        return parts.joined(separator: " · ")
    }

    private func reload() {
        subscriptions = LiveTVSubscriptionStore.all
        singleChannels = LiveTVUserStore.channels.filter { $0.subId == nil }
    }

    /// 远程配置下发的常驻源（id 带 bi- 前缀）算内置：只给刷新、不给删。
    /// 怕哪天看着眼生顺手划掉了，配置那边又恢复不回来。
    private func isBuiltin(_ sub: LiveTVSubscription) -> Bool {
        sub.id.hasPrefix("bi-")
    }

    private func deleteSubscription(_ sub: LiveTVSubscription) {
        LiveTVUserStore.removeSubscription(id: sub.id)
        reload()
        message = "删掉了，它名下的台也一起清掉了"
        onChange()
    }

    private func refresh(_ sub: LiveTVSubscription) {
        guard refreshingId == nil else { return }
        refreshingId = sub.id
        message = nil
        Task {
            let result = await LiveTVUserStore.syncSubscription(id: sub.id)
            await MainActor.run {
                refreshingId = nil
                reload()
                if result.count < 0 {
                    message = "这次没拉到，上次那些台还留着。过一会儿再试一次。"
                } else {
                    var text = "刷好了，现在 \(result.count) 个台"
                    if result.skipped > 0 {
                        text += "（另有 \(result.skipped) 个是 rtp 组播，手机播不了，跳过了）"
                    }
                    message = text
                }
                onChange()
            }
        }
    }

    private func addChannel() {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, address.lowercased().hasPrefix("http") else {
            message = "地址要以 http 或 https 开头"
            return
        }
        importing = true
        message = nil
        Task {
            let result = await LiveTVUserStore.addSource(name: name, url: address)
            await MainActor.run {
                importing = false
                switch result.kind {
                case .playlist:
                    name = ""
                    url = ""
                    reload()
                    var text = "这个列表读出 \(result.count) 个台，已经加好。以后作者加了台，进直播页会自动跟。"
                    if result.skipped > 0 {
                        text += "\n另外 \(result.skipped) 个是 rtp 组播地址，只有机顶盒、局域网能用，手机上播不了，跳过了。"
                    }
                    message = text
                    onChange()
                case .single:
                    name = ""
                    url = ""
                    reload()
                    message = "加了一个台"
                    onChange()
                case .failed:
                    if result.skipped > 0 {
                        message = "这个列表里 \(result.skipped) 个台全是 rtp 组播地址，那是给机顶盒、宽带电视用的，手机播不了，所以一个都没加。"
                    } else {
                        message = "这个地址没读出能播的台，看看是不是贴错了，或者这个源已经失效"
                    }
                }
            }
        }
    }

    private func pullRemote() {
        pulling = true
        message = nil
        Task {
            await RadioCatalogStore.refreshNow()
            await MainActor.run {
                pulling = false
                message = "拉完了，现在共 \(LiveTVStore.channels.count) 个台"
                onChange()
            }
        }
    }
}

// MARK: - 播放页

struct LiveTVPlayerView: View {
    let channel: TVChannel
    let allChannels: [TVChannel]
    let onPick: (TVChannel) -> Void

    @Environment(\.dismiss) private var dismiss

    @StateObject private var model = LiveTVPlayerModel()
    @State private var current: TVChannel
    @State private var programs: [TVProgramSlot] = []
    @State private var isFullScreen = false
    @State private var panelTab: PanelTab = .programs
    @State private var playerGroup: String?
    /// 全屏时那层按钮显不显示，几秒不动就自己收
    @State private var fullChrome = true
    @State private var chromeTimer: Task<Void, Never>?
    /// 全屏换台面板
    @State private var showChannelPicker = false
    /// 左边滑出来的压暗程度（0 = 原样，0.75 = 最暗）
    /// 提示胶囊现在显示的是亮度还是音量
    @State private var cueIsBrightness = false
    @State private var dragBaseDim: Double?
    /// 右边滑出来的音量，只调这个播放器，不动系统音量
    @State private var volumeLevel: Double = 1
    @State private var dragBaseVolume: Double?
    @State private var volumeCueVisible = false
    @State private var volumeCueTask: Task<Void, Never>?
    @State private var favorited = false
    @Environment(\.scenePhase) private var scenePhase

    init(channel: TVChannel, allChannels: [TVChannel], onPick: @escaping (TVChannel) -> Void) {
        self.channel = channel
        self.allChannels = allChannels
        self.onPick = onPick
        _current = State(initialValue: channel)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                videoArea
                if !isFullScreen {
                    bottomArea
                }
            }
        }
        .statusBarHidden(isFullScreen)
        .onAppear {
            favorited = LiveFavoriteStore.isFavorite(current.name)
            model.play(current)
            loadPrograms()
            // 看直播不可能一直点屏幕，锁屏了就只剩声音。这里跟音乐/电台那个常亮开关
            // 完全无关，是写死的：只要在播就一直亮着。
            PlayerScreenAwakeCenter.shared.setForced(true)
            // 提前把系统音量那个隐藏滑杆挂到窗口上，第一次拖就能生效
            SystemVolume.shared.attach()
        }
        .onDisappear {
            chromeTimer?.cancel()
            volumeCueTask?.cancel()
            model.stop()
            // 播放器音量恢复满格，别把声音记忆带给下一个台
            model.player.volume = 1
            if isFullScreen {
                isFullScreen = false
            }
            // 直播页本身永远是竖屏页面，退出时不管走哪条路都补一次转屏，
            // 免得「全屏中点叉」以外的退出方式也把 App 留在横屏。
            MVScreenOrientation.set(.portrait)
            PlayerScreenAwakeCenter.shared.setForced(false)
        }
        .onChange(of: model.isPaused) { paused in
            // 暂停了才交还给系统，让它按自己的时间黑屏
            PlayerScreenAwakeCenter.shared.setForced(!paused)
        }
        .onChange(of: scenePhase) { phase in
            // 从后台回来系统会把 idleTimer 复位，回到前台补一次
            if phase == .active, !model.isPaused {
                PlayerScreenAwakeCenter.shared.setForced(true)
            }
        }
    }

    // MARK: 视频

    private var videoArea: some View {
        ZStack {
            // 视频层必须拿到明确的宽高。以前用 Color + overlay / aspectRatio 去套，
            // 系统播放器的 view 拿不到尺寸，结果就是只出声、画面全黑。
            if isFullScreen {
                GeometryReader { geo in
                    LiveVideoLayer(player: model.player)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                .background(Color.black)
                .ignoresSafeArea()
            } else {
                GeometryReader { geo in
                    LiveVideoLayer(player: model.player)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                .frame(height: min(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * 9.0 / 16.0)
                .background(Color.black)
                .clipped()
            }

            if model.isLoading {
                ProgressView().tint(.white)
            }
            if let error = model.errorText {
                VStack(spacing: 10) {
                    Text(error)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                    Button("重试") { model.retry() }
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.18))
                        .clipShape(Capsule())
                        .foregroundStyle(.white)
                }
                .padding(24)
            }

            // 全屏时铺一层透明接收层来收「点一下」，
            // 直接挂在最外层会被系统播放器自己的 view 吃掉
            if isFullScreen {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { toggleChrome() }
            }

            topOverlay
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    guard isFullScreen else { return }
                    handleDrag(value, ended: false)
                }
                .onEnded { value in
                    guard isFullScreen else { return }
                    handleDrag(value, ended: true)
                }
        )
        .overlay(alignment: .trailing) {
            if isFullScreen && fullChrome {
                fullScreenSideButtons
            }
        }
        .overlay {
            if showChannelPicker && isFullScreen {
                fullScreenChannelPicker
            }
        }
        .overlay(alignment: .bottom) {
            if isFullScreen && volumeCueVisible {
                volumeCue
            }
        }
    }

    // MARK: 顶部浮层（竖屏常显；全屏点一下显示、几秒后自己收）

    private var topOverlay: some View {
        VStack {
            if !isFullScreen || fullChrome {
                HStack(spacing: 12) {
                    Button {
                        // 全屏时直接 dismiss 会把「转回竖屏」的请求一起打断：请求发出后
                        // 页面正在关闭动画里，系统直接忽略，结果整个 App 卡在横屏，
                        // 得切后台或者再进一次直播才行。所以先把界面退回竖屏布局、
                        // 等转屏落定，再关页面。
                        if isFullScreen {
                            model.stop()
                            chromeTimer?.cancel()
                            showChannelPicker = false
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isFullScreen = false
                                fullChrome = true
                            }
                            MVScreenOrientation.set(.portrait)
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 420_000_000)
                                dismiss()
                            }
                        } else {
                            model.stop()
                            dismiss()
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(Color.black.opacity(0.45))
                            .clipShape(Circle())
                    }

                    Text(current.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if let hint = model.sourceHint {
                        Text(hint)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        favorited = LiveFavoriteStore.toggle(current.name)
                    } label: {
                        Image(systemName: favorited ? "heart.fill" : "heart")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(favorited ? Color.beansAmber : .white)
                            .padding(8)
                            .background(Color.black.opacity(0.45))
                            .clipShape(Circle())
                    }

                    if !isFullScreen {
                        Button {
                            model.togglePause()
                        } label: {
                            Image(systemName: model.isPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(8)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Circle())
                        }
                    }

                    Button {
                        toggleFullScreen()
                    } label: {
                        Image(systemName: isFullScreen
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(Color.black.opacity(0.45))
                            .clipShape(Circle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, isFullScreen ? 8 : 0)
            }
            Spacer()
        }
        .animation(.easeInOut(duration: 0.22), value: fullChrome)
    }

    // MARK: 全屏右侧：换台 / 换源 / 暂停

    private var fullScreenSideButtons: some View {
        VStack(spacing: 14) {
            Spacer()
            sideButton("list.bullet") {
                showChannelPicker = true
                restartChromeTimer()
            }
            if model.sourceCount > 1 {
                sideButton("arrow.triangle.2.circlepath") {
                    model.useSource((model.activeIndex + 1) % model.sourceCount)
                    restartChromeTimer()
                }
            }
            sideButton(model.isPaused ? "play.fill" : "pause.fill") {
                model.togglePause()
                restartChromeTimer()
            }
            Spacer()
        }
        .padding(.trailing, 16)
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    private func sideButton(_ system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Color.black.opacity(0.5))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 全屏换台：从右边滑出一列台

    private var fullScreenChannelPicker: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { showChannelPicker = false }

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    Text("换台")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 8)

                    ForEach(allChannels) { item in
                        Button {
                            switchTo(item)
                            showChannelPicker = false
                        } label: {
                            HStack(spacing: 8) {
                                Text(item.name)
                                    .font(.system(size: 14, weight: item.id == current.id ? .semibold : .regular))
                                    .foregroundStyle(item.id == current.id ? Color.beansAmber : .white)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                if LiveFavoriteStore.isFavorite(item.name) {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Color.beansAmber.opacity(0.8))
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if item.id != allChannels.last?.id {
                            Rectangle()
                                .fill(Color.white.opacity(0.1))
                                .frame(height: 0.5)
                                .padding(.leading, 16)
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            .frame(width: 200)
            .background(Color.black.opacity(0.82))
            .ignoresSafeArea()
        }
    }

    // MARK: 音量提示条

    private var volumeCue: some View {
        HStack(spacing: 6) {
            Image(systemName: cueIsBrightness
                  ? "sun.max.fill"
                  : (volumeLevel <= 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill"))
                .font(.system(size: 12))
            Text("\(Int(volumeLevel * 100))%")
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.5))
        .clipShape(Capsule())
        .padding(.bottom, 40)
        .allowsHitTesting(false)
    }

    // MARK: 全屏手势：左半屏亮度、右半屏音量

    private func handleDrag(_ value: DragGesture.Value, ended: Bool) {
        let half = UIScreen.main.bounds.width / 2
        if value.startLocation.x > half {
            // 右半屏：调的是系统媒体音量，跟按手机音量键是同一个东西，
            // 不再是只拧 App 自己的那一路。
            if dragBaseVolume == nil { dragBaseVolume = Double(SystemVolume.shared.current) }
            let base = dragBaseVolume ?? 1
            let target = min(max(base - Double(value.translation.height) / 300, 0), 1)
            SystemVolume.shared.set(Float(target))
            cueIsBrightness = false
            volumeLevel = target
            volumeCueVisible = true
            if ended {
                dragBaseVolume = nil
                hideCueSoon()
            }
        } else {
            // 左半屏：直接改屏幕亮度，退出播放页也还是这个亮度；
            // 以前是盖一层黑，看着暗了但系统亮度没动，所以想看清只能去设置里拉。
            if dragBaseDim == nil { dragBaseDim = Double(UIScreen.main.brightness) }
            let base = dragBaseDim ?? 0.5
            let target = min(max(base - Double(value.translation.height) / 400, 0.02), 1)
            UIScreen.main.brightness = CGFloat(target)
            cueIsBrightness = true
            volumeLevel = target
            volumeCueVisible = true
            if ended {
                dragBaseDim = nil
                hideCueSoon()
            }
        }
        restartChromeTimer()
    }

    /// 松手后一会儿自己收起来
    private func hideCueSoon() {
        volumeCueTask?.cancel()
        volumeCueTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { volumeCueVisible = false }
        }
    }

    private func toggleChrome() {
        withAnimation(.easeInOut(duration: 0.2)) { fullChrome.toggle() }
        restartChromeTimer()
    }

    /// 全屏时几秒不动就把按钮全收起来，只留干净画面
    private func restartChromeTimer() {
        chromeTimer?.cancel()
        guard isFullScreen, fullChrome else { return }
        chromeTimer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { fullChrome = false }
        }
    }

    private func toggleFullScreen() {
        let goingFull = !isFullScreen
        withAnimation(.easeInOut(duration: 0.22)) {
            isFullScreen = goingFull
            fullChrome = true
        }
        // 点一下就让整台设备横过来，画面铺满，不是把播放页缩在竖屏中间
        MVScreenOrientation.set(goingFull ? .landscapeRight : .portrait)
        if goingFull {
            restartChromeTimer()
        } else {
            chromeTimer?.cancel()
            showChannelPicker = false
        }
    }

    // MARK: 下方分栏：分组 / 频道 / 节目 / 线路

    private enum PanelTab: String, CaseIterable, Identifiable {
        case groups = "分组"
        case channels = "频道"
        case programs = "节目"
        case sources = "线路"
        var id: String { rawValue }
    }

    private var bottomArea: some View {
        VStack(spacing: 0) {
            headerLine
            tabBar
            panelContent
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.09))
    }

    private var headerLine: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(currentNowPlaying)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(model.isPaused ? "已暂停" : "正在直播")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer(minLength: 8)

            toolButton(model.isPaused ? "play.fill" : "pause.fill") {
                model.togglePause()
            }

            if !allChannels.isEmpty {
                toolButton("chevron.left") {
                    if let prev = previousChannel() { switchTo(prev) }
                }
                toolButton("chevron.right") {
                    if let next = nextChannel() { switchTo(next) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(PanelTab.allCases) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { panelTab = tab }
                } label: {
                    Text(panelTab == tab ? labelFor(tab) : plainLabel(tab))
                        .font(.system(size: 13, weight: panelTab == tab ? .semibold : .regular))
                        .foregroundStyle(panelTab == tab ? .white : .white.opacity(0.6))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(panelTab == tab ? Color.white.opacity(0.18) : Color.clear)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func plainLabel(_ tab: PanelTab) -> String { tab.rawValue }

    /// 「线路」那一格要显示「现在第几条 / 一共几条」，跟图二一样
    private func labelFor(_ tab: PanelTab) -> String {
        if tab == .sources {
            let total = max(model.sourceCount, 1)
            return "\(model.activeIndex + 1)/\(total) 线路"
        }
        return tab.rawValue
    }

    @ViewBuilder
    private var panelContent: some View {
        switch panelTab {
        case .groups: groupsPanel
        case .channels: channelsPanel
        case .programs: programsPanel
        case .sources: sourcesPanel
        }
    }

    private var channelGroups: [String] {
        var seen = Set<String>()
        return allChannels.compactMap { item -> String? in
            guard let g = item.group, !g.isEmpty, !seen.contains(g) else { return nil }
            seen.insert(g)
            return g
        }
    }

    private var groupsPanel: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                      spacing: 10) {
                groupChip("全部", active: playerGroup == nil) { playerGroup = nil }
                ForEach(channelGroups, id: \.self) { name in
                    groupChip(name, active: playerGroup == name) { playerGroup = name }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
    }

    private func groupChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(active ? Color.beansAmber.opacity(0.28) : Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var pickedChannels: [TVChannel] {
        guard let g = playerGroup else { return allChannels }
        return allChannels.filter { $0.group == g }
    }

    private var channelsPanel: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(pickedChannels) { item in
                        Button {
                            switchTo(item)
                        } label: {
                            HStack(spacing: 10) {
                                Text(item.name)
                                    .font(.system(size: 14, weight: item.id == current.id ? .semibold : .regular))
                                    .foregroundStyle(item.id == current.id ? Color.beansAmber : .white)
                                    .lineLimit(1)
                                if item.id == current.id {
                                    Text("正在播")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Color.beansAmber)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.beansAmber.opacity(0.16))
                                        .clipShape(Capsule())
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                        Divider().overlay(Color.white.opacity(0.08))
                    }
                }
            }
            .onAppear { landOnCurrentChannel(proxy) }
            .onChange(of: playerGroup) { _, _ in landOnCurrentChannel(proxy) }
        }
    }

    /// 打开频道面板直接落在正在播的那条上，别老让人从头往下翻。
    /// LazyVStack 首帧还没把目标行建出来，立刻滚会算错位置，所以让一拍再滚。
    private func landOnCurrentChannel(_ proxy: ScrollViewProxy) {
        let target = current.id
        guard pickedChannels.contains(where: { $0.id == target }) else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(target, anchor: .center)
        }
    }

    private var programsPanel: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(programs) { slot in
                        HStack(alignment: .top, spacing: 12) {
                            Text(slot.startText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(slot.isOnAir ? Color.beansAmber : .white.opacity(0.55))
                                .frame(width: 44, alignment: .leading)
                            Text(slot.title)
                                .font(.system(size: 14))
                                .foregroundStyle(slot.isOnAir ? .white : .white.opacity(0.72))
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            if slot.isOnAir {
                                Text("直播中")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color.beansAmber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.beansAmber.opacity(0.16))
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .id(slot.id)
                        Divider().overlay(Color.white.opacity(0.08))
                    }
                    if programs.isEmpty {
                        Text(current.code?.isEmpty == false
                             ? "这个台暂时没取到节目单"
                             : "这个台没有节目单代号，取不到节目单")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.horizontal, 16)
                            .padding(.top, 18)
                    }
                }
            }
            .onAppear { landOnNowPlaying(proxy) }
            .onChange(of: programs.map(\.id)) { _, _ in landOnNowPlaying(proxy) }
        }
    }

    /// 节目单也一样，打开就落在正在播的那一条，而不是从早上第一条开始。
    private func landOnNowPlaying(_ proxy: ScrollViewProxy) {
        guard let slot = programs.first(where: { $0.isOnAir }) else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(slot.id, anchor: .center)
        }
    }

    private var sourcesPanel: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if model.sourceCount == 0 {
                    Text("这个台只有一个源")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.horizontal, 16)
                        .padding(.top, 18)
                } else {
                    ForEach(0..<model.sourceCount, id: \.self) { i in
                        Button {
                            model.useSource(i)
                        } label: {
                            HStack(spacing: 10) {
                                Text(sourceTitle(i))
                                    .font(.system(size: 14, weight: i == model.activeIndex ? .semibold : .regular))
                                    .foregroundStyle(i == model.activeIndex ? Color.beansAmber : .white)
                                if i == model.activeIndex {
                                    Text("在用")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Color.beansAmber)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.beansAmber.opacity(0.16))
                                        .clipShape(Capsule())
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(Color.white.opacity(0.08))
                    }
                    Text("播不动的线路会自动往后换，这里点了是手动指定")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }
            }
        }
    }

    private func sourceTitle(_ i: Int) -> String {
        i == 0 ? "主线路" : "备用线路 \(i)"
    }

    private func toolButton(_ system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 36, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var currentNowPlaying: String {
        programs.first(where: { $0.isOnAir })?.title ?? current.name
    }

    // MARK: 动作

    private func nextChannel() -> TVChannel? {
        guard !allChannels.isEmpty else { return nil }
        let index = allChannels.firstIndex(where: { $0.id == current.id }) ?? -1
        return allChannels[(index + 1) % allChannels.count]
    }

    /// 往回换：原来是只能往下，换过了就回不去
    private func previousChannel() -> TVChannel? {
        guard !allChannels.isEmpty else { return nil }
        let index = allChannels.firstIndex(where: { $0.id == current.id }) ?? 0
        return allChannels[(index - 1 + allChannels.count) % allChannels.count]
    }

    private func switchTo(_ item: TVChannel) {
        guard item.id != current.id else { return }
        current = item
        favorited = LiveFavoriteStore.isFavorite(item.name)
        model.play(item)
        programs = []
        loadPrograms()
    }

    private func loadPrograms() {
        let code = current.code ?? ""
        let name = current.name
        guard !code.isEmpty || !name.isEmpty else { return }
        Task {
            let list = await LiveTVStore.programsFor(name: name, code: code)
            await MainActor.run {
                if name == current.name { programs = list }
            }
        }
        // 过一会儿再刷一次，让「直播中」跟着节目走
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            let list = await LiveTVStore.programsFor(name: name, code: code)
            await MainActor.run {
                if name == current.name, !list.isEmpty { programs = list }
            }
        }
    }
}

// MARK: - 播放模型

final class LiveTVPlayerModel: ObservableObject {
    let player = AVPlayer()

    @Published var isLoading = true
    @Published var errorText: String?
    /// 正在用第几个源（1 是主源，2 往后是兜底），界面角落里显示一句
    @Published var sourceHint: String?
    /// 直播也能暂停，别只有「关掉再看」
    @Published var isPaused = false
    /// 这个台一共有几条线路
    @Published var sourceCount = 0
    /// 现在在用第几条（从 0 算）
    @Published var activeIndex = 0

    private var channel: TVChannel?
    private var candidates: [LiveSource] = []
    private var index = 0
    private var statusObserver: NSKeyValueObservation?
    private var watchdog: Task<Void, Never>?

    init() {
        player.actionAtItemEnd = .none
    }

    func play(_ channel: TVChannel) {
        self.channel = channel
        var list = [LiveSource(stream: channel.stream,
                               referer: channel.referer,
                               userAgent: channel.userAgent)]
        list.append(contentsOf: channel.backup ?? [])
        candidates = list.filter { !$0.stream.isEmpty }
        sourceCount = candidates.count
        activeIndex = 0
        isPaused = false

        guard !candidates.isEmpty else {
            isLoading = false
            errorText = "这个台的地址不对"
            return
        }

        // 看直播必须把音频通道按「播放」占住，不然被别的音频类别压着就只剩画面
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        // 上一次手动挑过线路就还从那条开始，别每次都从头试；那条现在起不来会自动往后换
        if let remembered = LiveSourceMemoryStore.stream(for: channel.name),
           let picked = candidates.firstIndex(where: { $0.stream == remembered }) {
            start(picked)
        } else {
            start(0)
        }
    }

    /// 从第 index 个源开始试。这个源起不来就自己往下走，不用等用户点
    private func start(_ index: Int) {
        guard let channel, index < candidates.count else {
            isLoading = false
            errorText = "这个台的源都连不上，换个台吧"
            return
        }
        self.index = index
        activeIndex = index
        isPaused = false
        let source = candidates[index]

        var text = source.stream
        if text.contains("{code}"), let code = channel.code {
            text = text.replacingOccurrences(of: "{code}", with: code)
        }
        guard let url = URL(string: text) else {
            advance()
            return
        }

        isLoading = true
        errorText = nil
        sourceHint = index == 0 ? nil : "换到第 \(index + 1) 个源"

        watchdog?.cancel()
        statusObserver?.invalidate()
        statusObserver = nil

        var headers: [String: String] = [:]
        // 这个源自己声明的 Referer 优先；只有央视内置台才默认带央视页面地址，
        // 别的源（APTV 那种）瞎带会直接被回 404
        if let referer = source.referer, !referer.isEmpty {
            headers["Referer"] = referer
        } else if channel.code != nil {
            headers["Referer"] = "https://tv.cctv.com/"
        }
        if let ua = source.userAgent, !ua.isEmpty {
            headers["User-Agent"] = ua
        } else {
            headers["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        }

        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.play()

        let startedIndex = index
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self, self.index == startedIndex else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isLoading = false
                    self.errorText = nil
                    self.player.play()
                    self.watchdog?.cancel()
                case .failed:
                    self.advance()
                default:
                    break
                }
            }
        }

        // 十秒还没起来就换下一个源，别让人一直看着转圈
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.isLoading, self.index == startedIndex else { return }
                self.advance()
            }
        }
    }

    /// 这个源不行，换下一个；全都试过了才报错
    private func advance() {
        watchdog?.cancel()
        statusObserver?.invalidate()
        statusObserver = nil
        if index + 1 < candidates.count {
            start(index + 1)
        } else {
            isLoading = false
            sourceHint = nil
            errorText = "这个台的源都连不上，换个台试试"
        }
    }

    /// 暂停 / 继续
    func togglePause() {
        if isPaused {
            player.play()
            isPaused = false
        } else {
            player.pause()
            isPaused = true
        }
    }

    /// 手动指定第几条线路，顺手记住，下次进这个台还用这条
    func useSource(_ i: Int) {
        guard i >= 0, i < candidates.count, i != index else { return }
        if let channel { LiveSourceMemoryStore.remember(candidates[i].stream, for: channel.name) }
        start(i)
    }

    /// 手动重试：从第一个源再来一遍
    func retry() {
        guard let channel else { return }
        play(channel)
    }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPaused = false
    }

    deinit {
        watchdog?.cancel()
        statusObserver?.invalidate()
    }
}
