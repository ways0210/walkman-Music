import SwiftUI

// MARK: - 歌手主页（点击播放器顶部歌手名跳转：热门歌曲 + 专辑）

@MainActor
struct ArtistHomeSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    let artistName: String
    var artistSource: SongSource = .netease
    var artistID: String?
    /// 从已有导航栈推入时不再创建嵌套 NavigationStack，也不应用 sheet 专用修饰器。
    var embeddedInNavigation = false

    private static func cachedEntry(
        artistName: String,
        source: SongSource,
        artistID: String?
    ) -> ArtistHomeCache.Entry? {
        let identity = artistID?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ArtistHomeCache.shared.cached(for: "\(source.rawValue):\(identity)")
    }

    init(artist: Artist, embeddedInNavigation: Bool = false) {
        self.artistName = artist.name
        self.artistSource = artist.source
        self.artistID = artist.id
        self.embeddedInNavigation = embeddedInNavigation
        let cached = Self.cachedEntry(artistName: artist.name, source: artist.source, artistID: artist.id)
        _artist = State(initialValue: cached?.artist ?? artist)
        _hotSongs = State(initialValue: cached?.songs ?? [])
        _albums = State(initialValue: cached?.albums ?? [])
        _loading = State(initialValue: cached == nil || (cached?.songs.isEmpty == true && cached?.albums.isEmpty == true))
    }

    init(artistName: String, artistSource: SongSource = .netease, embeddedInNavigation: Bool = false) {
        self.artistName = artistName
        self.artistSource = artistSource
        self.artistID = nil
        self.embeddedInNavigation = embeddedInNavigation
        let cached = Self.cachedEntry(artistName: artistName, source: artistSource, artistID: nil)
        _artist = State(initialValue: cached?.artist)
        _hotSongs = State(initialValue: cached?.songs ?? [])
        _albums = State(initialValue: cached?.albums ?? [])
        _loading = State(initialValue: cached == nil || (cached?.songs.isEmpty == true && cached?.albums.isEmpty == true))
    }

    @State private var artist: Artist?
    @State private var hotSongs: [Song] = []
    @State private var albums: [Album] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchText = ""
    @AppStorage(BeansImmersiveDetailHeader.enabledKey) private var immersiveDetail = true
    @State private var showBatchDownload = false
    /// 单首长按「下载」的目标歌
    @State private var downloadTarget: Song?
    @State private var selectedAlbum: Album?
    @State private var loadTask: Task<Void, Never>?

    // 歌手主页改版：单曲 / 专辑 两个 tab 左右排列，歌手简介放在头像下面，
    // 数据按 tab 和滚动分页懒加载，不再一进页面就把整份歌单拉完。
    enum ArtistTab: Hashable { case songs, albums }

    @State private var activeTab: ArtistTab = .songs
    /// 酷狗歌手资料（简介、单曲数、专辑数）；其它平台没有这个接口，保持 nil
    @State private var singerInfo: KugouSingerDetail?
    @State private var songTotal = 0
    @State private var albumTotal = 0
    @State private var songRenderLimit = 30
    @State private var albumRenderLimit = 20
    @State private var loadingMoreSongs = false
    @State private var loadingMoreAlbums = false
    @State private var didLoadAlbumPage = false
    /// 已经拉到的页码，翻页时按它 +1，不靠数组长度反推（去重后长度会漂）
    @State private var loadedSongPage = 1
    @State private var loadedAlbumPage = 0
    @State private var introExpanded = false
    /// 其它平台（QQ / 网易云…）进来的歌手，按名字在酷狗找到的 singerid。
    /// 找到之后整页都用酷狗这套资料 / 单曲 / 专辑。
    @State private var kugouResolvedID: String?
    @State private var didStartLoad = false
    /// 下载入口是否显示：统一由远程配置 downloads.playlist 控制
    private var downloadFeatureUnlocked: Bool { DownloadEntranceGate.playlist }
    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true
    @StateObject private var followedStore = FollowedArtistStore.shared

    private var cacheKey: String {
        let identity = artistID?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(artistSource.rawValue):\(identity)"
    }

    var body: some View {
        Group {
            if embeddedInNavigation {
                artistPage
            } else {
                BeansNavigationStack { artistPage }
                    .modifier(BeansSheetModifier(detents: [.large], dragIndicator: true))
            }
        }
        .onAppear {
            // 只跑一次：从专辑详情、批量下载返回时视图会再次 appear，
            // 如果每次都 load()，已经翻出来的第 2、3 页会被打回第 1 页。
            guard !didStartLoad else { return }
            didStartLoad = true
            loadTask?.cancel()
            loadTask = Task { await load() }
        }
        .onDisappear {
            loadTask?.cancel()
        }
        .sheet(isPresented: $showBatchDownload) {
            BatchDownloadSheet(songs: renderedSongs, title: "下载歌手歌曲")
                .environmentObject(theme)
        }
        .sheet(item: $downloadTarget) { song in
            DownloadQualitySheet(song: song)
                .environmentObject(theme)
        }
        .sheet(item: $selectedAlbum) { album in
            if let player = PlayerManager.shared {
                AlbumDetailView(album: album)
                    .environmentObject(player)
                    .environmentObject(theme)
            }
        }
    }

    @ViewBuilder
    private var artistPage: some View {
        ZStack {
            // 歌手页沿用主页壁纸，不受“同步到全部页面”开关影响。
            GlassBackdrop(customColor: theme.customBackground, homeMode: true)
            Group {
                if loading {
                    artistLoadingState
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            artistHeader
                            if let intro = singerIntroText {
                                artistIntroBlock(intro)
                            }
                            artistTabBar
                            if activeTab == .albums {
                                albumsList
                            } else {
                                artistSearchField
                                hotSongsSection
                            }
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 16)
                    }
                    .beansScrollIndicatorsHidden()
                    .scrollDismissesKeyboard(.interactively)
                }
            }
        }
        .beansDetailMiniPlayer()
        .beansSwipeBack()
        .navigationTitle("歌手主页")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                BeansDetailProfileShortcut()
            }
        }
    }

    @ViewBuilder
    private var artistHeader: some View {
        if immersiveDetail {
            BeansImmersiveDetailHeader(coverURL: artist?.coverURL, title: artistDisplayName,
                                      metadata: artistStatLine, portrait: true)
        } else {
        HStack(spacing: 14) {
            BeansAvatarView(remoteURL: artist?.coverURL, size: 72)
            .background(Color.beansGlassFill, in: Circle())

            VStack(alignment: .leading, spacing: 6) {
                Text(artistDisplayName)
                    .font(BeansFont.appFont(20, .bold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text(artistStatLine)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        }
    }

    // MARK: - 简介 / tab / 专辑列表 / 分页

    /// 歌手简介优先取酷狗 singer/info 的 profile（那段干净介绍），没有就不显示。
    /// 页面标题用的歌手名：拿不到接口数据时，也不要整串「周杰伦、Hosea、Alan柯有伦」糊上去
    private var artistDisplayName: String {
        if let name = artist?.name, !name.isEmpty { return name }
        let raw = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = raw.components(separatedBy: CharacterSet(charactersIn: "、/／&＆,，"))
        if let first = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty {
            return first
        }
        return raw
    }

    /// 头部那行小字：单曲数 / 专辑数（酷狗接口给的真实总数，不是已加载条数）
    private var artistStatLine: String {
        var parts: [String] = []
        let songs = songTotal > 0 ? songTotal : hotSongs.count
        let albumCount = albumTotal > 0 ? albumTotal : albums.count
        if songs > 0 { parts.append("单曲 \(songs)") }
        if albumCount > 0 { parts.append("专辑 \(albumCount)") }
        if let info = singerInfo, info.mvCount > 0 { parts.append("MV \(info.mvCount)") }
        return parts.joined(separator: " · ")
    }

    private var singerIntroText: String? {
        if let info = singerInfo, !info.intro.isEmpty { return info.intro }
        return nil
    }

    private func artistIntroBlock(_ intro: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(intro)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
                .lineSpacing(3)
                .lineLimit(introExpanded ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { introExpanded.toggle() }
            } label: {
                Text(introExpanded ? "收起" : "展开")
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(Color.beansAmber)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
    }

    /// 单曲 / 专辑 左右排列的 tab，选中的字加粗并在下面压一条短横线。
    private var artistTabBar: some View {
        HStack(spacing: 24) {
            artistTabButton(title: "单曲", count: songCountCaption, tab: .songs) {
                activeTab = .songs
            }
            artistTabButton(title: "专辑", count: albumCountCaption, tab: .albums) {
                activeTab = .albums
                Task { await ensureAlbumPageLoaded() }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.beansComment.opacity(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, 16)
        }
    }

    private func artistTabButton(
        title: String,
        count: String,
        tab: ArtistTab,
        action: @escaping () -> Void
    ) -> some View {
        let selected = activeTab == tab
        return Button {
            BeansHaptics.tap()
            withAnimation(.easeInOut(duration: 0.16)) { action() }
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(BeansFont.appFont(selected ? 17 : 16, selected ? .bold : .medium))
                        .foregroundStyle(selected ? Color.beansLabel : Color.beansComment)
                    if !count.isEmpty {
                        Text(count)
                            .font(BeansFont.appFont(12, .medium, .rounded))
                            .foregroundStyle(selected ? Color.beansAmber : Color.beansComment.opacity(0.8))
                            .monospacedDigit()
                    }
                }
                Capsule()
                    .fill(selected ? Color.beansAmber : Color.clear)
                    .frame(width: 22, height: 3)
            }
            .padding(.top, 6)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var songCountCaption: String {
        let value = songTotal > 0 ? songTotal : hotSongs.count
        return value > 0 ? "\(value)" : ""
    }

    private var albumCountCaption: String {
        let value = albumTotal > 0 ? albumTotal : albums.count
        return value > 0 ? "\(value)" : ""
    }

    /// 单曲先按搜索词过滤，再按当前渲染上限切片（本地已有的先显示，不够再拉下一页）。
    private var renderedSongs: [Song] {
        let base = displayedHotSongs
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty { return base }
        return Array(base.prefix(max(songRenderLimit, 1)))
    }

    private var renderedAlbums: [Album] {
        Array(albums.prefix(max(albumRenderLimit, 1)))
    }

    /// 酷狗风格专辑列表：封面 + 专辑名 + 发行日期 + 几首。
    private var albumsList: some View {
        LazyVStack(spacing: 0) {
            if albums.isEmpty {
                if loadingMoreAlbums {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else {
                    Text("暂无专辑")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansComment)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            } else {
                ForEach(Array(renderedAlbums.enumerated()), id: \.element.id) { index, album in
                    Button {
                        openAlbum(album)
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: album.coverURL, size: 56, cornerRadius: 10)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(album.name)
                                    .font(BeansFont.appFont(15, .medium))
                                    .foregroundStyle(Color.beansLabel)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(albumCaption(album))
                                    .font(BeansFont.appFont(11))
                                    .foregroundStyle(Color.beansComment)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 7)
                        .padding(.horizontal, 16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onAppear { loadMoreAlbumsIfNeeded(index: index) }
                }
                if loadingMoreAlbums {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
            }
        }
    }

    private func albumCaption(_ album: Album) -> String {
        var parts: [String] = []
        if let date = album.releaseDate, !date.isEmpty { parts.append(date) }
        if let count = album.trackCount, count > 0 { parts.append("\(count)首") }
        return parts.isEmpty ? album.releaseCaption : parts.joined(separator: "  ")
    }

    /// 滚到倒数第 3 行时再拉下一页，不预取。
    private func loadMoreSongsIfNeeded(index: Int) {
        guard index >= renderedSongs.count - 3 else { return }
        if songRenderLimit < displayedHotSongs.count {
            songRenderLimit += 30
            return
        }
        guard artistSource == .kugou, hotSongs.count < songTotal, !loadingMoreSongs else { return }
        Task { await loadNextSongPage() }
    }

    private func loadMoreAlbumsIfNeeded(index: Int) {
        guard index >= renderedAlbums.count - 3 else { return }
        if albumRenderLimit < albums.count {
            albumRenderLimit += 20
            return
        }
        guard artistSource == .kugou, albums.count < albumTotal, !loadingMoreAlbums else { return }
        Task { await loadNextAlbumPage() }
    }

    @MainActor
    private func loadNextSongPage() async {
        guard artistSource == .kugou, !loadingMoreSongs,
              let singerID = kugouSingerID else { return }
        loadingMoreSongs = true
        let page = loadedSongPage + 1
        if let result = try? await KugouMusicAPI.shared.singerSongPage(singerID: singerID, page: page, limit: 30) {
            var seen = Set(hotSongs.map(\.identityKey))
            var appended = hotSongs
            for song in result.songs where seen.insert(song.identityKey).inserted {
                appended.append(song)
            }
            hotSongs = appended
            loadedSongPage = page
            if result.total > 0 { songTotal = result.total }
            songRenderLimit = max(songRenderLimit, appended.count)
        }
        loadingMoreSongs = false
    }

    @MainActor
    private func loadNextAlbumPage() async {
        guard artistSource == .kugou, !loadingMoreAlbums,
              let singerID = kugouSingerID else { return }
        loadingMoreAlbums = true
        let page = loadedAlbumPage + 1
        if let result = try? await KugouMusicAPI.shared.singerAlbumPage(singerID: singerID, page: page, limit: 20) {
            var seen = Set(albums.map(\.id))
            var appended = albums
            for album in result.albums where seen.insert(album.id).inserted {
                appended.append(album)
            }
            albums = appended
            loadedAlbumPage = page
            if result.total > 0 { albumTotal = result.total }
            albumRenderLimit = max(albumRenderLimit, appended.count)
        }
        loadingMoreAlbums = false
    }

    /// 切到「专辑」tab 时才拉第一页专辑；没点过就不请求。
    @MainActor
    private func ensureAlbumPageLoaded() async {
        guard !didLoadAlbumPage else { return }
        didLoadAlbumPage = true
        guard artistSource == .kugou, let singerID = kugouSingerID else { return }
        loadingMoreAlbums = true
        if let result = try? await KugouMusicAPI.shared.singerAlbumPage(singerID: singerID, page: 1, limit: 20),
           !result.albums.isEmpty {
            albums = result.albums
            loadedAlbumPage = 1
            albumTotal = max(result.total, result.albums.count)
            albumRenderLimit = max(albumRenderLimit, result.albums.count)
        }
        loadingMoreAlbums = false
    }

    /// 当前页面对应的酷狗歌手 ID（可能来自 Artist.id，也可能带 kugou- 前缀）
    private var kugouSingerID: String? {
        if let resolved = kugouResolvedID, !resolved.isEmpty { return resolved }
        guard let raw = artist?.id ?? artistID, !raw.isEmpty else { return nil }
        if raw.hasPrefix("qq-") || raw.hasPrefix("netease-") { return nil }
        let trimmed = raw.replacingOccurrences(of: "kugou-", with: "")
        return trimmed.isEmpty ? nil : trimmed
    }

    private var artistLoadingState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    BeansShimmerSkeleton(cornerRadius: 36)
                        .frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 9) {
                        BeansShimmerSkeleton(cornerRadius: 6)
                            .frame(width: 150, height: 18)
                        BeansShimmerSkeleton(cornerRadius: 5)
                            .frame(width: 180, height: 12)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)

                BeansShimmerSkeleton(cornerRadius: 7)
                    .frame(width: 86, height: 18)
                    .padding(.horizontal, 16)

                HStack(spacing: 10) {
                    BeansShimmerSkeleton(cornerRadius: 16)
                        .frame(height: 38)
                    BeansShimmerSkeleton(cornerRadius: 16)
                        .frame(height: 38)
                }
                .padding(.horizontal, 16)

                BeansSongRowsLoadingState(rowCount: 8, coverSize: 40, showsRank: true, horizontalPadding: 16)
            }
            .padding(.top, 6)
            .padding(.bottom, 170)
        }
        .beansScrollIndicatorsHidden()
    }

    private var followButton: some View {
        let name = artist?.name ?? artistName
        let following = followedStore.isFollowing(name: name, source: artistSource)
        return Button {
            BeansHaptics.tap()
            let nowFollowing = followedStore.toggle(
                name: name,
                source: artistSource,
                avatar: artist?.coverURL
            )
            ToastCenter.shared.show(nowFollowing ? "已关注 \(name)" : "已取消关注")
        } label: {
            HStack(spacing: 5) {
                Image(systemName: following ? "checkmark" : "plus")
                    .font(.system(size: 11, weight: .bold))
                Text(following ? "已关注" : "关注")
                    .font(BeansFont.appFont(13, .semibold))
            }
            .foregroundStyle(following ? Color.beansComment : Color.beansAmber)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(
                Capsule().fill(Color.beansGlassFill)
            )
            .overlay(
                Capsule().strokeBorder(Color.beansAmber.opacity(following ? 0 : 0.35), lineWidth: 0.8)
            )
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.94))
        .accessibilityLabel(following ? "取消关注 \(name)" : "关注 \(name)")
    }

    private var hotSongsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !hotSongs.isEmpty {
                HStack(spacing: 12) {
                    GlassButton(title: "播放全部", systemName: "play.fill", prominent: true, expandsHorizontally: true) {
                        BeansHaptics.tap()
                        PlayerManager.shared?.play(songs: renderedSongs, startAt: 0)
                    }
                    followButton
                    if downloadFeatureUnlocked, renderedSongs.count > 1 {
                        GlassIconButton(systemName: "arrow.down.to.line.compact", size: 44, forceLiquid: true) {
                            BeansHaptics.tap()
                            showBatchDownload = true
                        }
                        .accessibilityLabel("批量下载")
                        .help("批量下载")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 2)
            }
            if hotSongs.isEmpty {
                Text("暂无歌曲")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansComment)
                    .padding(.horizontal, 16)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(renderedSongs.enumerated()), id: \.element.identityKey) { index, song in
                        Button {
                            BeansHaptics.tap()
                            PlayerManager.shared?.play(songs: renderedSongs, startAt: index)
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)")
                                    .font(BeansFont.appFont(13, .semibold, .rounded))
                                    .foregroundStyle(index < 3 ? Color.beansAmber : Color.beansComment)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(width: 32, alignment: .trailing)
                                CoverImage(url: song.coverURL, song: song, size: 40, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(song.name)
                                            .font(BeansFont.appFont(14, .medium))
                                            .foregroundStyle(Color.beansLabel)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .layoutPriority(1)
                                        if showSongVIPBadge, song.isVIP {
                                            VIPBadgeView(text: "VIP")
                                        }
                                    }
                                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                    Text(song.album)
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(Color.beansComment)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 16)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                PlayerManager.shared?.playNext(song)
                            } label: {
                                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                            }
                            Button {
                                PlayerManager.shared?.play(songs: renderedSongs, startAt: index)
                            } label: {
                                Label("立即播放", systemImage: "play.fill")
                            }
                            if downloadFeatureUnlocked {
                                Divider()
                                Button {
                                    downloadTarget = song
                                } label: {
                                    Label("下载", systemImage: "arrow.down.circle")
                                }
                            }
                        }
                        .onAppear { loadMoreSongsIfNeeded(index: index) }
                    }
                    if loadingMoreSongs {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                }
            }
        }
    }

    /// 自己的搜索框：系统 .searchable 放在 sheet 里，键盘一弹会把框顶到 sheet 顶部外面，
    /// 和拖拽条叠在一起（就是那个错位的样子）。这里换成页内输入框，位置永远在内容里。
    private var artistSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.beansComment)
            TextField(beansLocalized("搜索歌手歌曲", "Search artist songs"), text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(BeansFont.appFont(15))
                .foregroundStyle(Color.beansLabel)
            if !searchText.isEmpty {
                Button {
                    BeansHaptics.tap()
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.beansComment.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.beansGlassFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16)
    }

    private var displayedHotSongs: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return hotSongs }
        return hotSongs.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    private var albumsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            albumShelf(title: "专辑", albums: studioAlbums)
            albumShelf(title: "EP 与单曲", albums: epsAndSingles)
        }
    }

    private var studioAlbums: [Album] {
        albums.filter { !$0.isEPOrSingle }
    }

    private var epsAndSingles: [Album] {
        albums.filter(\.isEPOrSingle)
    }

    @ViewBuilder
    private func albumShelf(title: String, albums: [Album]) -> some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(BeansFont.appFont(17, .bold))
                    .foregroundStyle(Color.beansLabel)
                    .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(albums) { album in
                            Button {
                                openAlbum(album)
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    CoverImage(url: album.coverURL, size: 160, cornerRadius: 12)
                                    Text(album.name)
                                        .font(BeansFont.appFont(13, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                        .frame(width: 160, alignment: .leading)
                                    Text(album.releaseCaption)
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(Color.beansComment)
                                        .lineLimit(1)
                                        .frame(width: 160, alignment: .leading)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func openAlbum(_ album: Album) {
        BeansHaptics.tap()
        selectedAlbum = album
    }

    private func load() async {
        let cache = ArtistHomeCache.shared
        let cachedEntry = cache.cached(for: cacheKey)
        if let cached = cachedEntry {
            artist = cached.artist ?? artist
            hotSongs = songsCreditedToCurrentArtist(cached.songs)
            albums = cached.albums
            loading = false
            errorMessage = nil
            if cache.isFresh(cached), !BeansNetworkStatus.shared.isReachable {
                return
            }
        } else {
            loading = true
        }
        errorMessage = nil
        if artistSource == .kugou {
            await loadKugouArtist()
        } else if let matched = await resolveKugouArtistByName() {
            // QQ / 网易云等等进来的歌手，也统一用酷狗这套库：
            // 按名字在酷狗找到人之后，资料、单曲、专辑全走酷狗。
            // 多歌手拼接的名字（“周杰伦、Hosea、Alan柯有伦”）也只显示主歌手。
            artist = matched
            kugouResolvedID = matched.id
            await loadKugouArtist(singerIDOverride: matched.id)
        } else if artistSource == .qq {
            await loadQQArtist()
        } else if artistSource == .kuwo || artistSource == .migu {
            await loadAdditionalCatalogArtist()
        } else {
            await loadNetEaseArtist()
        }
        // A transient catalog response must never replace a visible cached page with
        // empty sections. Keep the last successful section independently while the
        // other section refreshes in the background.
        if let cached = cachedEntry {
            if hotSongs.isEmpty, !cached.songs.isEmpty {
                hotSongs = songsCreditedToCurrentArtist(cached.songs)
            }
            if albums.isEmpty, !cached.albums.isEmpty {
                albums = cached.albums
            }
            if artist == nil {
                artist = cached.artist
            }
        }
        if !hotSongs.isEmpty || !albums.isEmpty {
            cache.save(artist: artist, songs: hotSongs, albums: albums, for: cacheKey)
        }
        loading = false
        if !hotSongs.isEmpty || !albums.isEmpty { errorMessage = nil }
    }

    private func loadNetEaseArtist() async {
        do {
            let id: Int
            if let artistID, let parsed = Int(artistID.replacingOccurrences(of: "netease-", with: "")), parsed > 0 {
                id = parsed
            } else {
                let artists = try await NetEaseAPI.shared.searchArtists(keyword: artistName, limit: 5)
                guard let first = artists.first else {
                    errorMessage = "未找到歌手「\(artistName)」"
                    loading = false
                    return
                }
                artist = first
                id = Int(first.id.replacingOccurrences(of: "netease-", with: "")) ?? 0
            }
            async let songsTask = (try? NetEaseAPI.shared.artistHotSongs(artistID: id, limit: 300)) ?? []
            async let albumsTask = (try? NetEaseAPI.shared.artistAlbums(artistID: id)) ?? []
            let fetchedSongs = await songsTask
            if !fetchedSongs.isEmpty {
                hotSongs = fetchedSongs
            }
            // 接口异常时兜底：分页搜索补全歌手歌曲（避免再次退回 30 首）。
            if fetchedSongs.isEmpty {
                var fallback: [Song] = []
                for offset in stride(from: 0, to: 300, by: 30) {
                    let page = (try? await NetEaseAPI.shared.search(keyword: artistName, limit: 30, offset: offset)) ?? []
                    if page.isEmpty { break }
                    fallback.append(contentsOf: page)
                    if page.count < 30 { break }
                }
                if !fallback.isEmpty {
                    hotSongs = fallback
                }
            }
            persistLoadedContent()
            let fetchedAlbums = await albumsTask
            if !fetchedAlbums.isEmpty {
                self.albums = fetchedAlbums
            } else {
                self.albums = await searchedAlbumsForCurrentArtist()
            }
            loading = false
        } catch {
            errorMessage = error.localizedDescription
            loading = false
        }
    }

    /// QQ 歌手：优先用歌手 mid 拉热门歌曲，失败则按歌手名搜索 QQ 歌曲（保证不是网易云数据）
    private func loadQQArtist() async {
        async let albumsTask = searchedAlbumsForCurrentArtist()
        var mid: String? = nil
        if let artistID, !artistID.hasPrefix("qq-") {
            mid = artistID
        } else if let first = (try? await QQMusicAPI.shared.searchArtists(keyword: artistName, limit: 5))?.first {
            artist = first
            mid = first.id
        }
        var songs = (try? await QQMusicAPI.shared.artistHotSongs(mid: mid, name: artistName, limit: 300)) ?? []
        if songs.isEmpty {
            var fallback: [Song] = []
            for offset in stride(from: 0, to: 300, by: 30) {
                let page = (try? await QQMusicAPI.shared.searchSongs(keyword: artistName, limit: 30, offset: offset)) ?? []
                if page.isEmpty { break }
                fallback.append(contentsOf: page)
                if page.count < 30 { break }
            }
            var seen = Set<String>()
            songs = fallback.filter { seen.insert($0.identityKey).inserted }
        }
        if !songs.isEmpty {
            hotSongs = songs
        }
        persistLoadedContent()
        let fetchedAlbums = await albumsTask
        if !fetchedAlbums.isEmpty {
            albums = fetchedAlbums
        }
        loading = false
    }

    /// 酷狗歌手主页优先走作者歌曲接口，再补 `singer/song` 和综合搜索结果，
    /// 避免部分歌手页只停在首批 19 首。
    private func loadKugouArtist(singerIDOverride: String? = nil) async {
        let resolvedArtist: Artist?
        if let override = singerIDOverride, !override.isEmpty {
            kugouResolvedID = override
            resolvedArtist = Artist(
                id: override,
                name: artist?.name ?? artistName,
                coverURL: artist?.coverURL,
                source: .kugou
            )
        } else if let artistID,
           !artistID.isEmpty,
           !artistID.hasPrefix("qq-") {
            let rawID = artistID.replacingOccurrences(of: "kugou-", with: "")
            resolvedArtist = artist ?? Artist(id: rawID, name: artistName, coverURL: nil, source: .kugou)
        } else {
            resolvedArtist = (try? await KugouMusicAPI.shared.searchArtists(keyword: artistName, limit: 10))?.first
        }
        if let resolvedArtist {
            artist = resolvedArtist
        }
        let identity = singerIDOverride
            ?? (resolvedArtist?.id ?? artist?.id ?? artistID ?? "").replacingOccurrences(of: "kugou-", with: "")
        guard !identity.isEmpty, !identity.hasPrefix("qq-"), !identity.hasPrefix("netease-") else {
            loading = false
            return
        }

        // 进页面只发两个请求：歌手资料 + 单曲第 1 页。
        // 专辑不在这里拉，等切到「专辑」tab 再拉第一页，往下滑再拉下一页。
        async let detailTask = KugouMusicAPI.shared.singerDetail(singerID: identity)
        async let songsTask = KugouMusicAPI.shared.singerSongPage(singerID: identity, page: 1, limit: 30)
        let detail = try? await detailTask
        let songPage = try? await songsTask

        if let detail {
            singerInfo = detail
            if detail.songCount > 0 { songTotal = detail.songCount }
            if detail.albumCount > 0 { albumTotal = detail.albumCount }
            if artist?.coverURL == nil, let cover = detail.coverURL {
                artist = Artist(
                    id: artist?.id ?? identity,
                    name: artist?.name ?? detail.name,
                    coverURL: cover,
                    source: .kugou
                )
            }
        }

        if let songPage, !songPage.songs.isEmpty {
            hotSongs = songPage.songs
            if songPage.total > 0 { songTotal = songPage.total }
            songRenderLimit = max(songRenderLimit, hotSongs.count)
        }

        // 官方接口没给东西时退回按名字搜索，保证页面不是空的（只在失败时才付这个代价）
        if hotSongs.isEmpty {
            async let exact = KugouMusicAPI.shared.searchSongs(keyword: artistName, limit: 60)
            async let works = KugouMusicAPI.shared.searchSongs(keyword: "\(artistName) 歌曲", limit: 60)
            let batches = [
                (try? await exact) ?? [],
                (try? await works) ?? [],
            ]
            var seen = Set<String>()
            var songs: [Song] = []
            for song in batches.flatMap({ $0 }) where seen.insert(song.identityKey).inserted {
                songs.append(song)
            }
            hotSongs = songs
            songRenderLimit = max(songRenderLimit, songs.count)
        }

        persistLoadedContent()
        BeansLogger.shared.log(
            "酷狗歌手主页完成：artist=\(artistName) 首屏歌曲=\(hotSongs.count) 单曲总数=\(songTotal) 专辑总数=\(albumTotal)",
            level: .debug
        )
        loading = false
    }

    /// 其它平台进来的歌手：按名字去酷狗找人，名字能对上才用。
    /// 对不上就返回 nil，让调用方退回原来那个平台的逻辑，避免张冠李戴。
    /// 其它平台进来的歌手：按名字去酷狗找人，名字能对上才用。
    /// 对不上就返回 nil，让调用方退回原来那个平台的逻辑，避免张冠李戴。
    private func resolveKugouArtistByName() async -> Artist? {
        let raw = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if let cached = kugouResolvedID, !cached.isEmpty {
            return Artist(id: cached, name: artist?.name ?? raw, coverURL: artist?.coverURL, source: .kugou)
        }
        for keyword in artistNameCandidates() {
            guard let candidates = try? await KugouMusicAPI.shared.searchArtists(keyword: keyword, limit: 10) else {
                continue
            }
            let target = keyword.lowercased()
            let exact = candidates.first {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target
            }
            let fuzzy = candidates.first {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().contains(target)
            }
            guard let match = exact ?? fuzzy else { continue }
            let cleaned = match.id.replacingOccurrences(of: "kugou-", with: "")
            guard !cleaned.isEmpty else { continue }
            return Artist(
                id: cleaned,
                name: match.name,
                coverURL: match.coverURL ?? artist?.coverURL,
                source: .kugou
            )
        }
        return nil
    }

    /// 歌曲里的歌手字段经常是「周杰伦、Hosea、Alan柯有伦」这种拼接串，
    /// 直接用整串去搜什么也搜不到，所以要拆开一个个试（整串优先）。
    private func artistNameCandidates() -> [String] {
        let raw = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        var results = [raw]
        var parts = [raw]
        for separator in ["、", "/", "／", "&", "＆", ",", "，", " feat. ", " feat ", "feat.", " ft. ", " x ", " X "] {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 20, !results.contains(trimmed) else { continue }
            results.append(trimmed)
        }
        return results
    }
        let normalizedTarget = target.lowercased()
        let exact = candidates.first { item in
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return name == normalizedTarget
        }
        let fuzzy = candidates.first { item in
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return name.contains(normalizedTarget) || normalizedTarget.contains(name)
        }
        guard let match = exact ?? fuzzy,
              let id = Optional(match.id), !id.isEmpty else { return nil }
        let cleaned = id.replacingOccurrences(of: "kugou-", with: "")
        guard !cleaned.isEmpty else { return nil }
        return cleaned
    }

    /// 补充目录没有独立的歌手详情接口时，使用同源歌曲搜索构建歌手页，
    /// 不回退到其它平台，避免来源和封面错位。
    private func loadAdditionalCatalogArtist() async {
        async let albumsTask = searchedAlbumsForCurrentArtist()
        if artist?.coverURL == nil {
            let candidates: [Artist]
            switch artistSource {
            case .kuwo:
                candidates = (try? await AdditionalCatalogSearchAPI.searchKuwoArtists(keyword: artistName, limit: 20)) ?? []
            case .migu:
                candidates = (try? await AdditionalCatalogSearchAPI.searchMiguArtists(keyword: artistName, limit: 20)) ?? []
            case .bilibili:
                candidates = []
            default:
                candidates = []
            }
            let normalizedName = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
            if let resolved = candidates.first(where: { $0.name == normalizedName }) ?? candidates.first {
                artist = resolved
            }
        }
        let songs: [Song]
        switch artistSource {
        case .kuwo:
            songs = (try? await AdditionalCatalogSearchAPI.searchKuwo(keyword: artistName, limit: 100)) ?? []
        case .migu:
            songs = (try? await AdditionalCatalogSearchAPI.searchMigu(keyword: artistName, limit: 100)) ?? []
        case .qishui:
            songs = []
        case .bilibili:
            songs = []
        default:
            songs = []
        }
        let fetchedSongs = songsCreditedToCurrentArtist(songs)
        if !fetchedSongs.isEmpty {
            hotSongs = fetchedSongs
        }
        persistLoadedContent()
        let fetchedAlbums = await albumsTask
        if !fetchedAlbums.isEmpty {
            albums = fetchedAlbums
        }
        if artist == nil {
            artist = Artist(
                id: artistID ?? "\(artistSource.rawValue)-\(artistName)",
                name: artistName,
                coverURL: fetchedSongs.first?.coverURL,
                source: artistSource
            )
        }
        loading = false
        if hotSongs.isEmpty { errorMessage = "未找到歌手「\(artistName)」" }
    }

    private func searchedAlbumsForCurrentArtist() async -> [Album] {
        let candidates: [Album]
        switch artistSource {
        case .qq:
            candidates = (try? await QQMusicAPI.shared.searchAlbums(keyword: artistName, limit: 60)) ?? []
        case .kugou:
            candidates = (try? await KugouMusicAPI.shared.searchAlbums(keyword: artistName, limit: 60)) ?? []
        case .kuwo:
            candidates = (try? await AdditionalCatalogSearchAPI.searchKuwoAlbums(keyword: artistName, limit: 60)) ?? []
        case .migu:
            candidates = (try? await AdditionalCatalogSearchAPI.searchMiguAlbums(keyword: artistName, limit: 60)) ?? []
        case .netease:
            candidates = (try? await NetEaseAPI.shared.searchAlbums(keyword: artistName, limit: 60)) ?? []
        case .qishui:
            candidates = []
        case .bilibili:
            candidates = []
        case .webdav: candidates = []
        }
        let expected = normalizedArtistName(artistName)
        guard !expected.isEmpty else { return Array(candidates.prefix(60)) }
        let matched = candidates.filter { album in
            let albumArtist = normalizedArtistName(album.artistName)
            return !albumArtist.isEmpty && (albumArtist.contains(expected) || expected.contains(albumArtist))
        }
        return Array((matched.isEmpty ? candidates : matched).prefix(60))
    }

    private func normalizedArtistName(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: #"[(].*?[)]"#, with: "", options: .regularExpression)
            .filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    private func songsCreditedToCurrentArtist(_ songs: [Song]) -> [Song] {
        let expected = Set([artistName, artist?.name]
            .compactMap { $0 }
            .flatMap(artistNameTokens))
        guard !expected.isEmpty else { return songs }
        let matched = songs.filter { song in
            !expected.isDisjoint(with: Set(artistNameTokens(song.artists)))
        }
        return matched.isEmpty ? songs : matched
    }

    private func artistNameTokens(_ value: String) -> [String] {
        let separators = CharacterSet(charactersIn: "/／,，、&＆+＋|｜;；")
        return value
            .components(separatedBy: separators)
            .map(normalizedArtistName)
            .filter { !$0.isEmpty }
    }

    /// 歌曲列表先到时立即落盘，不能因为专辑请求较慢或用户返回上一页而丢掉
    /// 已经成功加载的歌手页内容。
    private func persistLoadedContent() {
        guard !hotSongs.isEmpty || !albums.isEmpty else { return }
        hotSongs = songsCreditedToCurrentArtist(hotSongs)
        ArtistHomeCache.shared.save(artist: artist, songs: hotSongs, albums: albums, for: cacheKey)
    }
}
