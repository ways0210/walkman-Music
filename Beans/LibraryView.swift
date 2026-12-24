import SwiftUI

private enum LibraryRoute: Hashable {
    case playlist(Playlist)
}

enum LibraryProvider: String, CaseIterable, Identifiable {
    case netease = "网易云音乐"
    case qq = "QQ音乐"
    case kugou = "酷狗音乐"
    case qishui = "汽水音乐"
    case bilibili = "哔哩哔哩"

    var id: String { rawValue }

    var tint: LinearGradient {
        switch self {
        case .netease:
            return LinearGradient(colors: [Color(red: 0.93, green: 0.22, blue: 0.16), Color(red: 0.80, green: 0.15, blue: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .qq:
            return LinearGradient(colors: [Color(red: 0.15, green: 0.78, blue: 0.55), Color(red: 0.05, green: 0.58, blue: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .kugou:
            return LinearGradient(colors: [Color(red: 0.12, green: 0.58, blue: 0.95), Color(red: 0.02, green: 0.32, blue: 0.72)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .qishui:
            return LinearGradient(colors: [Color(red: 0.27, green: 0.37, blue: 0.98), Color(red: 0.12, green: 0.18, blue: 0.72)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .bilibili:
            return LinearGradient(colors: [Color(red: 1.0, green: 0.39, blue: 0.58), Color(red: 0.92, green: 0.22, blue: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    var icon: String {
        switch self {
        case .netease: return "cloud.fill"
        case .qq: return "play.rectangle.fill"
        case .kugou: return "music.note"
        case .qishui: return "drop.fill"
        case .bilibili: return "play.rectangle.fill"
        }
    }

    var brandImageName: String? {
        switch self {
        case .netease: return "BrandNetease"
        case .qq: return "BrandQQ"
        case .kugou: return "BrandKugou"
        case .qishui: return "BrandQishui"
        case .bilibili: return "BrandBilibili"
        }
    }
}

private extension LibraryProvider {
    var songSource: SongSource {
        switch self {
        case .netease: return .netease
        case .qq: return .qq
        case .kugou: return .kugou
        case .qishui: return .qishui
        case .bilibili: return .bilibili
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.beansUsesSharedRootBackdrop) private var usesSharedRootBackdrop
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var kugouAuth = KugouMusicAuth.shared
    @ObservedObject private var platformPrefs = PlatformPreferenceStore.shared

    @State private var showHistory = false
    @State private var showWebDAV = false
    @State private var showImportPlaylistSheet = false
    /// 网络歌单主页的「同步歌单」：强制重新拉一遍所有已登录平台的歌单
    @State private var cloudSyncRunning = false
    @State private var cloudSyncStatus: String?
    @State private var cloudSyncMessage: String?
    @State private var showNeteaseCloud = false
    @State private var showQQCloud = false
    @State private var showKugouCloud = false
    /// 歌单页的两个大入口：网络歌单 / 本地歌单（点进去才展开）
    @State private var libraryFolder: LibraryFolder?
    @State private var showRecentPlayed = false
    /// 听歌排行：跟在「最近播放」下面，默认折叠
    @State private var showPlayRank = false
    @State private var showFollowedArtists = false
    @StateObject private var followedStore = FollowedArtistStore.shared
    @State private var showLibraryPlatformMenu = false
    @State private var showProfile = false
    @State private var showSectionSort = false
    @State private var showSyncedPlaylistSort = false
    /// 音乐库板块顺序（本地音乐库 / 我的歌单 / 最近播放，可自定义）
    @State private var libraryOrder = SectionOrderStore.load(SectionOrderStore.libraryKey, defaults: SectionOrderStore.libraryDefaults)
    @State private var navigationPath: [LibraryRoute] = []
    @State private var legacyRoute: LibraryRoute?
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""
    @State private var pendingDelete: Playlist?
    @State private var showDeleteConfirm = false
    /// Persist the selected music-library provider across app relaunches.
    @AppStorage("beans.librarySource") private var librarySourceRaw = LibraryProvider.netease.rawValue
    @AppStorage("beans.homeHeaderHideSort") private var hideSortButton = false
    @AppStorage(PlatformPreferenceStore.hidePickerKey) private var hidePlatformPicker = false
    @State private var qqPlaylists: [Playlist] = []
    @State private var qqLoading = false
    @State private var qqSavedAt = Date.distantPast
    @State private var kugouPlaylists: [Playlist] = []
    @State private var kugouLoading = false
    @State private var kugouSavedAt = Date.distantPast
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.liquid.rawValue
    private var libraryProviders: [LibraryProvider] { platformPrefs.enabledLibraryProviders }

    private var source: LibraryProvider {
        get {
            guard let saved = LibraryProvider(rawValue: librarySourceRaw), libraryProviders.contains(saved) else {
                return libraryProviders.first ?? .netease
            }
            return saved
        }
        nonmutating set {
            librarySourceRaw = newValue.rawValue
        }
    }

    private var orderedNeteasePlaylists: [Playlist] {
        SyncedPlaylistOrderStore.shared.ordered(auth.playlists, source: .netease)
    }

    private var orderedQQPlaylists: [Playlist] {
        SyncedPlaylistOrderStore.shared.ordered(qqPlaylists, source: .qq)
    }

    private var orderedKugouPlaylists: [Playlist] {
        SyncedPlaylistOrderStore.shared.ordered(kugouPlaylists, source: .kugou)
    }

    private var qqCacheAccountID: String {
        let raw = qqAuth.rawUin
        return raw.isEmpty ? qqAuth.playlistUin : raw
    }

    private var kugouCacheAccountID: String {
        kugouAuth.userId
    }

    private var syncedPlaylistBinding: Binding<[Playlist]> {
        Binding(
            get: {
                switch source {
                case .netease: return orderedNeteasePlaylists
                case .qq: return orderedQQPlaylists
                case .kugou: return orderedKugouPlaylists
                case .qishui, .bilibili: return []
                }
            },
            set: { value in
                switch source {
                case .netease: auth.playlists = value
                case .qq: qqPlaylists = value
                case .kugou: kugouPlaylists = value
                case .qishui, .bilibili: break
                }
                SyncedPlaylistOrderStore.shared.save(value, source: source.songSource)
            }
        )
    }

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    var body: some View {
        let _ = theme.accent
        BeansNavigationStackWithPath(path: $navigationPath) {
        ZStack {
            if !usesSharedRootBackdrop {
                // 页面背景：同步开启时显示壁纸/背景色，否则默认氛围渐变
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            }
            // 实例级 UITabBar 清透风格（固定全透明，无需调节）
            TabBarAppearanceConfigurator()
            if #unavailable(iOS 16.0) {
                NavigationLink(
                    destination: libraryDestination(legacyRoute ?? .playlist(Playlist(id: 0, name: "", coverURL: nil))),
                    isActive: Binding(
                        get: { legacyRoute != nil },
                        set: { if !$0 { legacyRoute = nil } }
                    )
                ) {
                    EmptyView()
                }
                .hidden()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: isNativeClean ? 30 : 24) {
                if isNativeClean {
                        appleHeader
                    } else {
                        header
                    }
                    if let folder = libraryFolder {
                        libraryFolderHeader(folder)
                        switch folder {
                        case .cloud:
                            cloudFolderContent
                        case .local:
                            LocalMusicSection()
                            Button {
                                showWebDAV = true
                            } label: {
                                Label("WebDAV 音乐", systemImage: "externaldrive.connected.to.line.below")
                                    .font(BeansFont.appFont(15, .semibold))
                                    .foregroundStyle(Color.beansLabel)
                            }
                        }
                    } else {
                        libraryStatsCard
                        libraryFolderCards
                    }
                }
                .padding(.horizontal, isNativeClean ? 24 : 16)
                .padding(.top, isNativeClean ? 20 : 8)
                .padding(.bottom, 190)
                .beansAdaptiveContentWidth()
            }
            .beansScrollIndicatorsHidden()
        }
        .task {
            source = platformPrefs.ensureVisible(source)
        }
        .task(id: source) {
            await refreshCurrentSource(force: false)
        }
        .onAppear {
            source = platformPrefs.ensureVisible(source)
        }
        .onReceive(platformPrefs.changes) { _ in
            let next = platformPrefs.ensureVisible(source)
            if next != source { source = next }
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansNeteaseLoginDidUpdate)) { _ in
            guard platformPrefs.isEnabled(SearchProvider.netease) else { return }
            guard source == .netease else { return }
            Task { await auth.loadLibrary(force: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansQQLoginDidUpdate)) { _ in
            guard platformPrefs.isEnabled(SearchProvider.qq) else { return }
            guard source == .qq else { return }
            Task { await loadQQPlaylists(force: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansKugouLoginDidUpdate)) { _ in
            guard platformPrefs.isEnabled(SearchProvider.kugou) else { return }
            guard source == .kugou else { return }
            Task { await loadKugouPlaylists(force: true) }
        }
        .sheet(isPresented: $showFollowedArtists) {
            FollowedArtistsSheet()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showHistory) {
            HistoryView()
                .environmentObject(player)
                .environmentObject(auth)
                .environmentObject(theme)
        }
        .sheet(isPresented: $showWebDAV) {
            WebDAVView().environmentObject(player)
        }
        .sheet(isPresented: $showImportPlaylistSheet) {
            PlaylistImportSheet()
                .environmentObject(theme)
        }
        .sheet(isPresented: $showSectionSort) {
            SectionOrderSheet(
                title: "音乐库板块排序",
                sections: SectionOrderStore.libraryDefaults,
                order: $libraryOrder,
                platformOrder: Binding(
                    get: { platformPrefs.orderedRaw },
                    set: { platformPrefs.orderedRaw = $0 }
                )
            )
                .onDisappear { SectionOrderStore.save(SectionOrderStore.libraryKey, libraryOrder) }
        }
        .sheet(isPresented: $showSyncedPlaylistSort) {
            SyncedPlaylistOrderSheet(
                title: "\(source.rawValue)歌单排序",
                source: source.songSource,
                playlists: syncedPlaylistBinding
            )
            .environmentObject(theme)
        }
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") { createPlaylist() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("输入歌单名称，创建后同步到\(source.rawValue)")
        }
        .confirmationDialog("确定删除歌单「\(pendingDelete?.name ?? "")」吗？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { confirmDeletePlaylist() }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showProfile) {
            ProfileView(forceHomeBackdrop: true)
                .environmentObject(theme)
                .environmentObject(auth)
                .environmentObject(player)
                .modifier(BeansProfileSheetBackground())
        }
        .confirmationDialog("音乐库平台", isPresented: $showLibraryPlatformMenu, titleVisibility: .visible) {
            ForEach(libraryProviders) { candidate in
                Button {
                    BeansHaptics.tap()
                    guard source != candidate else { return }
                    source = candidate
                } label: {
                    Label(LocalizedStringKey(candidate.rawValue), systemImage: candidate == source ? "checkmark" : candidate.icon)
                }
            }
        }
        .beansNavigationDestination(for: LibraryRoute.self) { route in
            libraryDestination(route)
        }
    }
    }

    @ViewBuilder
    private func libraryDestination(_ route: LibraryRoute) -> some View {
        switch route {
        case .playlist(let playlist):
            PlaylistView(playlist: playlist)
                .environmentObject(player)
                .environmentObject(auth)
                .environmentObject(theme)
        }
    }

    private func openRoute(_ route: LibraryRoute) {
        if #available(iOS 16.0, *) {
            navigationPath.append(route)
        } else {
            legacyRoute = route
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                    libraryTitleButton
                }
                Spacer()
                HStack(spacing: 10) {
                BeansProfileShortcutButton {
                    showProfile = true
                }
                if !hideSortButton {
                    GlassIconButton(systemName: "arrow.up.arrow.down", forceLiquid: isNativeClean) {
                        BeansHaptics.tap()
                        showSectionSort = true
                    }
                    GlassIconButton(systemName: "list.number", forceLiquid: isNativeClean) {
                        BeansHaptics.tap()
                        showSyncedPlaylistSort = true
                    }
                }
                }
            }
        }
        .padding(.top, 8)
    }

    private var appleHeader: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                libraryTitleButton
                Spacer(minLength: 12)
                BeansProfileShortcutButton {
                    showProfile = true
                }
                if !hideSortButton {
                    GlassIconButton(systemName: "arrow.up.arrow.down", forceLiquid: isNativeClean) {
                        BeansHaptics.tap()
                        showSectionSort = true
                    }
                    GlassIconButton(systemName: "list.number", forceLiquid: isNativeClean) {
                        BeansHaptics.tap()
                        showSyncedPlaylistSort = true
                    }
                }
            }
            Rectangle()
                .fill(Color.beansLabel.opacity(0.10))
                .frame(height: 1)
        }
        .padding(.top, 4)
    }

    private var librarySubtitle: String {
        switch source {
        case .netease: return beansLocalized("网易云音乐歌单", "NetEase Cloud Music Playlists")
        case .qq: return "QQ 音乐收藏与歌单"
        case .kugou: return "酷狗云端歌单"
        case .qishui: return "汽水音乐云端歌单"
        case .bilibili: return "哔哩哔哩收藏夹"
        }
    }

    private var libraryTitleButton: some View {
        Text("音乐库")
            .font(BeansFont.appFont(isNativeClean ? 34 : 30, .bold))
            .foregroundStyle(Color.beansLabel)
            .contentShape(Rectangle())
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.55)
                    .onEnded { _ in
                        guard libraryProviders.count > 1 else { return }
                        BeansHaptics.select()
                        showLibraryPlatformMenu = true
                    }
            )
    }

    /// 与搜索页和歌单精选页一致的右上角快捷平台菜单。
    private var libraryPlatformMenu: some View {
        Menu {
            ForEach(libraryProviders) { candidate in
                Button {
                    BeansHaptics.tap()
                    guard source != candidate else { return }
                    source = candidate
                } label: {
                    Label(LocalizedStringKey(candidate.rawValue), systemImage: candidate == source ? "checkmark" : candidate.icon)
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let imageName = source.brandImageName {
                    Image(imageName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 15, height: 15)
                } else {
                    Image(systemName: source.icon)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(LocalizedStringKey(source.rawValue))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(BeansFont.appFont(12, .semibold))
            .foregroundStyle(Color.beansComment)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background {
                BeansGlass(shape: Capsule())
            }
            .contentShape(Capsule())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.94))
    }


    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "我的歌单", trailing: auth.isLoggedIn ? "新建" : nil) {
                if auth.isLoggedIn {
                    BeansHaptics.tap()
                    newPlaylistName = ""
                    showCreatePlaylist = true
                }
            }
            if !auth.isLoggedIn {
                EmptyStateView(icon: "music.note.list", text: "登录网易云音乐后即可查看你的歌单")
            } else if auth.playlists.isEmpty {
                createPlaylistCard
            } else {
                VStack(spacing: 0) {
                    ForEach(orderedNeteasePlaylists) { playlist in
                        Button {
                            openRoute(LibraryRoute.playlist(playlist))
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(url: playlist.coverURL, size: 56, cornerRadius: 12)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name)
                                        .font(BeansFont.appFont(15, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Text(beansSongCountText(playlist.trackCount))
                                        .font(BeansFont.appFont(12))
                                        .foregroundStyle(Color.beansComment)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.beansComment.opacity(0.6))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                BeansHaptics.tap()
                                requestDelete(playlist)
                            } label: {
                                Label("删除歌单", systemImage: "trash")
                            }
                        }
                        Divider().overlay(Color.beansComment.opacity(0.12))
                    }
                    // 新建歌单行
                    Button {
                        BeansHaptics.tap()
                        newPlaylistName = ""
                        showCreatePlaylist = true
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
                                    .foregroundStyle(Color.beansComment.opacity(0.45))
                                    .frame(width: 56, height: 56)
                                Image(systemName: "plus")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(Color.beansComment)
                            }
                            Text("新建歌单")
                                .font(BeansFont.appFont(15, .medium))
                                .foregroundStyle(Color.beansComment)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 6)
                .background {
                                        BeansGlass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .beansCardShadow(radius: 9, y: 3)
            }
        }
    }

    private var createPlaylistCard: some View {
        Button {
            BeansHaptics.tap()
            newPlaylistName = ""
            showCreatePlaylist = true
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .foregroundStyle(Color.beansComment.opacity(0.45))
                        .frame(width: 160, height: 160)
                    Image(systemName: "plus")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Color.beansComment)
                }
                Text("新建歌单")
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background {
                                BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "最近播放", trailing: "查看全部") {
                showHistory = true
            }
            if player.history.isEmpty {
                EmptyStateView(icon: "clock.arrow.circlepath", text: "暂无播放记录")
            } else {
                VStack(spacing: 0) {
                    ForEach(player.history.prefix(5), id: \.identityKey) { song in
                        SongCell(song: song, suppressNativeCleanRowGlass: isNativeClean) {
                            playFromHistory(song)
                        }
                        Divider().overlay(Color.beansComment.opacity(0.15))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background {
                                        BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .beansCardShadow(radius: 8, y: 3)
            }
        }
    }

    /// 平台选择（网易云 / QQ音乐，样式与主页一致）
    private var providerPicker: some View {
        HStack(spacing: 4) {
            ForEach(libraryProviders) { p in
                Button {
                    BeansHaptics.tap()
                    if source != p { source = p }
                } label: {
                    HStack(spacing: 6) {
                        if let brandImageName = p.brandImageName {
                            Image(brandImageName)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 16, height: 16)
                        } else {
                            Image(systemName: p.icon)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(LocalizedStringKey(p.rawValue))
                            .font(BeansFont.appFont(13, .semibold))
                    }
                    .foregroundStyle(source == p ? Color.white : Color.beansComment)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background {
                        if source == p {
                            Capsule().fill(p.tint)
                        } else {
                            Capsule().fill(.clear)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
                .background { BeansSurface(shape: Capsule()) }
                .clipShape(Capsule())
        .beansCardShadow(radius: isNativeClean ? 1 : 6, y: isNativeClean ? 0.5 : 2)
    }

    /// 网络歌单主页的「同步歌单」：把已登录平台的云端歌单强制重新拉一遍，边拉边报进度
    private func syncAllCloudPlaylists() async {
        guard !cloudSyncRunning else { return }
        cloudSyncRunning = true
        cloudSyncMessage = nil
        let neteaseOn = auth.isLoggedIn
        let qqOn = qqAuth.isLoggedIn
        let kugouOn = kugouAuth.isLoggedIn
        let total = [neteaseOn, qqOn, kugouOn].filter { $0 }.count
        guard total > 0 else {
            cloudSyncRunning = false
            cloudSyncMessage = "还没登录任何平台，先去「账号登录」登一个再同步"
            return
        }
        var step = 0
        var summary: [String] = []
        var failures: [String] = []

        if neteaseOn {
            step += 1
            cloudSyncStatus = "同步网易云 \(step)/\(total)"
            let before = auth.playlists.count
            await auth.loadLibrary(force: true)
            let after = auth.playlists.count
            if after == 0 {
                failures.append("网易云（没拿到歌单）")
            } else {
                summary.append("网易云 \(after) 个" + (after != before ? "（更新）" : ""))
            }
        }
        if qqOn {
            step += 1
            cloudSyncStatus = "同步 QQ \(step)/\(total)"
            await loadQQPlaylists(force: true)
            if qqPlaylists.isEmpty {
                failures.append("QQ（没拿到歌单）")
            } else {
                summary.append("QQ \(qqPlaylists.count) 个")
            }
        }
        if kugouOn {
            step += 1
            cloudSyncStatus = "同步酷狗 \(step)/\(total)"
            await loadKugouPlaylists(force: true)
            if kugouPlaylists.isEmpty {
                failures.append("酷狗（没拿到歌单）")
            } else {
                summary.append("酷狗 \(kugouPlaylists.count) 个")
            }
        }

        cloudSyncRunning = false
        cloudSyncStatus = nil
        if failures.isEmpty {
            cloudSyncMessage = "同步完成：" + summary.joined(separator: "、")
        } else if summary.isEmpty {
            cloudSyncMessage = "同步失败：" + failures.joined(separator: "、") + "，检查一下网络或登录状态"
        } else {
            cloudSyncMessage = "部分完成：" + summary.joined(separator: "、") + "；没拿到：" + failures.joined(separator: "、")
        }
        ToastCenter.shared.show(cloudSyncMessage ?? "同步结束")
    }

    private func refreshCurrentSource(force: Bool) async {
        switch source {
        case .netease:
            await auth.loadLibrary(force: force)
        case .qq:
            await loadQQPlaylists(force: force)
        case .kugou:
            await loadKugouPlaylists(force: force)
        case .qishui, .bilibili:
            break
        }
    }

    /// QQ 模式整体内容：用户歌单（创建 + 收藏同步）
    private var qqSection: some View {
        VStack(alignment: .leading, spacing: 24) {
            qqPlaylistsSection
        }
    }

    /// 酷狗模式整体内容：只保留同步歌单
    private var kugouSection: some View {
        VStack(alignment: .leading, spacing: 24) {
            kugouPlaylistsSection
        }
    }

    private var qqPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "我的 QQ 歌单", trailing: qqAuth.isLoggedIn ? (qqPlaylists.isEmpty ? "新建" : "新建 · \(qqPlaylists.count) 个") : nil) {
                if qqAuth.isLoggedIn {
                    BeansHaptics.tap()
                    newPlaylistName = ""
                    showCreatePlaylist = true
                }
            }
            if !qqAuth.isLoggedIn {
                EmptyStateView(icon: "music.note.list", text: "登录 QQ 音乐后即可查看你的歌单")
            } else if qqLoading {
                LoadingStateView()
            } else if qqPlaylists.isEmpty {
                EmptyStateView(icon: "music.note.list", text: "暂无 QQ 歌单")
            } else {
                VStack(spacing: 0) {
                    ForEach(orderedQQPlaylists) { playlist in
                        Button {
                            openRoute(LibraryRoute.playlist(playlist))
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(url: playlist.coverURL, size: 56, cornerRadius: 12)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name)
                                        .font(BeansFont.appFont(15, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Text(beansSongCountText(playlist.trackCount))
                                        .font(BeansFont.appFont(12))
                                        .foregroundStyle(Color.beansComment)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.beansComment.opacity(0.6))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                BeansHaptics.tap()
                                requestDelete(playlist)
                            } label: {
                                Label("删除歌单", systemImage: "trash")
                            }
                        }
                        Divider().overlay(Color.beansComment.opacity(0.12))
                    }
                }
                .padding(.vertical, 6)
                .background {
                                        BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .beansCardShadow(radius: 8, y: 3)
            }
        }
    }

    enum LibraryFolder {
        case cloud
        case local
    }

    /// 歌单页顶部：听歌时长 + 关注的歌手（原来在设置页底部）
    private var libraryStatsCard: some View {
        HStack(spacing: 0) {
            libraryStat(
                title: "听歌时长",
                value: player.formattedListeningDuration,
                icon: "clock"
            )

            Rectangle()
                .fill(Color.beansLabel.opacity(0.10))
                .frame(width: 1, height: 30)
                .padding(.horizontal, 12)

            Button {
                BeansHaptics.tap()
                showFollowedArtists = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("关注歌手")
                            .font(BeansFont.appFont(11, .medium))
                            .foregroundStyle(Color.beansSecondary)
                        HStack(spacing: 3) {
                            Text(followedStore.artists.isEmpty ? "—" : "\(followedStore.artists.count) 位")
                                .font(BeansFont.appFont(15, .semibold))
                                .foregroundStyle(Color.beansLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                            if !followedStore.artists.isEmpty {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Color.beansComment)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.97))
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    private func libraryStat(title: String, value: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(BeansFont.appFont(11, .medium))
                    .foregroundStyle(Color.beansSecondary)
                Text(value)
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var libraryFolderCards: some View {
        VStack(spacing: 14) {
            libraryFolderCard(
                .cloud,
                icon: "cloud",
                title: "网络歌单",
                subtitle: "各平台云端歌单 · 导入别人的歌单"
            )
            libraryFolderCard(
                .local,
                icon: "internaldrive",
                title: "本地歌单",
                subtitle: "本机歌单总目录 · 新建 / 播放 / 下载 / 排序"
            )
            recentPlayedDisclosure
        }
        .padding(.top, 4)
    }

    /// 最近播放：默认收起，想看再点开
    private var recentPlayedDisclosure: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                BeansHaptics.tap()
                withAnimation(.easeInOut(duration: 0.2)) { showRecentPlayed.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                    Text("最近播放")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Spacer(minLength: 8)
                    Image(systemName: showRecentPlayed ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.7))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showRecentPlayed {
                historySection
                    .padding(.horizontal, 4)
            }

            Divider()
                .opacity(0.35)
                .padding(.horizontal, 16)

            // 听歌排行：次数多的在前，同歌名同歌手不分平台合并算一首
            Button {
                BeansHaptics.tap()
                withAnimation(.easeInOut(duration: 0.2)) { showPlayRank.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                    Text("听歌排行")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Spacer(minLength: 8)
                    Image(systemName: showPlayRank ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.7))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showPlayRank {
                playRankSection
                    .padding(.horizontal, 4)
                    .padding(.bottom, 12)
            }
        }
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .beansCardShadow(radius: 8, y: 3)
    }

    /// 排行的时间窗：nil = 全部记录
    @State private var rankWindowDays: Int? = nil

    /// 听歌排行内容：时间窗 + 名次 + 歌名/歌手 + 次数，点一下直接播
    @ViewBuilder
    private var playRankSection: some View {
        let entries = player.playRankList(windowDays: rankWindowDays)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                rankChip("全部", value: nil)
                rankChip("近 30 天", value: 30)
                rankChip("近 7 天", value: 7)
                Spacer(minLength: 0)
                Text("共 \(entries.count) 首")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 6)

            if entries.isEmpty {
                Text("这段时间还没统计到。同一首歌连续听满 1 分钟才算一次，本地和网络里的同一首会合并算。")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                ForEach(Array(entries.prefix(20).enumerated()), id: \.offset) { index, entry in
                    playRankRow(entry, index: index, total: min(entries.count, 20))
                }
            }
        }
    }

    private func rankChip(_ title: String, value: Int?) -> some View {
        let selected = rankWindowDays == value
        return Button {
            BeansHaptics.tap()
            rankWindowDays = value
        } label: {
            Text(title)
                .font(BeansFont.appFont(11, .semibold))
                .foregroundStyle(selected ? Color.white : Color.beansComment)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    Capsule().fill(selected ? Color.beansAmber : Color.beansComment.opacity(0.12))
                }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func playRankRow(_ entry: PlayerManager.PlayRankEntry, index: Int, total: Int) -> some View {
        Button {
            guard let song = entry.sampleSong else {
                ToastCenter.shared.show("这首歌没留下可播的记录，去搜索页找一下吧")
                return
            }
            player.play(songs: [song], startAt: 0)
        } label: {
            HStack(spacing: 12) {
                Text("\(index + 1)")
                    .font(BeansFont.appFont(12, .semibold, .monospaced))
                    .foregroundStyle(index < 3 ? Color.beansAmber : Color.beansComment)
                    .frame(width: 22, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(BeansFont.appFont(14, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(entry.artist.isEmpty ? "未知歌手" : entry.artist)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("\(entry.count) 次")
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                if let song = entry.sampleSong { player.playNext(song) }
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                if let song = entry.sampleSong { player.play(songs: [song], startAt: 0) }
            } label: {
                Label("立即播放", systemImage: "play.fill")
            }
        }
        .overlay(alignment: .bottom) {
            if index != total - 1 {
                Divider().opacity(0.3).padding(.leading, 46)
            }
        }
    }

    private func libraryFolderCard(_ folder: LibraryFolder, icon: String, title: String, subtitle: String) -> some View {
        Button {
            BeansHaptics.select()
            withAnimation(.easeInOut(duration: 0.2)) { libraryFolder = folder }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.beansAmber.opacity(0.16))
                        .frame(width: 54, height: 54)
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(title))
                        .font(BeansFont.appFont(17, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Text(LocalizedStringKey(subtitle))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .beansCardShadow(radius: 8, y: 3)
        }
        .buttonStyle(.plain)
    }

    private func libraryFolderHeader(_ folder: LibraryFolder) -> some View {
        HStack(spacing: 10) {
            Button {
                BeansHaptics.tap()
                withAnimation(.easeInOut(duration: 0.2)) { libraryFolder = nil }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .bold))
                    Text("返回")
                        .font(BeansFont.appFont(14, .semibold))
                }
                .foregroundStyle(Color.beansAmber)
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background { BeansSurface(shape: Capsule()) }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Text(folder == .cloud ? "网络歌单" : "本地歌单")
                .font(BeansFont.appFont(16, .bold))
                .foregroundStyle(Color.beansLabel)

            Spacer(minLength: 0)

            // 与返回按钮等宽的占位，让标题居中
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .bold))
                Text("返回")
                    .font(BeansFont.appFont(14, .semibold))
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .opacity(0)
        }
    }

    @ViewBuilder
    private var cloudFolderContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                GlassButton(title: "导入歌单", systemName: "doc.on.clipboard") {
                    showImportPlaylistSheet = true
                }
                Spacer(minLength: 8)
                Button {
                    BeansHaptics.tap()
                    Task { await syncAllCloudPlaylists() }
                } label: {
                    HStack(spacing: 6) {
                        if cloudSyncRunning {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(cloudSyncRunning ? (cloudSyncStatus ?? "正在同步…") : "同步歌单")
                            .font(BeansFont.appFont(14, .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background { BeansSurface(shape: Capsule()) }
                }
                .buttonStyle(.plain)
                .disabled(cloudSyncRunning)
            }
            if let message = cloudSyncMessage, !cloudSyncRunning {
                Text(message)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            cloudGroup(
                title: "网易云云端歌单",
                count: auth.playlists.count,
                expanded: $showNeteaseCloud,
                visible: auth.isLoggedIn || !auth.playlists.isEmpty
            ) {
                playlistsSection
            }
            cloudGroup(
                title: "QQ 云端歌单",
                count: qqPlaylists.count,
                expanded: $showQQCloud,
                visible: qqAuth.isLoggedIn || !qqPlaylists.isEmpty
            ) {
                qqSection
            }
            cloudGroup(
                title: "酷狗云端歌单",
                count: kugouPlaylists.count,
                expanded: $showKugouCloud,
                visible: kugouAuth.isLoggedIn || !kugouPlaylists.isEmpty
            ) {
                kugouPlaylistsSection
            }
            if !auth.isLoggedIn, !qqAuth.isLoggedIn, !kugouAuth.isLoggedIn,
               auth.playlists.isEmpty, qqPlaylists.isEmpty, kugouPlaylists.isEmpty {
                EmptyStateView(icon: "music.note.list", text: "点上面的「导入歌单」贴链接，就能把网易云 / QQ / 酷狗的歌单搬过来")
            }
        }
    }

    @ViewBuilder
    private func cloudGroup<Content: View>(
        title: String,
        count: Int,
        expanded: Binding<Bool>,
        visible: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if visible {
            VStack(spacing: 12) {
                Button {
                    BeansHaptics.tap()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expanded.wrappedValue.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(BeansFont.appFont(16, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        Text("\(count) 个")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.beansComment)
                            .rotationEffect(.degrees(expanded.wrappedValue ? 180 : 0))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                if expanded.wrappedValue {
                    content()
                        .environment(\.beansHideSectionHeader, true)
                }
            }
        }
    }

    private var kugouPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "我的酷狗歌单", trailing: kugouAuth.isLoggedIn ? "\(kugouPlaylists.count) 个" : nil)
            if !kugouAuth.isLoggedIn {
                EmptyStateView(icon: "music.note.list", text: "登录酷狗音乐后即可同步云端歌单")
            } else if kugouLoading {
                LoadingStateView()
            } else if kugouPlaylists.isEmpty {
                EmptyStateView(icon: "music.note.list", text: "暂未同步到酷狗歌单，请稍后重试")
            } else {
                VStack(spacing: 0) {
                    ForEach(orderedKugouPlaylists) { playlist in
                        Button {
                            openRoute(LibraryRoute.playlist(playlist))
                        } label: {
                            HStack(spacing: 12) {
                                CoverImage(url: playlist.coverURL, size: 56, cornerRadius: 12)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name)
                                        .font(BeansFont.appFont(15, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Text(beansSongCountText(playlist.trackCount))
                                        .font(BeansFont.appFont(12))
                                        .foregroundStyle(Color.beansComment)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.beansComment.opacity(0.6))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(Color.beansComment.opacity(0.12))
                    }
                }
                .padding(.vertical, 6)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .beansCardShadow(radius: 8, y: 3)
            }
        }
    }

    // MARK: - 歌单新建 / 删除

    private func loadQQPlaylists(force: Bool = false) async {
        guard qqAuth.isLoggedIn else {
            qqPlaylists = []
            qqLoading = false
            return
        }
        let cache = SyncedPlaylistCache.shared
        if qqPlaylists.isEmpty,
           let cached = cache.cachedPlaylists(source: .qq, accountID: qqCacheAccountID) {
            qqPlaylists = cached.playlists
            qqSavedAt = cached.savedAt
        }
        // 持久化缓存仍新鲜时直接展示；手动刷新会跳过缓存。
        if !force, !qqPlaylists.isEmpty, Date().timeIntervalSince(qqSavedAt) < cache.playlistTTL { return }
        qqLoading = qqPlaylists.isEmpty
        let list = (try? await QQMusicAPI.shared.userPlaylists(uin: qqAuth.uin)) ?? []
        if !list.isEmpty {
            qqPlaylists = list
            cache.savePlaylists(list, source: .qq, accountID: qqCacheAccountID)
        }
        await favorites.syncQQFromCloud()
        if !list.isEmpty { qqSavedAt = Date() }
        qqLoading = false
        // 封面兜底：歌单封面缺失时默认取第一首歌曲封面（列表先展示，封面后台补齐）
        if !list.isEmpty { await fillQQPlaylistCovers(list) }
        if !qqPlaylists.isEmpty {
            cache.savePlaylists(qqPlaylists, source: .qq, accountID: qqCacheAccountID)
        }
    }

    private func loadKugouPlaylists(force: Bool = false) async {
        guard kugouAuth.isLoggedIn else {
            kugouPlaylists = []
            kugouLoading = false
            return
        }
        let cache = SyncedPlaylistCache.shared
        if kugouPlaylists.isEmpty,
           let cached = cache.cachedPlaylists(source: .kugou, accountID: kugouCacheAccountID) {
            kugouPlaylists = cached.playlists
            kugouSavedAt = cached.savedAt
        }
        if !force, !kugouPlaylists.isEmpty, Date().timeIntervalSince(kugouSavedAt) < cache.playlistTTL { return }
        kugouLoading = kugouPlaylists.isEmpty
        do {
            let list = try await KugouMusicAPI.shared.userPlaylists()
            if !list.isEmpty {
                kugouPlaylists = list
                kugouSavedAt = Date()
                cache.savePlaylists(list, source: .kugou, accountID: kugouCacheAccountID)
            }
        } catch {
            BeansLogger.shared.log("酷狗歌单同步失败：\(error.localizedDescription)", level: .error)
            if kugouPlaylists.isEmpty { kugouPlaylists = [] }
        }
        kugouLoading = false
    }

    private func fillQQPlaylistCovers(_ list: [Playlist]) async {
        let missing = list.filter { $0.coverURL == nil }
        guard !missing.isEmpty else { return }
        var covers: [Int: URL] = [:]
        await withTaskGroup(of: (Int, URL?).self) { group in
            for playlist in missing {
                group.addTask {
                    let cover = try? await QQMusicAPI.shared.firstSongCover(listID: playlist.id)
                    return (playlist.id, cover)
                }
            }
            for await (id, url) in group {
                if let url { covers[id] = url }
            }
        }
        for i in qqPlaylists.indices where qqPlaylists[i].coverURL == nil {
            if let url = covers[qqPlaylists[i].id] { qqPlaylists[i].coverURL = url }
        }
    }

    private func createPlaylist() {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            ToastCenter.shared.show("请输入歌单名称")
            return
        }
        switch source {
        case .netease:
            guard auth.isLoggedIn else {
                ToastCenter.shared.show("请先登录后再创建歌单")
                return
            }
            Task {
                do {
                    _ = try await NetEaseAPI.shared.createPlaylist(name: name)
                    ToastCenter.shared.show("歌单「\(name)」已创建")
                    newPlaylistName = ""
                    await auth.loadLibrary()
                } catch {
                    ToastCenter.shared.show("创建失败：\(error.localizedDescription)")
                }
            }
        case .qq:
            guard qqAuth.isLoggedIn else {
                ToastCenter.shared.show("请先登录 QQ 音乐后再创建歌单")
                return
            }
            Task {
                do {
                    let ok = try await QQMusicAPI.shared.createPlaylist(name: name)
                    if ok {
                        ToastCenter.shared.show("歌单「\(name)」已创建")
                        newPlaylistName = ""
                        await loadQQPlaylists(force: true)
                    } else {
                        ToastCenter.shared.show("创建失败，请确认已登录 QQ 音乐")
                    }
                } catch {
                    ToastCenter.shared.show("创建失败：\(error.localizedDescription)")
                }
            }
        case .kugou:
            ToastCenter.shared.show("酷狗歌单暂不支持新建")
        case .qishui:
            ToastCenter.shared.show("汽水音乐歌单创建暂未开放")
        case .bilibili:
            ToastCenter.shared.show("哔哩哔哩收藏夹暂不支持在 Beans 内创建")
        }
    }

    private func requestDelete(_ playlist: Playlist) {
        pendingDelete = playlist
        showDeleteConfirm = true
    }

    private func confirmDeletePlaylist() {
        guard let playlist = pendingDelete else { return }
        switch source {
        case .netease:
            Task {
                do {
                    let ok = try await NetEaseAPI.shared.deletePlaylist(id: playlist.id)
                    if ok {
                        ToastCenter.shared.show("已删除歌单「\(playlist.name)」")
                        await auth.loadLibrary()
                    } else {
                        ToastCenter.shared.show("删除失败，请稍后再试")
                    }
                } catch {
                    ToastCenter.shared.show("删除失败：\(error.localizedDescription)")
                }
            }
        case .qq:
            Task {
                do {
                    let ok = try await QQMusicAPI.shared.deletePlaylist(dirid: playlist.id)
                    if ok {
                        ToastCenter.shared.show("已删除歌单「\(playlist.name)」")
                        await loadQQPlaylists(force: true)
                    } else {
                        ToastCenter.shared.show("删除失败，请确认已登录 QQ 音乐")
                    }
                } catch {
                    ToastCenter.shared.show("删除失败：\(error.localizedDescription)")
                }
            }
        case .kugou:
            ToastCenter.shared.show("酷狗歌单暂不支持删除")
        case .qishui:
            ToastCenter.shared.show("汽水音乐歌单删除暂未开放")
        case .bilibili:
            ToastCenter.shared.show("哔哩哔哩收藏夹暂不支持在 Beans 内删除")
        }
    }

    private func playFromHistory(_ song: Song) {
        if let index = player.history.firstIndex(of: song) {
            player.play(songs: player.history, startAt: index)
        }
    }
}


