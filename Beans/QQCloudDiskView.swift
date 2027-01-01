import SwiftUI

// MARK: - QQ 音乐云盘（自己上传的歌）
//
// 和酷狗网盘一样的形态：一页列表，点一首只在底部小窗里播，点小窗才进播放页；
// 退出播放页还站在这页，不重新拉、不回到第一页。

/// 列表状态放在单例里，页面关了也不丢：再进来直接是上次的样子，
/// 不会又从第一页 50 首重新拉一遍。
@MainActor
final class QQCloudDiskStore: ObservableObject {
    static let shared = QQCloudDiskStore()

    @Published var songs: [QQCloudSong] = []
    @Published var page = 0
    @Published var hasMore = true
    @Published var didLoad = false
    @Published var errorText = ""
    @Published var isLoading = false
    @Published var isLoadingMore = false

    static let pageSize = 50

    private init() {}

    func loadIfNeeded() async {
        guard !didLoad else { return }
        await reload()
    }

    func reload() async {
        guard !isLoading else { return }
        isLoading = true
        errorText = ""
        defer { isLoading = false }
        do {
            let rows = try await QQMusicAPI.shared.cloudDiskSongs()
            songs = rows
            page = 1
            // 一次就要到底，不用翻页
            hasMore = false
            didLoad = true
        } catch {
            errorText = error.localizedDescription
            didLoad = true
        }
    }

    func loadNext() async {
        // 云盘一次拉完，这里留着给「加载更多」占位，不做请求
        hasMore = false
    }
}

