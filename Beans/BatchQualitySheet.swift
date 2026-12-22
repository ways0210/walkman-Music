import SwiftUI

/// 批量下载的音质面板：和单曲下载长得一样，只是头部写成「歌手 + 几首」，
/// 选一次音质，勾上的歌全按这一档下。
struct BatchQualitySheet: View {
    let songs: [Song]
    let artistName: String
    @Binding var quality: DownloadQuality
    let onStart: (DownloadQuality) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: DownloadQuality
    @AppStorage(LocalSongDownloadBridge.autoImportKey) private var autoImportLocal = false

    init(
        songs: [Song],
        artistName: String,
        quality: Binding<DownloadQuality>,
        onStart: @escaping (DownloadQuality) -> Void
    ) {
        self.songs = songs
        self.artistName = artistName
        self._quality = quality
        self.onStart = onStart
        _selected = State(initialValue: quality.wrappedValue)
    }

    private var count: Int {
        Set(songs.map(\.identityKey)).count
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 42, height: 5)
                .padding(.top, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    HStack(alignment: .center) {
                        Text("选择下载音质")
                            .font(BeansFont.appFont(19, .bold))
                            .foregroundStyle(Color.beansLabel)
                        Spacer(minLength: 8)
                        Button {
                            BeansHaptics.select()
                            autoImportLocal.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: autoImportLocal ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("同时导入本地")
                                    .font(BeansFont.appFont(11, .semibold))
                            }
                            .foregroundStyle(autoImportLocal ? Color.beansAmber : Color.beansComment)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(
                                    (autoImportLocal ? Color.beansAmber : Color.beansComment).opacity(0.14)
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(spacing: 0) {
                        ForEach(DownloadQuality.allCases, id: \.rawValue) { item in
                            qualityRow(item)
                            if item != DownloadQuality.allCases.last {
                                Divider().opacity(0.35).padding(.leading, 42)
                            }
                        }
                    }

                    Text("这一档对勾上的 \(count) 首都生效，个别歌音源没有这档时会自动降到能用的音质。")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)

                    if autoImportLocal {
                        Text("下完会直接放进「本地歌曲」，所有下载入口都按这个设置走。")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansAmber.opacity(0.9))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 12)
            }

            Button {
                guard count > 0 else { return }
                quality = selected
                onStart(selected)
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle")
                    Text(count > 0 ? "下载 \(count) 首 · \(selected.displayName)" : "没有可下载的歌")
                }
                .font(BeansFont.appFont(15, .semibold))
                .foregroundStyle(count > 0 ? .white : Color.beansComment)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background {
                    if count > 0 {
                        Capsule().fill(Color.beansAmber)
                    } else {
                        Capsule().fill(Color.beansComment.opacity(0.22))
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .background(Color.beansBackground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
    }

    private var header: some View {
        HStack(spacing: 12) {
            CoverImage(url: songs.first?.coverURL, song: songs.first, size: 52, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(artistName)
                    .font(BeansFont.appFont(16, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                Text("\(count) 首")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            Spacer(minLength: 0)
        }
    }

    private func qualityRow(_ item: DownloadQuality) -> some View {
        Button {
            BeansHaptics.select()
            selected = item
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected == item ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21))
                    .foregroundStyle(selected == item ? Color.beansAmber : Color.secondary.opacity(0.55))
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName)
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text(Self.subtitle(for: item))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func subtitle(for quality: DownloadQuality) -> String {
        switch quality {
        case .kb128: return "标准音质 · 基本每首都能下"
        case .kb320: return "高品质 · 多数歌曲可用"
        case .flac: return "无损 · 需要音源提供"
        case .flac24bit: return "24Bit 无损 · 少数歌曲有"
        case .hires: return "Hi-Res · 少数歌曲有"
        case .atmos: return "Atmos 空间音频 · 较少见"
        case .atmosPlus: return "Atmos+ · 很少见"
        case .master: return "Master 母带 · 很少见，通常降级"
        }
    }
}