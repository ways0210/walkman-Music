import SwiftUI

/// 底部播放器：信息区、播放控制和上划展开手势保持同一交互层，
/// 避免外层 Button 抢走拖动事件。
struct MiniPlayerView: View {
    enum Presentation {
        case dock
        case accessory
        case inlineAccessory

        var isInline: Bool { self == .inlineAccessory }
        var drawsBackground: Bool { self == .dock }
    }

    @EnvironmentObject private var player: PlayerManager
    /// 迷你条常驻在每个页面底部。以前它订阅播放时钟，每 0.18 秒整条重算一次，
    /// 页面再滑也在它上面多一层重绘。现在只在「歌词真的换行」时更新一次。
    private var clock: PlaybackClock { player.clock }
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Binding var showPlayer: Bool
    var presentation: Presentation = .dock
    var transitionNamespace: Namespace.ID?
    @State private var miniLyrics: [LyricLine] = []
    @State private var tickProgress: Double = 0
    @State private var lastLyricIndex: Int = -1
    /// 歌词快慢按单曲记，跟着当前这首歌走
    private var lyricOffset: Double {
        LyricOffsetStore.offset(for: player.currentSong)
    }

    private var currentLyricLine: LyricLine? {
        let index = lyricIndex(for: tickProgress)
        guard index >= 0, miniLyrics.indices.contains(index) else { return nil }
        return miniLyrics[index]
    }

    private func lyricIndex(for progress: Double) -> Int {
        guard !miniLyrics.isEmpty else { return -1 }
        let target = LyricTiming.effectiveProgress(progress, userOffset: lyricOffset)
        var low = 0
        var high = miniLyrics.count - 1
        var answer = -1
        while low <= high {
            let middle = (low + high) / 2
            if miniLyrics[middle].time <= target {
                answer = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return answer
    }

    private func syncTick(_ progress: Double) {
        let index = lyricIndex(for: progress)
        if index != lastLyricIndex {
            lastLyricIndex = index
            tickProgress = progress
        }
    }

    var body: some View {
        playerBarSurface
            .simultaneousGesture(expandGesture)
            .transitionSource(in: transitionNamespace)
            .onReceive(player.clock.$progress) { progress in
                syncTick(progress)
            }
            .task(id: player.currentSong?.identityKey) {
                await loadMiniLyrics()
            }
    }

    @ViewBuilder
    private var playerBarSurface: some View {
        if presentation.drawsBackground {
            content
                .background {
                    if #available(iOS 26.0, *) {
                        BeansGlass(shape: Capsule(), forceLiquid: true, cheap: true)
                    } else {
                        Capsule().fill(miniPlayerMaterial)
                    }
                }
                .overlay {
                    Capsule()
                        .strokeBorder(.primary.opacity(isIPadLandscape ? 0.06 : 0.08), lineWidth: 0.5)
                }
                .modifier(MiniPlayerPlatformShadow(isIPadLandscape: isIPadLandscape))
        } else {
            content
        }
    }

    /// 横屏 iPad 的悬浮播放器使用更薄的材质，让主页内容本身成为玻璃后的底图。
    private var isIPadLandscape: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && verticalSizeClass == .compact
    }

    private var miniPlayerMaterial: Material {
        isIPadLandscape ? .ultraThinMaterial : .regularMaterial
    }