struct QQCloudDiskView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    private var player: PlayerManager? { PlayerManager.shared }

    @ObservedObject private var store = QQCloudDiskStore.shared
    @ObservedObject private var downloadCenter = DownloadCenter.shared
    @ObservedObject private var qqAuth = QQMusicAuth.shared

    @State private var searchText = ""
    @State private var showPlayer = false

    private var filteredSongs: [QQCloudSong] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return store.songs }
        return store.songs.filter {
            $0.title.lowercased().contains(keyword) || $0.singers.lowercased().contains(keyword)
        }
    }

    /// 正在下载的云盘歌
    private var activeDownloads: [DownloadCenter.Item] {
        downloadCenter.tasks.filter { $0.status == .downloading || $0.status == .queued }
    }

    private var loggedIn: Bool { qqAuth.isLoggedIn }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                VStack(spacing: 0) {
                    searchBar
                    content
                }
            }
            .navigationTitle("QQ 音乐云盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { miniBar }
        }
        .task { await store.loadIfNeeded() }
        .fullScreenCover(isPresented: $showPlayer) {
            if let player {
                BeansNowPlayingPresentation(isPresented: $showPlayer, usesSystemInteractiveDismissal: false) {
                    PlayerView(isPresented: $showPlayer)
                        .environmentObject(favorites)
                        .environmentObject(player)
                        .environmentObject(player.clock)
                        .environmentObject(auth)
                        .environmentObject(theme)
                }
            }
        }
    }

    // MARK: - 搜索（放顶部，别沉到屏幕底下）

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.beansComment)
            TextField("搜云盘里的歌", text: $searchText)
                .textFieldStyle(.plain)
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansLabel)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansComment.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if !loggedIn {
            emptyState(icon: "person.crop.circle.badge.exclamationmark",
                       title: "还没登录 QQ 音乐",
                       message: "回上一页登录 QQ 音乐，登完这里就能看到自己上传到云盘的歌。")
        } else if store.isLoading && store.songs.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在读取云盘…")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.songs.isEmpty && !store.errorText.isEmpty {
            emptyState(icon: "exclamationmark.icloud",
                       title: "云盘没读出来",
                       message: store.errorText,
                       retry: true)
        } else if store.songs.isEmpty && store.didLoad {
            emptyState(icon: "icloud",
                       title: "云盘里还没有歌",
                       message: "在 QQ 音乐里把歌上传到云盘，这里就会出现。")
        } else {
            list
        }
    }

    private var list: some View {
        List {
            Section {
                ForEach(filteredSongs) { song in
                    row(song)
                }
                if store.hasMore && searchText.isEmpty {
                    HStack {
                        Spacer()
                        if store.isLoadingMore {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("加载更多…")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                        }
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .onAppear { Task { await store.loadNext() } }
                }
            } header: {
                HStack {
                    Text("云盘歌曲 \(store.songs.count) 首")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansComment)
                    Spacer()
                    if !store.songs.isEmpty {
                        Button("全部播放") {
                            BeansHaptics.tap()
                            guard let first = filteredSongs.firstIndex(where: { $0.canPlay }) else {
                                ToastCenter.shared.show("云盘里没有能直接播的歌")
                                return
                            }
                            play(from: first)
                        }
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansAmber)
                    }
                }
            } footer: {
                // 用法提示不铺在列表里了，看得懂的人嫌啰嗦，看不懂的也不看这行
                if !store.errorText.isEmpty {
                    Text(store.errorText)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await store.reload() }
    }

    private func row(_ song: QQCloudSong) -> some View {
        Button {
            BeansHaptics.tap()
            guard song.canPlay else {
                ToastCenter.shared.show("这首是云盘原文件，QQ 不给直链，暂时播不了")
                return
            }
            guard let index = filteredSongs.firstIndex(of: song) else { return }
            play(from: index)
        } label: {
            HStack(spacing: 12) {
                cover(song)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(song.canPlay ? Color.beansLabel : Color.beansComment)
                        .lineLimit(1)
                    Text(subtitle(song))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(song.durationText)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if DownloadEntranceGate.enabled(.cloudDisk) {
                if song.canPlay {
                    Button {
                        download(song)
                    } label: {
                        Label("下载", systemImage: "arrow.down.circle")
                    }
                }
            }
            Button {
                BeansHaptics.tap()
                guard let index = filteredSongs.firstIndex(of: song) else { return }
                play(from: index)
            } label: {
                Label("播放", systemImage: "play.fill")
            }
        }
    }

    private func cover(_ song: QQCloudSong) -> some View {
        Group {
            if let url = song.coverURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        placeholderCover
                    }
                }
            } else {
                placeholderCover
            }
        }
        .frame(width: 46, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var placeholderCover: some View {
        ZStack {
            Color.beansCard
            Image(systemName: "music.note")
                .font(.system(size: 16, weight: .light))
                .foregroundStyle(Color.beansComment)
        }
    }

    private func subtitle(_ song: QQCloudSong) -> String {
        var parts: [String] = []
        if !song.singers.isEmpty { parts.append(song.singers) }
        if !song.album.isEmpty { parts.append(song.album) }
        let size = song.sizeText
        if !size.isEmpty { parts.append(size) }
        return parts.joined(separator: " · ")
    }

    // MARK: - 底部迷你条 + 下载进度

    @ViewBuilder
    private var miniBar: some View {
        VStack(spacing: 6) {
            if !activeDownloads.isEmpty {
                downloadProgressBar
            }
            if let player, player.currentSong != nil {
                MiniPlayerView(showPlayer: $showPlayer, presentation: .dock)
                    .environmentObject(player)
                    .environmentObject(player.clock)
                    .padding(.horizontal, 8)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
        // 整条铺实底，别让下面的歌名从小窗里透上来
        .background(Color.beansBackground)
    }

    private var downloadProgressBar: some View {
        let current = activeDownloads.first
        let fraction = current?.progress ?? 0
        return HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.beansAmber)
            VStack(alignment: .leading, spacing: 3) {
                Text(activeDownloads.count > 1
                     ? "正在下载 \(activeDownloads.count) 个 · \(current?.title ?? "")"
                     : "正在下载 \(current?.title ?? "")")
                    .font(BeansFont.appFont(11, .medium))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                ProgressView(value: min(max(fraction, 0), 1))
                    .tint(Color.beansAmber)
            }
            Text("\(Int((min(max(fraction, 0), 1)) * 100))%")
                .font(BeansFont.appFont(11, .semibold))
                .foregroundStyle(Color.beansAmber)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(.horizontal, 8)
    }

    // MARK: - 空态

    private func emptyState(icon: String, title: String, message: String, retry: Bool = false) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Color.beansComment)
            Text(title)
                .font(BeansFont.appFont(15, .semibold))
                .foregroundStyle(Color.beansLabel)
            Text(message)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            if retry {
                GlassButton(title: "重试", systemName: "arrow.clockwise", prominent: true) {
                    Task { await store.reload() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 行为

    private func play(from index: Int) {
        let queue = filteredSongs.filter { $0.canPlay }
        let current = filteredSongs[index]
        guard let start = queue.firstIndex(of: current), let player else { return }
        let songs = queue.map { $0.asSong() }
        // 只在底部小窗里播，不跳到播放页；要看播放页点小窗自己进
        player.play(songs: songs, startAt: start, presentPlayer: false)
    }

    private func download(_ song: QQCloudSong) {
        BeansHaptics.tap()
        guard LicenseGate.allowDownload() else { return }
        DownloadCenter.shared.enqueue(song: song.asSong(), quality: ThirdPartyAudioQuality.current)
    }
}
