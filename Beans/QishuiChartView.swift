import SwiftUI

// MARK: - 汽水热歌榜（独立一页）
//
// 一页就一个榜：汽水热歌榜 50 首。行里只显示名次、歌名、歌手，
// 不标这首歌来自哪个平台——点歌的时候后台按账号权益挑平台取链。
// 四个平台都没有的（汽水独家 / 用户上传），行置灰，点了给一句提示。

struct QishuiChartView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    private var player: PlayerManager? { PlayerManager.shared }

    @ObservedObject private var store = QishuiChartStore.shared

    @State private var showPlayer = false

    private var playableCount: Int {
        store.tracks.filter { $0.canPlay }.count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                content
            }
            .navigationTitle("汽水热歌榜")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { miniBar }
        }
        .task {
            await store.loadIfNeeded()
            // 云盘索引在后台慢慢读：读完了，四大平台都没有的歌才能靠它兜底
            Task { await CloudDiskIndexStore.shared.refreshIfNeeded() }
        }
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
        if store.isLoading && store.tracks.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在读榜单…")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.tracks.isEmpty && !store.errorText.isEmpty {
            emptyState(icon: "exclamationmark.icloud",
                       title: "榜单没读出来",
                       message: store.errorText)
        } else if store.tracks.isEmpty && store.didLoad {
            emptyState(icon: "flame",
                       title: "这个榜今天是空的",
                       message: "稍后再进来看看。")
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
                ForEach(Array(store.tracks.enumerated()), id: \.element.id) { index, track in
                    row(track, index: index)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await store.reload() }
    }

    // MARK: - 榜头

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                cover
                VStack(alignment: .leading, spacing: 6) {
                    Text("汽水热歌榜")
                        .font(BeansFont.appFont(20, .bold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Image("BrandQishui")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 15, height: 15)
                        Text("汽水音乐")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansComment)
                    }
                    Text("\(store.tracks.count) 首 · 每天更新")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer(minLength: 0)
            }

            Text("数据来源：汽水音乐热歌榜　排序方式：汽水站内热度　更新频率：每天")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            if playableCount > 0 {
                Button {
                    BeansHaptics.tap()
                    guard let first = store.tracks.firstIndex(where: { $0.canPlay }) else { return }
                    play(from: first)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text("播放全部（\(playableCount)）")
                            .font(BeansFont.appFont(15, .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        Color(red: 0.86, green: 0.20, blue: 0.22),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.35, green: 0.36, blue: 0.96), Color(red: 0.85, green: 0.24, blue: 0.55)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            VStack(spacing: 6) {
                Image("BrandQishui")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                Text("热歌榜")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 96, height: 96)
    }

    private func row(_ track: QishuiTrack, index: Int) -> some View {
        Button {
            BeansHaptics.tap()
            guard track.canPlay else {
                ToastCenter.shared.show("这首解析不出来，装个支持汽水的音源再试")
                return
            }
            play(from: index)
        } label: {
            HStack(spacing: 12) {
                Text("\(track.rank)")
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(rankColor(track.rank))
                    .frame(width: 26, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(BeansFont.appFont(15, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(track.artists.isEmpty ? " " : track.artists)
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
                Task { await store.reload() }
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

    // MARK: - 播放

    /// 点歌就在底部小窗播，不跳播放页；要看播放页点小窗自己进。
    /// 队列是这个榜里所有能播的歌，所以上下一首也是在榜里走。
    @MainActor
    private func play(from index: Int) {
        guard let player else { return }
        let current = store.tracks[index]
        var songs: [Song] = []
        var start = 0
        for track in store.tracks where track.canPlay {
            guard let song = track.asSong() else { continue }
            if track == current { start = songs.count }
            songs.append(song)
        }
        guard !songs.isEmpty else {
            ToastCenter.shared.show("这首解析不出来，装个支持汽水的音源再试")
            return
        }
        player.play(songs: songs, startAt: min(start, songs.count - 1), presentPlayer: false)
    }
}