    private var content: some View {
        HStack(spacing: 4) {
            Button(action: showNowPlaying) {
                trackSummary
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlayingAccessibilityLabel)
            .accessibilityHint("打开正在播放")

            if !presentation.isInline {
                PlayerTransportButton(icon: "backward.fill", label: "上一首") {
                    player.previous()
                }
            }

            PlayerTransportButton(
                icon: player.isPlaying ? "pause.fill" : "play.fill",
                label: player.isPlaying ? "暂停" : "播放",
                weight: .bold
            ) {
                player.togglePlayPause()
            }

            if !presentation.isInline {
                PlayerTransportButton(icon: "forward.fill", label: "下一首") {
                    player.next()
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
    }

    private var trackSummary: some View {
        HStack(alignment: .top, spacing: 8) {
            CoverImage(
                url: player.currentSong?.coverURL,
                song: player.currentSong,
                size: presentation.isInline ? 28 : 32,
                cornerRadius: 7
            )
            .id(player.currentSong?.identityKey ?? "beans-mini-player-empty")
            .shadow(color: .black.opacity(0.15), radius: 4, y: 1)

            VStack(alignment: .leading, spacing: presentation.isInline ? 2 : 3) {
                Text(player.currentSong?.name ?? "")
                    .font(.system(size: presentation.isInline ? 10 : 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(currentLyricLine?.text ?? player.currentSong?.artists ?? "")
                    .font(.system(size: presentation.isInline ? 8 : 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .animation(.easeInOut(duration: 0.25), value: currentLyricLine?.text)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var nowPlayingAccessibilityLabel: String {
        let title = player.currentSong?.name ?? String(localized: "正在播放")
        guard let artist = player.currentSong?.artists, !artist.isEmpty else {
            return title
        }
        return "\(title)，\(artist)"
    }

    private var expandGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onEnded { value in
                let translation = value.translation.height
                let prediction = value.predictedEndTranslation.height
                guard translation < -50 || prediction < -100 else { return }
                showNowPlaying()
            }
    }

    private func showNowPlaying() {
        BeansHaptics.tap()
        showPlayer = true
    }

    private func loadMiniLyrics() async {
        miniLyrics = []
        lastLyricIndex = -1
        tickProgress = player.clock.progress
        guard let song = player.currentSong else { return }
        let identity = song.identityKey
        // 本地歌曲走本地歌词缓存：以前这里只认平台 ID，本地歌在迷你条上一直没有歌词
        if song.localFilePath != nil {
            if let cached = LocalSongMetaStore.shared.cachedLyric(for: song), !cached.isEmpty {
                miniLyrics = cached
                syncTick(player.clock.progress)
                return
            }
        }
        var raw: String?
        if song.source == .kugou, let hash = song.kugouHash {
            raw = await KugouMusicAPI.shared.lyric(hash: hash, duration: song.duration)
        } else if song.source == .qq, let mid = song.qqMid {
            raw = try? await QQMusicAPI.shared.lyric(songmid: mid)
        } else if song.source == .netease {
            raw = try? await NetEaseAPI.shared.lyric(id: song.id)
        }
        guard !Task.isCancelled, let raw else { return }
        guard player.currentSong?.identityKey == identity else { return }
        miniLyrics = LyricParser.parse(raw)
        lastLyricIndex = -1
        syncTick(player.clock.progress)
    }
}

private struct MiniPlayerPlatformShadow: ViewModifier {
    let isIPadLandscape: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.shadow(color: .black.opacity(isIPadLandscape ? 0.08 : 0.12), radius: 10, y: 4)
        } else {
            content
        }
    }
}

private struct PlayerTransportButton: View {
    let icon: String
    let label: String
    var weight: Font.Weight = .semibold
    let action: () -> Void

    var body: some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: weight))
                .foregroundStyle(Color.beansAmber)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle())
        .accessibilityLabel(label)
    }
}

enum BeansNowPlayingTransitionID {
    static let surface = "beans-now-playing-surface"
}

private struct BeansTransitionSourceModifier: ViewModifier {
    let namespace: Namespace.ID?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let namespace, #available(iOS 18.0, *) {
            content.matchedTransitionSource(
                id: BeansNowPlayingTransitionID.surface,
                in: namespace
            )
        } else {
            content
        }
    }
}

private extension View {
    @ViewBuilder
    func transitionSource(in namespace: Namespace.ID?) -> some View {
        modifier(BeansTransitionSourceModifier(namespace: namespace))
    }
}
