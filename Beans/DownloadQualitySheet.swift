import SwiftUI

// MARK: - 下载音质选择

/// 点下载弹出的音质面板：像正常音乐 App 那样一列档位 + 估算大小，
/// 选好点底部大按钮就加入下载队列，面板本身马上关掉。
struct DownloadQualitySheet: View {
    let song: Song

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = DownloadCenter.shared
    @ObservedObject private var gate = LicenseGate.shared
    @ObservedObject private var library = DownloadedLibraryIndex.shared
    @State private var selected: DownloadQuality
    @State private var resolvingLocal = false
    @AppStorage(LocalSongDownloadBridge.autoImportKey) private var autoImportLocal = false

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

    /// 这歌现在占着什么音质：下载列表里下过的 + 本地歌曲里这一份的
    private var downloadedSet: Set<DownloadQuality> {
        var set = library.downloadedQualities(for: song)
        // 本地歌曲：现在占着的音质以及更低的档位都算「已经有了」，再下没意义
        if let localQuality {
            let rank = LocalSongStore.qualityRank(localQuality)
            for quality in DownloadQuality.allCases where LocalSongStore.qualityRank(quality) <= rank {
                set.insert(quality)
            }
        }
        return set
    }

    private var localItem: LocalSongItem? {
        guard let path = song.localFilePath else { return nil }
        return LocalSongStore.shared.item(forFilePath: path)
    }

    private var localQuality: DownloadQuality? {
        guard let item = localItem else { return nil }
        return LocalSongStore.shared.quality(of: item)
    }

    private var isLocalSong: Bool { song.localFilePath != nil }

    /// 本地歌曲换音质：已经是这个档或更高就不用下了
    private var selectedIsLocalDowngrade: Bool {
        guard let localQuality else { return false }
        return LocalSongStore.qualityRank(selected) <= LocalSongStore.qualityRank(localQuality)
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
                        ForEach(DownloadQuality.allCases, id: \.rawValue) { quality in
                            qualityRow(quality)
                            if quality != DownloadQuality.allCases.last {
                                Divider().opacity(0.35).padding(.leading, 42)
                            }
                        }
                    }
                    if isLocalSong, let localQuality {
                        Text("这首本地歌曲现在是 \(localQuality.displayName)。选更高的档位会直接替换本地文件，不会多出一首，也不会进「下载列表」。")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    } else {
                        Text(downloadedSet.isEmpty
                             ? "大小是按码率估的，实际以下载结果为准；音源没有该档位时会自动降到能用的音质。"
                             : "灰色档位已经下过了，不用重复下；去「下载管理」删掉这首之后会恢复。")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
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

            if !gate.canDownload {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                    Text("试用中不能下载，输入卡密激活后才能用（点右上角那排里的授权图标可以填）")
                }
                .font(BeansFont.appFont(11.5))
                .foregroundStyle(Color.beansAmber)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            Button {
                guard !selectedIsDownloaded, gate.canDownload else { return }
                BeansHaptics.medium()
                startDownload()
            } label: {
                HStack(spacing: 8) {
                    if resolvingLocal {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: selectedIsDownloaded ? "checkmark.circle" : "arrow.down.circle")
                    }
                    Text(buttonTitle)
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
            .disabled(selectedIsDownloaded || resolvingLocal || !gate.canDownload)
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .background(Color.beansBackground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
    }

    private var buttonTitle: String {
        if selectedIsDownloaded { return "已下载 \(selected.displayName)" }
        if isLocalSong {
            if let localQuality {
                return "换成本地 \(selected.displayName)（替换原文件）"
            }
            return "下载 \(selected.displayName)"
        }
        return "下载 \(selected.displayName)"
    }

    /// 本地歌曲没有平台 ID，先按歌名歌手找一条在线同款，再走普通下载流程，下完替换本地文件
    private func startDownload() {
        guard isLocalSong else {
            center.enqueue(song: song, quality: selected)
            dismiss()
            return
        }
        guard let localItem else {
            center.enqueue(song: song, quality: selected)
            dismiss()
            return
        }
        resolvingLocal = true
        Task {
            let online = await LocalSongUpgradeService.resolveOnlineSong(for: song)
            resolvingLocal = false
            guard let online else {
                ToastCenter.shared.show("没找到这首的在线音源，换不了音质")
                return
            }
            LocalSongDownloadBridge.requestReplace(title: localItem.title, artist: localItem.artist)
            center.enqueue(song: online, quality: selected)
            dismiss()
        }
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