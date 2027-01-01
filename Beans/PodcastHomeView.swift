import SwiftUI
import UIKit

// MARK: - 播客播放状态（当前在听哪个专辑）

/// 记住「现在播的是哪个专辑的哪一集」，播放页的播放列表靠它。
final class PodcastStore: ObservableObject {
    static let shared = PodcastStore()

    /// 播完这一集接下来怎么走
    enum RepeatMode: String, CaseIterable {
        case sequential   // 顺序：播到最后一集就停
        case loopOne      // 单集循环
        case loopAll      // 列表循环
        case shuffle      // 随机

        var title: String {
            switch self {
            case .sequential: return "顺序"
            case .loopOne: return "单集"
            case .loopAll: return "循环"
            case .shuffle: return "随机"
            }
        }

        var icon: String {
            switch self {
            case .sequential: return "arrow.right.to.line"
            case .loopOne: return "repeat.1"
            case .loopAll: return "repeat"
            case .shuffle: return "shuffle"
            }
        }
    }

    /// 当前专辑
    @Published private(set) var currentShow: PodcastPick?
    /// 这个专辑的全部节目，播放列表直接用它
    @Published private(set) var episodes: [PodcastEpisode] = []

    @Published var repeatMode: RepeatMode {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: Self.modeKey) }
    }

    private static let modeKey = "beans.podcast.repeat.v1"

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.modeKey) ?? ""
        repeatMode = RepeatMode(rawValue: raw) ?? .loopAll
    }

    func play(_ episode: PodcastEpisode, in show: PodcastPick, episodes: [PodcastEpisode]) {
        self.currentShow = show
        self.episodes = episodes
        RadioManager.shared.play(episode.program(show: show, cover: show.cover ?? ""))
    }

    /// 播放页切到现在这一集（播放列表里点另一条）
    func play(episodeId: String) {
        guard let show = currentShow,
              let episode = episodes.first(where: { $0.id == episodeId })
        else { return }
        RadioManager.shared.play(episode.program(show: show, cover: show.cover ?? ""))
    }

    /// 换去听电台时清空，免得播放页把电台节目当播客列表
    func clear() {
        currentShow = nil
        episodes = []
    }

    /// 现在播的是列表里的第几集
    private var currentIndex: Int? {
        guard let curId = RadioManager.shared.currentProgram?.id else { return nil }
        return episodes.firstIndex { "pod-\($0.id)" == curId }
    }

    /// 上一集 / 下一集
    func step(_ delta: Int) {
        guard let show = currentShow, !episodes.isEmpty else { return }

        if repeatMode == .shuffle {
            var pick = Int.random(in: 0..<episodes.count)
            if episodes.count > 1, pick == currentIndex {
                pick = (pick + 1) % episodes.count
            }
            play(episodes[pick], in: show, episodes: episodes)
            return
        }

        guard let idx = currentIndex else { return }
        var target = idx + delta
        if target < 0 {
            target = repeatMode == .loopAll ? episodes.count - 1 : 0
        } else if target >= episodes.count {
            target = repeatMode == .loopAll ? 0 : episodes.count - 1
        }
        guard target >= 0, target < episodes.count else { return }
        play(episodes[target], in: show, episodes: episodes)
    }

    /// 当前这一集还能不能再往前走一步
    func canStep(_ delta: Int) -> Bool {
        guard !episodes.isEmpty, currentShow != nil else { return false }
        if repeatMode == .loopAll || repeatMode == .shuffle { return episodes.count > 1 }
        guard let idx = currentIndex else { return false }
        let target = idx + delta
        return target >= 0 && target < episodes.count
    }

    /// 点一下循环按钮就换一种模式
    func advanceRepeatMode() {
        let all = RepeatMode.allCases
        guard let index = all.firstIndex(of: repeatMode) else {
            repeatMode = .loopAll
            return
        }
        repeatMode = all[(index + 1) % all.count]
    }

    /// 一集放完了，按循环模式接下去
    func handleEnded() {
        guard let show = currentShow, !episodes.isEmpty else { return }
        switch repeatMode {
        case .loopOne:
            RadioManager.shared.seek(to: 0)
            RadioManager.shared.resume()
        case .shuffle, .loopAll:
            step(1)
        case .sequential:
            guard let idx = currentIndex, idx + 1 < episodes.count else { return }
            play(episodes[idx + 1], in: show, episodes: episodes)
        }
    }
}

