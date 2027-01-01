import SwiftUI

// MARK: - 网易云音乐云盘（自己上传的歌）
//
// 和酷狗网盘一样的形态：一页列表，点一首只在底部小窗里播，点小窗才进播放页；
// 退出播放页还站在这页，不重新拉、不回到第一页。

/// 列表状态放在单例里，页面关了也不丢：再进来直接是上次的样子，
/// 不会又从第一页 50 首重新拉一遍。
@MainActor
final class NeteaseCloudDiskStore: ObservableObject {
    static let shared = NeteaseCloudDiskStore()

    @Published var songs: [NeteaseCloudSong] = []
    @Published var page = 0
    @Published var hasMore = true
    @Published var didLoad = false
    @Published var errorText = ""
    @Published var isLoading = false
    @Published var isLoadingMore = false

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
            let rows = try await NeteaseCloudDiskService.page(1)
            songs = rows
            page = 1
            hasMore = rows.count >= NeteaseCloudDiskService.maxPageSize
            didLoad = true
        } catch {
            errorText = error.localizedDescription
            didLoad = true
        }
    }

    func loadNext() async {
        guard hasMore, !isLoading, !isLoadingMore, didLoad else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = page + 1
            let rows = try await NeteaseCloudDiskService.page(next)
            let known = Set(songs.map(\.songId))
            songs.append(contentsOf: rows.filter { !known.contains($0.songId) })
            page = next
            hasMore = rows.count >= NeteaseCloudDiskService.maxPageSize
        } catch {
            hasMore = false
            errorText = error.localizedDescription
        }
    }
}

struct NeteaseCloudDiskView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    private var player: PlayerManager? { PlayerManager.shared }

    @ObservedObject private var store = NeteaseCloudDiskStore.shared
    @ObservedObject private var downloadCenter = DownloadCenter.shared

    @State private var searchText = ""
    @State private var showPlayer = false

    private var filteredSongs: [NeteaseCloudSong] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return store.songs }
        return store.songs.filter {
            $0.title.lowercased().contains(keyword) || $0.artists.lowercased().contains(keyword)
        }
    }

    /// 正在下载的云盘歌
    private var activeDownloads: [DownloadCenter.Item] {
        downloadCenter.tasks.filter { $0.status == .downloading || $0.status == .queued }
    }

    private var loggedIn: Bool { auth.isLoggedIn }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                VStack(spacing: 0) {
                    searchBar
                    content
                }
            }
            .navigationTitle("网易云音乐云盘")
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
                       title: "还没登录网易云",
                       message: "回上一页登录网易云，登完这里就能看到自己上传到云盘的歌。")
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
                       message: "在网易云里把歌上传到「我的音乐云盘」，这里就会出现。")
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
                            play(from: 0)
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

    private func row(_ song: NeteaseCloudSong) -> some View {
        Button {
            BeansHaptics.tap()
            guard let index = filteredSongs.firstIndex(of: song) else { return }
            play(from: index)
        } label: {
            HStack(spacing: 12) {
                cover(song)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansLabel)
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
                Button {
                    download(song)
                } label: {
                    Label("下载", systemImage: "arrow.down.circle")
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

    private func cover(_ song: NeteaseCloudSong) -> some View {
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

    private func subtitle(_ song: NeteaseCloudSong) -> String {
        var parts: [String] = []
        if !song.artists.isEmpty { parts.append(song.artists) }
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
        let queue = filteredSongs
        guard queue.indices.contains(index), let player else { return }
        let current = queue[index]
        let songs = queue.compactMap { $0.asSong() }
        guard let start = songs.firstIndex(where: { $0.id == current.songId }) else { return }
        // 只在底部小窗里播，不跳到播放页；要看播放页点小窗自己进
        player.play(songs: songs, startAt: start, presentPlayer: false)
    }

    private func download(_ song: NeteaseCloudSong) {
        BeansHaptics.tap()
        guard LicenseGate.allowDownload() else { return }
        guard let target = song.asSong() else { return }
        DownloadCenter.shared.enqueue(song: target, quality: ThirdPartyAudioQuality.current)
    }
}
