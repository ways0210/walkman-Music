import SwiftUI
import Combine

struct SongCell: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    /// 行里只在点按时需要播放器，不做 @EnvironmentObject：
    /// 那会让每一行跟着播放进度一起重算，列表越长越卡。
    private var player: PlayerManager? { PlayerManager.shared }
    @State private var isDownloading = false
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.liquid.rawValue
    @AppStorage("beans.showSongVIPBadge") private var showSongVIPBadge = true
    /// 下载入口是否显示：统一由远程配置 downloads.playlist 控制
    private var downloadFeatureUnlocked: Bool { DownloadEntranceGate.playlist }

    let song: Song
    var showCover = true
    /// 玻璃行模式：为行添加清透液态玻璃底（二级列表页统一风格用）
    var glassRow = false
    /// 需要整体玻璃容器时，单行保持纯净背景
    var suppressNativeCleanRowGlass = false
    /// 专辑详情使用紧凑的编号曲目行，保留原有点击、菜单及下载能力。
    var leadingIndex: Int?
    var compactAlbumRow = false
    /// 覆盖默认封面与行高，用于排行榜等紧凑但需要大封面的列表。
    var coverSize: CGFloat = 46
    var fixedRowHeight: CGFloat?
    var playbackContext: [Song] = []
    var playbackIndex: Int?
    var onTap: (() -> Void)?

    @State private var showAddToPlaylist = false
    @State private var showSongInfo = false
    @State private var showDownloadPicker = false
    /// 下载库只在长按菜单里读一次，不订阅：批量下载时 entries 每完成一首就发一次通知，
    /// 整个列表跟着重绘，正是滚动掉帧的来源之一
    private var library: DownloadedLibraryIndex { DownloadedLibraryIndex.shared }
    /// 只看「当前是哪首、在不在播」的轻量广播；
    /// 直接观察 PlayerManager 会被每 0.18 秒的播放进度拖着重算，长列表就掉帧
    @ObservedObject private var nowPlaying = NowPlayingFlag.shared

    private var isCurrent: Bool {
        nowPlaying.key == song.identityKey
    }

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            if let leadingIndex {
                // Keep the track number stable. Showing a second waveform
                // here as well as at the trailing edge made album/detail rows
                // jump between two different leading layouts on older iOS.
                Text("\(leadingIndex)")
                    .font(BeansFont.appFont(12, .regular, .monospaced))
                    .foregroundStyle(Color.beansComment)
                    .monospacedDigit()
                .frame(width: 28, alignment: .trailing)
            }
            if showCover {
                CoverImage(url: song.coverURL, song: song, size: coverSize, cornerRadius: 10)
            }
            VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(song.name)
                            .font(BeansFont.appFont(15, isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.beansAmber : Color.beansLabel)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        if showSongVIPBadge, song.isVIP {
                            VIPBadgeView(text: "VIP")
                        }
                    }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text(song.artists.isEmpty ? "未知歌手" : song.artists)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if isDownloading {
                SongDownloadProgressBadge(songKey: song.identityKey)
            } else if isCurrent && nowPlaying.isPlaying {
                NowPlayingIndicator()
            } else {
                Text(song.formattedDuration)
                    .font(BeansFont.appFont(12, .regular, .monospaced))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, leadingIndex == nil ? 0 : 16)
        .padding(.vertical, 6)
        .frame(height: fixedRowHeight ?? (compactAlbumRow ? 54 : nil))
        .contentShape(Rectangle())
        .scaleEffect(isCurrent ? 1.012 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isCurrent)
        .onTapGesture {
            onTap?()
        }
        .onReceive(DownloadManager.shared.$activeKeys
            .map { $0.contains(song.identityKey) }
            .removeDuplicates()) { isDownloading = $0 }
        .sheet(isPresented: $showSongInfo) {
            SongInfoSheet(song: song)
                .environmentObject(theme)
        }
        .contextMenu {
            Button {
                showSongInfo = true
            } label: {
                Label("歌曲信息", systemImage: "info.circle")
            }
            Button {
                player?.playNext(song)
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                showAddToPlaylist = true
            } label: {
                Label("添加到歌单", systemImage: "text.badge.plus")
            }
            if downloadFeatureUnlocked {
                if library.hasDownload(song) {
                    Button {} label: {
                        Label("已下载", systemImage: "checkmark.circle")
                    }
                    .disabled(true)
                } else {
                    Button {
                        // 没卡密就别弹音质面板了，直接说清楚
                        Task { @MainActor in
                            guard LicenseGate.allowDownload() else { return }
                            showDownloadPicker = true
                        }
                    } label: {
                        Label("下载歌曲", systemImage: "arrow.down.circle")
                    }
                    .disabled(isDownloading)
                }
            }
            if !isCurrent {
                Button {
                    if let playbackIndex, !playbackContext.isEmpty {
                        player?.play(songs: playbackContext, startAt: playbackIndex)
                    } else if let manager = player, let index = manager.queue.firstIndex(of: song) {
                        manager.playQueueIndex(index)
                    } else {
                        player?.play(songs: [song], startAt: 0)
                    }
                } label: {
                    Label("立即播放", systemImage: "play.fill")
                }
            }
        }
        .sheet(isPresented: $showAddToPlaylist) {
            AddToLocalPlaylistSheet(song: song)
                .environmentObject(theme)
        }
        .sheet(isPresented: $showDownloadPicker) {
            DownloadQualitySheet(song: song)
                .environmentObject(theme)
        }
    }

    var body: some View {
        let _ = theme.accent
        Group {
        if glassRow || (isNativeClean && !suppressNativeCleanRowGlass) {
                rowContent
                    .padding(.horizontal, 10)
                    .background {
                        // 行背景用轻量玻璃：视觉几乎一样，但不再每行做实时折射
                        BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous), cheap: true)
                    }
            } else {
                rowContent
            }
        }
        // 行不再做「渐入 + 上移」入场动画：长列表快速滑动时每一行进入视口都要跑一遍
        // 0.28 秒动画，帧率就是这么掉下去的
    }
}


/// 只给「正在下载的那一行」用：单独订阅进度，别的行一点都不参与。
private struct SongDownloadProgressBadge: View {
    let songKey: String
    @State private var download: SongDownloadProgress?

    var body: some View {
        Group {
            if let download {
                VStack(spacing: 3) {
                    if let fraction = download.fractionCompleted {
                        ProgressView(value: fraction)
                            .tint(Color.beansAmber)
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(BeansFont.appFont(10, .medium, .monospaced))
                            .foregroundStyle(Color.beansComment)
                            .monospacedDigit()
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.beansAmber)
                    }
                }
                .frame(width: 46, height: 32)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在下载 \(download.title)")
            } else {
                Color.clear.frame(width: 46, height: 32)
            }
        }
        .onReceive(DownloadManager.shared.$songProgress
            .map { $0[songKey] }
            .removeDuplicates()) { download = $0 }
    }
}