// MARK: - 收藏

/// 播客节目单收藏。推荐每次都不一样，没收藏下次就找不到了。
final class PodcastFavorites: ObservableObject {
    static let shared = PodcastFavorites()

    @Published private(set) var picks: [PodcastPick] = []

    private let key = "beans.podcast.favorites.v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([PodcastPick].self, from: data) {
            picks = saved
        }
    }

    func contains(_ pick: PodcastPick) -> Bool {
        picks.contains { $0.id == pick.id }
    }

    func toggle(_ pick: PodcastPick) {
        if contains(pick) {
            picks.removeAll { $0.id == pick.id }
        } else {
            picks.insert(pick, at: 0)
        }
        persist()
    }

    func remove(_ pick: PodcastPick) {
        picks.removeAll { $0.id == pick.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(picks) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - 播客首页

struct PodcastHomeSections: View {
    @EnvironmentObject private var radio: RadioManager
    /// 由电台首页持有：把 sheet 提到外层，才不会点开就被自己的刷新顶掉
    @Binding var selected: PodcastPick?
    /// 点分类时走导航
    @Binding var path: [RadioRoute]

    @StateObject private var favorites = PodcastFavorites.shared

    @State private var favoritesExpanded = false

    private var categories: [PodcastCategory] {
        RadioCatalogStore.current.podcastCategories ?? RadioCatalog.builtin.podcastCategories ?? []
    }

    private let columns = [GridItem(.adaptive(minimum: 92, maximum: 140), spacing: 12)]

    var body: some View {
        categorySection
        favoritesSection
        bottomGuard
    }

    /// 底部那条正在播放的小窗是盖在页面上的，内容最后一行容易被它压住，
    /// 这里补一块同高的留白，滚到底就能点到了。
    @ViewBuilder
    private var bottomGuard: some View {
        if radio.currentStation != nil || radio.currentProgram != nil {
            Section {
                Color.clear
                    .frame(height: 62)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
    }

    // MARK: 分类方格

    private var categorySection: some View {
        Section {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(categories) { category in
                    Button {
                        BeansHaptics.tap()
                        path.append(.podcastCategory(category.id))
                    } label: {
                        categoryTile(category)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("分类")
        }
    }

    private func categoryTile(_ category: PodcastCategory) -> some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(0.10))
                Image(systemName: category.icon ?? "square.grid.2x2")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(height: 62)

            Text(category.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    // MARK: 收藏（默认折叠）

    private var favoritesSection: some View {
        Section {
            if favorites.picks.isEmpty {
                Text("长按任意节目单可以收藏，收藏了才好回头找。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if favoritesExpanded {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(favorites.picks) { pick in
                        tile(pick)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Button {
                guard !favorites.picks.isEmpty else { return }
                BeansHaptics.tap()
                withAnimation(.easeInOut(duration: 0.18)) {
                    favoritesExpanded.toggle()
                }
            } label: {
                HStack {
                    Text("我的收藏 \(favorites.picks.count)")
                    Spacer()
                    if !favorites.picks.isEmpty {
                        Image(systemName: favoritesExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: 一个方格

    private func tile(_ pick: PodcastPick) -> some View {
        Button {
            BeansHaptics.tap()
            selected = pick
        } label: {
            PodcastTile(pick: pick, isFavorite: favorites.contains(pick))
        }
        .buttonStyle(.plain)
    }

}

// MARK: - 一个节目单方格

struct PodcastTile: View {
    let pick: PodcastPick
    var isFavorite: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                PodcastCover(urlString: pick.cover ?? "", size: 92, fillsWidth: true)
                if isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.yellow)
                        .padding(4)
                        .background(.ultraThinMaterial, in: Circle())
                        .padding(4)
                }
            }

            Text(pick.name)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Text(pick.sourceLabel)
                Spacer(minLength: 8)
                if let count = pick.episodeCount, count > 0 {
                    Text("\(count)个节目")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

// MARK: - 分类页（点开一个分类后的方格列表）

struct PodcastCategoryView: View {
    @EnvironmentObject private var radio: RadioManager

    let category: PodcastCategory

    @State private var picks: [PodcastPick] = []
    @State private var allPicks: [PodcastPick] = []
    @State private var hiddenCount = 0
    @State private var checking = false
    @State private var isLoading = true
    @State private var selected: PodcastPick?
    @StateObject private var favorites = PodcastFavorites.shared

    private let columns = [GridItem(.adaptive(minimum: 92, maximum: 140), spacing: 12)]

    var body: some View {
        ScrollView {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在找这个分类的节目…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            } else if picks.isEmpty {
                VStack(spacing: 10) {
                    Text(hiddenCount > 0
                         ? "这个分类这会儿没拉到能播的节目，先把拉不到的收起来了，点刷新再试一次"
                         : "这个分类暂时没取到内容，网络好的时候再进来看看")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if hiddenCount > 0 {
                        Button("刷新一遍") { Task { await reload(force: true) } }
                            .font(.footnote)
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 40)
            } else {
                VStack(spacing: 0) {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(picks) { pick in
                            Button {
                                BeansHaptics.tap()
                                selected = pick
                            } label: {
                                PodcastTile(pick: pick, isFavorite: favorites.contains(pick))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if hiddenCount > 0 || checking {
                        HStack(spacing: 6) {
                            if checking { ProgressView().controlSize(.mini) }
                            Text(checking
                                 ? "正在核对哪些源拉不到…"
                                 : "已收起 \(hiddenCount) 个拉不到内容的源")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if !checking {
                                Button("刷新一遍") { Task { await reload(force: true) } }
                                    .font(.caption2)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 14)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, radio.currentStation != nil || radio.currentProgram != nil ? 78 : 16)
            }
        }
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selected) { pick in
            PodcastShowSheet(pick: pick)
                .environmentObject(radio)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    BeansHaptics.tap()
                    Task { await reload(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(checking)
            }
        }
        .refreshable { await reload(force: true) }
        .task { await reload(force: false) }
    }

    /// 分类内容 = 配置里点名的固定源 + 现场搜出来的，两拨合在一起、去重。
    /// 没有谁是"写死的节目"：格子上的集数、更新时间都是这一轮真拉到的数字，
    /// 拉不到的直接收起，能拉到几张就显示几张。
    private func reload(force: Bool) async {
        if force {
            // 手动刷新：先把「上次判空/被挡」的结论和这次会话的缓存都清掉，真去重拉
            PodcastSources.clearSessionCaches()
            PodcastSourceHealth.shared.clear()
            await MainActor.run { checking = true }
        }

        var list: [PodcastPick] = []
        if let feeds = category.feeds, !feeds.isEmpty {
            list = feeds.map { entry in
                let src = entry.source ?? "rss"
                // 酷狗的节目单按专辑 id 取，id 必须跟现搜出来的一致（kg-<专辑id>）
                let pickID: String
                if src == "kugou", let rid = entry.refId, !rid.isEmpty {
                    pickID = "kg-\(rid)"
                } else {
                    pickID = entry.feed
                }
                return PodcastPick(id: pickID, name: entry.name, feed: entry.feed,
                                   cover: entry.cover, note: entry.note,
                                   source: src, refId: entry.refId)
            }
        }

        let kind = category.kind ?? "search"
        if kind == "appleTop" {
            list += await PodcastSources.appleTopOnce()
        } else if kind == "cctv" {
            list += PodcastSources.cctvShows
        } else if !category.queries.isEmpty {
            // 固定源之外，照样按搜索词现搜：蜻蜓、网易云、酷狗、苹果目录都会进来
            let hits = force
                ? await PodcastSources.search(queries: category.queries)
                : await PodcastSources.searchOnce(key: category.id, queries: category.queries)
            list += hits
        }
        // 去重：同一个 id、同一个名字只留一条，固定源排前面
        var seenID = Set<String>()
        var seenName = Set<String>()
        var merged: [PodcastPick] = []
        for pick in list {
            let nameKey = pick.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seenID.contains(pick.id) || seenName.contains(nameKey) { continue }
            seenID.insert(pick.id)
            seenName.insert(nameKey)
            merged.append(pick)
        }

        // 先把列表放出来，别让人干等。已知空的源在本地就被挡掉，零请求。
        let visible = merged.filter { !PodcastSourceHealth.shared.isHidden($0) }
        await MainActor.run {
            allPicks = merged
            picks = visible
            hiddenCount = merged.count - visible.count
            isLoading = false
        }
        await checkFresh(merged, force: force)
    }

    /// 体检一小批：把空的/被源站挡住的收起来，顺手把格子上的集数和更新时间换成真拉到的
    private func checkFresh(_ list: [PodcastPick], force: Bool) async {
        guard !list.isEmpty else { return }
        await MainActor.run { checking = true }
        let limit = force ? min(list.count, 60) : PodcastSourceHealth.freshCheckLimit
        let outcomes = await PodcastSources.verifyFresh(list, limit: limit)
        await MainActor.run {
            checking = false
            var gone = Set<String>()
            for item in outcomes {
                if item.playable == false {
                    gone.insert(item.pick.id)
                    continue
                }
                guard item.count > 0, let index = picks.firstIndex(where: { $0.id == item.pick.id }) else { continue }
                // 以拉取到的为准：集数、更新时间都按这一轮真实结果写
                var note = "\(item.count) 集"
                if let latest = item.latest, latest.count >= 10 {
                    note += " · 更新 \(String(latest.suffix(5)))"
                }
                picks[index].note = note
                picks[index].episodeCount = item.count
            }
            if !gone.isEmpty {
                picks = picks.filter { !gone.contains($0.id) }
                hiddenCount += gone.count
            }
        }
    }
}

// MARK: - 专辑详情（选集）

struct PodcastShowSheet: View {
    @EnvironmentObject private var radio: RadioManager
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = PodcastStore.shared
    @StateObject private var favorites = PodcastFavorites.shared
    @StateObject private var downloads = RadioDownloadManager.shared

    let pick: PodcastPick

    @State private var detail: PodcastShowDetail?
    @State private var isLoading = true
    @State private var failed = false
    /// 正在手动重拉这个节目单
    @State private var refreshing = false
    /// true = 第 1 集在最前，false = 最新在最前
    @State private var ascending = true

    /// 多选模式
    @State private var selecting = false
    @State private var picked: Set<String> = []

    // 批量下载进度
    @State private var batchTotal = 0
    @State private var batchDone = 0
    @State private var batchRunning = false
    @State private var batchMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    HStack {
                        ProgressView()
                        Text("正在取节目单…").font(.footnote).foregroundStyle(.secondary)
                    }
                } else if failed || detail?.episodes.isEmpty != false {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(emptyReasonText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Button {
                                BeansHaptics.tap()
                                refresh()
                            } label: {
                                HStack(spacing: 6) {
                                    if refreshing {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                    Text(refreshing ? "正在重拉…" : "重新拉一次")
                                        .font(.footnote.weight(.semibold))
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(refreshing)
                        }
                        .padding(.vertical, 4)
                    }
                } else if detail != nil {
                    Section {
                        ForEach(shownEpisodes) { episode in
                            row(episode)
                        }
                    } header: {
                        listHeader
                    } footer: {
                        Text(selecting
                             ? "勾好要点下载的集数，点底部的「下载已选」。"
                             : "点一集就开始播，长按可以收藏或单独下载。")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(pick.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        BeansHaptics.tap()
                        favorites.toggle(pick)
                    } label: {
                        Image(systemName: favorites.contains(pick) ? "star.fill" : "star")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    batchBar
                }
            }
            .alert(
                "下载",
                isPresented: Binding(
                    get: { batchMessage != nil },
                    set: { if !$0 { batchMessage = nil } }
                )
            ) {
                Button("知道了", role: .cancel) { batchMessage = nil }
            } message: {
                Text(batchMessage ?? "")
            }
        }
        .task {
            await load()
        }
    }

    // MARK: - 拉节目单

    private func load() async {
        if let cached = PodcastSources.cachedDetail(for: pick), !cached.episodes.isEmpty {
            await MainActor.run {
                detail = cached
                isLoading = false
                ascending = true
            }
            return
        }
        // 取节目单。原来这里拿完 1 页还要再补一次"全量 6 页"，
        // 等于从第 1 页重新拉 6 页，一台就是 7 个请求，网易云那种接口一下就限流。
        // 现在一次拿 2 页收工，够用，也不至于把源站惹毛。
        let head = await PodcastSources.episodesOnce(for: pick, maxPages: 2)
        await MainActor.run {
            detail = head
            isLoading = false
            failed = head == nil
            if let head, head.episodes.count >= 100 {
                ascending = true
            }
        }
    }

    /// 用户点「刷新」：把这一台的缓存丢掉，重新问一遍源站
    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        PodcastSources.forget(pick)
        // 连「上次被判成空/被挡」的记录一起清掉，不然重拉还是同一个结论
        PodcastSourceHealth.shared.clear(pick)
        if (pick.source ?? "rss") == "rss" { PodcastService.forget(feed: pick.feed) }
        Task {
            let fresh = await PodcastSources.episodes(for: pick, maxPages: 6)
            await MainActor.run {
                refreshing = false
                failed = fresh == nil
                if let fresh, !fresh.episodes.isEmpty {
                    // 写回缓存，省得下次进来又空
                    PodcastSources.remember(fresh, for: pick)
                }
                detail = fresh
                // 新的一批集数可能和之前选的集对不上
                picked.removeAll()
                selecting = false
            }
        }
    }

    /// 空的结果要说清是哪一种：真拉失败了，还是这台的节目都要会员。
    /// 网易云那种多一句话，告诉用户是限流、歇一会儿再来，而不是让他一直狂点。
    private var emptyReasonText: String {
        if failed {
            if (pick.source ?? "rss") == "netease" {
                return "网易云这一下把请求挡回去了，多半是同时间问得太频繁。等一两分钟再点下面重拉一次，不用退出重进。"
            }
            if (pick.source ?? "rss") == "rss", PodcastSourceHealth.shared.isUnavailable(pick) {
                return "这个源站不给播客客户端发内容（直连拿回来的是网页，不是节目单），换网络也不一定能拿到，点下面可以再试一次。"
            }
            return "这次没拉到节目：多半是源站限流或网络抖了一下，点下面重拉一次。"
        }
        return "这个节目单里没有能免费播放的节目，可能都是会员内容，也可能已经下架。"
    }

    /// 按集数排：正序第一集在最前，倒序最新在最前。源没给集号就照原顺序反过来
    private var shownEpisodes: [PodcastEpisode] {
        guard let detail else { return [] }
        let base = detail.episodes
        guard base.contains(where: { $0.serial > 0 }) else {
            return ascending ? base : Array(base.reversed())
        }
        return base.sorted { ascending ? $0.serial < $1.serial : $0.serial > $1.serial }
    }

    /// 「共 X 集，免费 Y 集」：外面标的总集数含付费，比拉到的大时把两边都说清
    private var countText: String {
        if selecting { return "已选 \(picked.count)" }
        let shown = shownEpisodes.count
        if let total = pick.episodeCount, total > shown {
            return "共 \(total) 集，免费 \(shown) 集"
        }
        return "共 \(shown) 集"
    }

    private func isPlaying(_ episode: PodcastEpisode) -> Bool {
        radio.currentProgram?.id == "pod-\(episode.id)"
    }

    // MARK: - 顶部：全选 / 排序 / 进度

    private var listHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Button {
                    BeansHaptics.tap()
                    if selecting {
                        selecting = false
                        picked.removeAll()
                    } else {
                        selecting = true
                    }
                } label: {
                    Text(selecting ? "取消多选" : "全选")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)

                if selecting {
                    Button {
                        BeansHaptics.tap()
                        if picked.count == shownEpisodes.count {
                            picked.removeAll()
                        } else {
                            picked = Set(shownEpisodes.map(\.id))
                        }
                    } label: {
                        Text(picked.count == shownEpisodes.count ? "全不选" : "全选全部")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    BeansHaptics.tap()
                    ascending.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: ascending ? "arrow.up" : "arrow.down")
                            .font(.system(size: 10, weight: .bold))
                        Text(ascending ? "第 1 集起" : "最新起")
                            .font(.caption)
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Text(countText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Button {
                    BeansHaptics.tap()
                    refresh()
                } label: {
                    if refreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .buttonStyle(.plain)
                .disabled(refreshing)
                .accessibilityLabel("重新拉这个节目单")

                Text(pick.sourceLabel)
                    .font(.caption2)
            }
            .foregroundStyle(Color.accentColor)
            .textCase(nil)

            if batchTotal > 0 {
                HStack(spacing: 8) {
                    ProgressView(value: Double(batchDone), total: Double(max(batchTotal, 1)))
                        .tint(Color.accentColor)
                    Text("\(batchDone)/\(batchTotal)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .textCase(nil)
            }
        }
    }

    // MARK: - 底部：开始下载

    private var batchBar: some View {
        VStack(spacing: 0) {
          if DownloadEntranceGate.enabled(.podcast) {
            Divider()
            Button {
                guard !batchRunning else { return }
                startBatch()
            } label: {
                HStack(spacing: 8) {
                    if batchRunning {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Text(batchRunning ? "下载中 \(batchDone)/\(batchTotal)" : "下载已选（\(picked.count) 集）")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(picked.isEmpty || batchRunning ? Color.secondary.opacity(0.25) : Color.accentColor)
                )
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(picked.isEmpty || batchRunning)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
          }
        }
        .background(.bar)
    }

    // MARK: - 一行

    @ViewBuilder
    private func row(_ episode: PodcastEpisode) -> some View {
        let program = episode.program(show: pick, cover: pick.cover ?? "")
        let isPlaying = radio.currentProgram?.id == program.id
        let isPicked = picked.contains(episode.id)

        Button {
            if selecting {
                BeansHaptics.tap()
                if isPicked { picked.remove(episode.id) } else { picked.insert(episode.id) }
            } else {
                store.play(episode, in: pick, episodes: shownEpisodes)
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                if selecting {
                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 19))
                        .foregroundStyle(isPicked ? Color.accentColor : Color.secondary.opacity(0.5))
                } else {
                    Image(systemName: isPlaying ? "waveform" : "play.circle")
                        .font(.system(size: 18))
                        .foregroundStyle(isPlaying ? Color.accentColor : Color.secondary)
                        .frame(width: 22)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(episode.title)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if !episode.dateText.isEmpty {
                            Text(episode.dateText)
                        }
                        if episode.duration > 0 {
                            Text("·")
                            Text(durationText(episode.duration))
                        }
                        if downloads.isDownloaded(program.id) {
                            Text("·")
                            Text("已下载").foregroundStyle(Color.accentColor)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                BeansHaptics.select()
                radio.toggleFavorite(program)
            } label: {
                Label(radio.isFavorite(program) ? "取消收藏" : "收藏这一集",
                      systemImage: radio.isFavorite(program) ? "heart.slash" : "heart")
            }
            if DownloadEntranceGate.enabled(.podcast), !downloads.isDownloaded(program.id) {
                Button {
                    BeansHaptics.tap()
                    downloadOne(episode)
                } label: {
                    Label("下载这一集", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    // MARK: - 下载

    /// 下载前把地址落实：蜻蜓是点播现签的，得先去要一次真实地址
    private func playableURL(for program: RadioProgram) async -> URL? {
        guard !program.audioURL.isEmpty else { return nil }
        if program.audioURL.hasPrefix("kgapi://") {
            let hash = program.audioURL.replacingOccurrences(of: "kgapi://", with: "")
            guard let real = await PodcastSources.kugouAudioURL(hash: hash) else { return nil }
            return URL(string: real)
        }
        if program.audioURL.hasPrefix("cctv://") {
            let guid = program.audioURL.replacingOccurrences(of: "cctv://", with: "")
            guard let real = await PodcastSources.cctvAudioURL(guid: guid) else { return nil }
            return URL(string: real)
        }
        guard program.audioURL.hasPrefix("qtapi://") else { return URL(string: program.audioURL) }
        let parts = program.audioURL
            .replacingOccurrences(of: "qtapi://", with: "")
            .split(separator: "/")
        guard parts.count == 2,
              let real = await PodcastSources.qingtingAudioURL(cid: String(parts[0]), pid: String(parts[1]))
        else { return nil }
        return URL(string: real)
    }

    private func downloadOne(_ episode: PodcastEpisode) {
        let program = episode.program(show: pick, cover: pick.cover ?? "")
        Task {
            guard await MainActor.run(body: { LicenseGate.allowDownload() }) else { return }
            guard let url = await playableURL(for: program) else {
                await MainActor.run { batchMessage = "这一集暂时取不到音频，换一集试试。" }
                return
            }
            await downloads.download(
                id: program.id,
                title: program.title,
                stationName: program.stationName,
                date: program.date,
                cover: program.cover,
                remote: url
            )
        }
    }

    private func startBatch() {
        let targets = shownEpisodes.filter { picked.contains($0.id) }
        guard !targets.isEmpty else { return }
        batchTotal = targets.count
        batchDone = 0
        batchRunning = true

        Task {
            guard await MainActor.run(body: { LicenseGate.allowDownload() }) else {
                await MainActor.run {
                    batchRunning = false
                    batchMessage = DownloadLock.needCardKeyTip
                }
                return
            }
            for episode in targets {
                let program = episode.program(show: pick, cover: pick.cover ?? "")
                if downloads.isDownloaded(program.id) {
                    await MainActor.run { batchDone += 1 }
                    continue
                }
                if let url = await playableURL(for: program) {
                    await downloads.download(
                        id: program.id,
                        title: program.title,
                        stationName: program.stationName,
                        date: program.date,
                        cover: program.cover,
                        remote: url
                    )
                }
                await MainActor.run { batchDone += 1 }
            }
            await MainActor.run {
                batchRunning = false
                batchMessage = "下载完成：\(batchDone)/\(batchTotal)。可以在电台首页的「下载管理」里找到。"
                selecting = false
                picked.removeAll()
            }
        }
    }

    private func durationText(_ seconds: Int) -> String {
        let m = seconds / 60
        if m >= 60 { return "\(m / 60) 小时 \(m % 60) 分" }
        return "\(m) 分钟"
    }
}

// MARK: - 播客封面

struct PodcastCover: View {
    let urlString: String
    var size: CGFloat = 48
    /// 铺满一行（网格里用），高度自动按正方形算
    var fillsWidth: Bool = false

    @State private var image: UIImage?

    private var corner: CGFloat { fillsWidth ? 12 : size * 0.22 }

    var body: some View {
        Group {
            if fillsWidth {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        content
                    }
            } else {
                content
                    .frame(width: size, height: size)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: urlString) {
            guard !urlString.isEmpty else {
                image = nil
                return
            }
            if let hit = CoverImageCache.shared.cached(urlString) {
                image = hit
                return
            }
            let loaded = await CoverImageCache.shared.image(for: urlString)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }

    @ViewBuilder
    private var content: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(Color.secondary.opacity(0.12))
            .overlay {
                Image(systemName: "headphones")
                    .font(.system(size: fillsWidth ? 24 : size * 0.36))
                    .foregroundStyle(.secondary)
            }
    }
}
