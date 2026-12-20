import SwiftUI

/// 通用「歌曲信息」页：长按任意歌曲（推荐歌单 / 网络歌单 / 收藏 / 搜索 / 历史）都能看。
struct SongInfoSheet: View {
    let song: Song

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore

    /// 封面优先级：专辑封面 → 歌手头像 → 随身听图标（尺寸克制，不要太大）
    private var artworkURL: URL? {
        if let cover = song.coverURL { return cover }
        return ArtistPortraitStore.shared.cachedURL(name: firstArtist, source: song.source)
    }

    private var firstArtist: String {
        song.artists
            .components(separatedBy: CharacterSet(charactersIn: "/、,&"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? song.artists
    }

    private var sourceName: String {
        switch song.source {
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .kuwo: return "酷我音乐"
        case .migu: return "咪咕音乐"
        case .qishui: return "汽水音乐"
        case .bilibili: return "哔哩哔哩"
        case .webdav: return "WebDAV"
        }
    }

    private var feeText: String {
        song.fee == 0 ? "免费" : "付费 / VIP"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("歌曲信息")
                    .font(BeansFont.appFont(16, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Button {
                    BeansHaptics.tap()
                    dismiss()
                } label: {
                    Text("关闭")
                        .font(BeansFont.appFont(14, .medium))
                        .foregroundStyle(Color.beansAmber)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Spacer()
                        artwork
                        Spacer()
                    }
                    .padding(.top, 4)

                    infoCard {
                        infoRow("歌曲", song.name)
                        catalogLine
                        infoRow("歌手", song.artists.isEmpty ? "未知歌手" : song.artists)
                        catalogLine
                        infoRow("专辑", song.album.isEmpty ? "未知专辑" : song.album)
                        catalogLine
                        infoRow("时长", song.formattedDuration)
                    }

                    infoCard {
                        HStack {
                            Text("音源信息")
                                .font(BeansFont.appFont(15, .semibold))
                                .foregroundStyle(Color.beansLabel)
                            Spacer()
                        }
                        .padding(.horizontal, 4)
                        .padding(.bottom, 4)
                        catalogLine
                        infoRow("平台", sourceName)
                        catalogLine
                        infoRow("版权", feeText)
                        catalogLine
                        infoRow("歌曲 ID", "\(song.id)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
            .beansScrollIndicatorsHidden()
        }
        .background(Color.beansBackground.ignoresSafeArea())
    }

    @ViewBuilder
    private var artwork: some View {
        if let url = artworkURL {
            CoverImage(url: url, song: song, size: 130, cornerRadius: 14)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "music.note")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                Text("随身听")
                    .font(BeansFont.appFont(11, .medium))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(width: 130, height: 130)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.beansGlassFill)
            }
        }
    }

    private var catalogLine: some View {
        Rectangle()
            .fill(Color.beansLabel.opacity(0.08))
            .frame(height: 1)
            .padding(.horizontal, 4)
    }

    private func infoCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text("\(title)：")
                .font(BeansFont.appFont(14))
                .foregroundStyle(Color.beansSecondary)
            Text(value)
                .font(BeansFont.appFont(14, .medium))
                .foregroundStyle(Color.beansLabel)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }
}