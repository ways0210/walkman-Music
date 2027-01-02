import SwiftUI

// MARK: - 热歌榜（独立一页）
//
// 这条原来叫「汽水热歌榜」，数据来自第三方站点的公开 JSON。
// 那个站点（xingyuan.beer）现在已经下线，charts.json 直接 404，整站只剩一个欢迎页，
// 所以改成拉 QQ 音乐的热歌榜——就是平时说的抖音热歌榜，还是 50 首、还是首页这一条。
// 好处是接口稳定、每首歌直接带平台 ID，不用再逐首去详情页抠。

struct HotChartView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    private var player: PlayerManager? { PlayerManager.shared }

    @State private var songs: [Song] = []
    @State private var isLoading = false
    @State private var errorText = ""
    @State private var didLoad = false
    @State private var showPlayer = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                content
            }
            .navigationTitle("热歌榜")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { miniBar }
        }
        .task { await loadIfNeeded() }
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

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if isLoading && songs.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在读榜单…")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if songs.isEmpty && !errorText.isEmpty {
            emptyState(icon: "exclamationmark.icloud", title: "榜单没读出来", message: errorText)
        } else if songs.isEmpty && didLoad {
            emptyState(icon: "flame", title: "这个榜今天是空的", message: "稍后再进来看看。")
        } else {
            list
        }
    }

    private var list: some View {
        List {
            Section {
                header
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }
            Section {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    row(song, index: index)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await reload() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "flame.fill")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.35, green: 0.36, blue: 0.96),
                                 Color(red: 0.85, green: 0.24, blue: 0.55)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 4) {
                Text("热歌榜")
                    .font(BeansFont.appFont(18, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Text("每天更新 · 共 \(songs.count) 首")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func row(_ song: Song, index: Int) -> some View {
        Button {
            BeansHaptics.tap()
            play(from: index)
        } label: {
            HStack(spacing: 12) {
                Text("\(index + 1)")
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(rankColor(index + 1))
                    .frame(width: 26, alignment: .leading)
                CoverImage(url: song.coverURL, size: 42, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(song.artists.isEmpty ? " " : song.artists)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
    }

    private func rankColor(_ rank: Int) -> Color {
        switch rank {
        case 1, 2, 3:
            return Color(red: 0.90, green: 0.22, blue: 0.24)
        default:
            return Color.beansComment
        }
    }

    private func emptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Color.beansComment)
            Text(title)
                .font(BeansFont.appFont(15, .semibold))
                .foregroundStyle(Color.beansLabel)
            Text(message)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("重试") {
                BeansHaptics.tap()
                Task { await reload() }
            }
            .font(BeansFont.appFont(13, .semibold))
            .foregroundStyle(Color.beansAmber)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniBar: some View {
        VStack(spacing: 0) {
            if let player, player.currentSong != nil {
                MiniPlayerView(showPlayer: $showPlayer, presentation: .dock)
                    .environmentObject(player)
                    .environmentObject(player.clock)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
            }
        }
        .background(Color.beansBackground)
    }

    // MARK: - 数据

    @MainActor
    private func loadIfNeeded() async {
        guard !didLoad, !isLoading else { return }
        await reload()
    }

    @MainActor
    private func reload() async {
        guard !isLoading else { return }
        isLoading = true
        errorText = ""
        do {
            let list = try await QQMusicAPI.shared.topListSongs(topid: 26, limit: 50)
            songs = list
        } catch {
            errorText = error.localizedDescription
        }
        didLoad = true
        isLoading = false
    }

    // MARK: - 播放

    /// 点歌就在底部小窗播，队列就是这 50 首，上下一首也在榜里走。
    @MainActor
    private func play(from index: Int) {
        guard let player, !songs.isEmpty else { return }
        player.play(songs: songs, startAt: min(index, songs.count - 1), presentPlayer: false)
    }
}
