import SwiftUI

struct HistoryView: View {
    /// 只认「当前哪首 / 在不在播」，列表不跟着播放进度重绘
    @ObservedObject private var nowPlaying = NowPlayingFlag.shared

    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @State private var currentSongOnScreen = true
    /// 「听歌排行」默认折叠
    @State private var rankExpanded = false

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
                            Section {
                                rankSection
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

    // MARK: - 听歌排行

    @ViewBuilder
    private var rankSection: some View {
        let entries = player.playRankList
        Button {
            BeansHaptics.select()
            withAnimation(.easeInOut(duration: 0.22)) { rankExpanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.fill")
                    .foregroundStyle(Color.beansAmber)
                Text("听歌排行")
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                if !entries.isEmpty {
                    Text("\(entries.count) 首")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Image(systemName: rankExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)

        if rankExpanded {
            if entries.isEmpty {
                Text("还没有统计到。同一首歌连续听满 1 分钟才算一次。")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(BeansFont.appFont(12, .semibold, .monospaced))
                            .foregroundStyle(index < 3 ? Color.beansAmber : Color.beansComment)
                            .frame(width: 24, alignment: .trailing)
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
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
    }
}

