import ActivityKit
import SwiftUI
import WidgetKit

@main
struct BeansLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BeansNowPlayingAttributes.self) { context in
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: lyricIcon(context: context))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.16), in: Circle())

                VStack(alignment: .leading, spacing: 3) {
                    // 顶部小字：歌名 · 歌手，始终在，方便对上面那张系统播放卡
                    Text(header(context: context))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)

                    if context.state.lyric.isEmpty {
                        Text(context.state.isPlaying ? "正在播放" : "已暂停")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    } else {
                        Text(context.state.lyric)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)

                        if !context.state.nextLyric.isEmpty {
                            Text(context.state.nextLyric)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .foregroundStyle(.white.opacity(0.8))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: lyricIcon(context: context))
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.lyric.isEmpty ? context.attributes.title : context.state.lyric)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        Text(context.state.nextLyric.isEmpty
                             ? context.attributes.artist
                             : context.state.nextLyric)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                        .foregroundStyle(.white.opacity(0.8))
                }
            } compactLeading: {
                Image(systemName: lyricIcon(context: context))
                    .foregroundStyle(.white)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: lyricIcon(context: context))
                    .foregroundStyle(.white)
            }
        }
    }

    /// 「歌名 · 歌手」，其中一边为空就不留多余的分隔点。
    private func header(context: ActivityViewContext<BeansNowPlayingAttributes>) -> String {
        let title = context.attributes.title
        let artist = context.attributes.artist
        if artist.isEmpty { return title }
        if title.isEmpty { return artist }
        return "\(title) · \(artist)"
    }

    private func lyricIcon(context: ActivityViewContext<BeansNowPlayingAttributes>) -> String {
        if !context.state.lyric.isEmpty { return "text.quote" }
        return context.state.isPlaying ? "music.note" : "pause.fill"
    }
}