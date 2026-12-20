import SwiftUI

// MARK: - 下载音质选择

/// 点下载弹出的音质面板：像正常音乐 App 那样一列档位 + 估算大小，
/// 选好点底部大按钮就加入下载队列，面板本身马上关掉。
struct DownloadQualitySheet: View {
    let song: Song

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = DownloadCenter.shared
    @ObservedObject private var library = DownloadedLibraryIndex.shared
    @State private var selected: DownloadQuality

    init(song: Song) {
        self.song = song
        let stored = UserDefaults.standard.string(forKey: ThirdPartyAudioQuality.downloadStorageKey)
        var initial = DownloadQuality(sourceValue: stored ?? "") ?? ThirdPartyAudioQuality.current
        // 默认别停在已经下过的档位上
        let done = DownloadedLibraryIndex.shared.downloadedQualities(for: song)
        if done.contains(initial), let firstFree = DownloadQuality.allCases.first(where: { !done.contains($0) }) {
            initial = firstFree
        }
        _selected = State(initialValue: initial)
    }

    private var downloadedSet: Set<DownloadQuality> {
        library.downloadedQualities(for: song)
    }

    private var selectedIsDownloaded: Bool {
        downloadedSet.contains(selected)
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
                    Text("选择下载音质")
                        .font(BeansFont.appFont(19, .bold))
                        .foregroundStyle(Color.beansLabel)
                    VStack(spacing: 0) {
                        ForEach(DownloadQuality.allCases, id: \.rawValue) { quality in
                            qualityRow(quality)
                            if quality != DownloadQuality.allCases.last {
                                Divider().opacity(0.35).padding(.leading, 42)
                            }
                        }
                    }
                    Text(downloadedSet.isEmpty
                         ? "大小是按码率估的，实际以下载结果为准；音源没有该档位时会自动降到能用的音质。"
                         : "灰色档位已经下过了，不用重复下；去「下载管理」删掉这首之后会恢复。")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 12)
            }

            Button {
                guard !selectedIsDownloaded else { return }
                BeansHaptics.medium()
                center.enqueue(song: song, quality: selected)
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: selectedIsDownloaded ? "checkmark.circle" : "arrow.down.circle")
                    Text(selectedIsDownloaded ? "已下载 \(selected.displayName)" : "下载 \(selected.displayName)")
                }
                .font(BeansFont.appFont(15, .semibold))
                .foregroundStyle(selectedIsDownloaded ? Color.beansComment : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background {
                    if selectedIsDownloaded {
                        Capsule().fill(Color.beansComment.opacity(0.22))
                    } else {
                        Capsule().fill(Color.beansAmber)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(selectedIsDownloaded)
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .background(Color.beansBackground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
    }

    private var header: some View {
        HStack(spacing: 12) {
            CoverImage(url: song.coverURL, song: song, size: 52, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.name)
                    .font(BeansFont.appFont(16, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                Text(song.artists)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func qualityRow(_ quality: DownloadQuality) -> some View {
        let isDownloaded = downloadedSet.contains(quality)
        return Button {
            BeansHaptics.select()
            selected = quality
        } label: {
            HStack(spacing: 12) {
                Image(systemName: (isDownloaded || selected == quality) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21))
                    .foregroundStyle(
                        isDownloaded
                            ? Color.beansComment.opacity(0.55)
                            : (selected == quality ? Color.beansAmber : Color.secondary.opacity(0.55))
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(quality.displayName)
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(isDownloaded ? Color.beansComment : Color.beansLabel)
                    Text(subtitle(for: quality))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment.opacity(isDownloaded ? 0.7 : 1))
                }
                Spacer(minLength: 8)
                if isDownloaded {
                    Text("已下载")
                        .font(BeansFont.appFont(11, .semibold))
                        .foregroundStyle(Color.beansComment)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.beansComment.opacity(0.16), in: Capsule())
                } else if let size = estimatedSize(for: quality) {
                    Text(size)
                        .font(BeansFont.appFont(12, .medium, .monospaced))
                        .foregroundStyle(Color.beansComment)
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDownloaded)
        .opacity(isDownloaded ? 0.62 : 1)
    }

    private func subtitle(for quality: DownloadQuality) -> String {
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

    private func estimatedSize(for quality: DownloadQuality) -> String? {
        guard song.duration > 0 else { return nil }
        let kbps: Double
        switch quality {
        case .kb128: kbps = 128
        case .kb320: kbps = 320
        case .flac: kbps = 900
        case .flac24bit, .hires: kbps = 1300
        case .atmos, .atmosPlus: kbps = 700
        case .master: kbps = 1500
        }
        let bytes = song.duration * kbps * 1000 / 8
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}