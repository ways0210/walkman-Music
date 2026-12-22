import SwiftUI

struct HistoryView: View {
    /// 只认「当前哪首 / 在不在播」，列表不跟着播放进度重绘
    @ObservedObject private var nowPlaying = NowPlayingFlag.shared

    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @State private var currentSongOnScreen = true

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                if player.history.isEmpty {
                    EmptyStateView(icon: "clock.arrow.circlepath", text: "暂无播放历史")
                } else {
                    ScrollViewReader { proxy in
                        List {
                            ForEach(Array(player.history.enumerated()), id: \.element.identityKey) { index, song in
                                SongCell(song: song) { open(song, index: index) }
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .id(song.identityKey)
                                    .background(
                                        Group {
                                            if nowPlaying.key == song.identityKey {
                                                Color.clear
                                                    .onAppear { currentSongOnScreen = true }
                                                    .onDisappear { currentSongOnScreen = false }
                                            }
                                        }
                                    )
                            }
                            .onDelete { offsets in
                                player.removeHistory(at: offsets)
                            }
                        }
                        .beansScrollContentBackgroundHidden()
                        .listStyle(.plain)
                        .overlay(alignment: .bottomTrailing) {
                            SongLocatorButton(
                                shows: nowPlaying.key != nil && !currentSongOnScreen
                            ) {
                                guard let key = nowPlaying.key,
                                      player.history.contains(where: { $0.identityKey == key }) else { return }
                                withAnimation(.easeInOut(duration: 0.28)) {
                                    proxy.scrollTo(key, anchor: .center)
                                }
                            }
                            .padding(.trailing, 18)
                            .padding(.bottom, 110)
                        }
                    }
                }
            }
            .navigationTitle("最近播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !player.history.isEmpty {
                        Button("清空") {
                            player.clearHistory()
                        }
                    }
                }
            }
        }
        .background {
            HighRefreshConfigurator()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
    }

    private func open(_ song: Song, index: Int) {
        player.play(songs: player.history, startAt: index)
    }
}

