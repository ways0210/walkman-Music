import SwiftUI

/// 已解锁下载权限时，顺序下载列表中的歌曲到应用本地下载目录，并允许完成后分享。
struct BatchDownloadSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var downloader = BatchDownloadManager.shared
    @ObservedObject private var transfers = DownloadManager.shared
    @ObservedObject private var library = DownloadedLibraryIndex.shared

    let songs: [Song]
    let title: String

    @State private var selectedQuality: DownloadQuality
    /// 这一次要下哪几首：默认全选，可以一首首点掉
    @State private var pickedKeys: Set<String>

    init(songs: [Song], title: String = "批量下载") {
        self.songs = songs
        self.title = title
        let stored = UserDefaults.standard.string(forKey: ThirdPartyAudioQuality.downloadStorageKey)
        _selectedQuality = State(
            initialValue: DownloadQuality(sourceValue: stored ?? "") ?? ThirdPartyAudioQuality.current
        )
        _pickedKeys = State(initialValue: Set(songs.map { Song.pickKey($0) }))
    }

    /// 已经下载过（文件还在磁盘上）的歌直接跳过，避免重复下一遍
    private var pendingSongs: [Song] {
        songs.filter { pickedKeys.contains(Song.pickKey($0)) && !library.hasDownload($0) }
    }

    /// 勾了但早就下好的，直接剔掉
    private var skippedSongs: [Song] {
        songs.filter { pickedKeys.contains(Song.pickKey($0)) && library.hasDownload($0) }
    }

    private var allPicked: Bool {
        !songs.isEmpty && songs.allSatisfy { pickedKeys.contains(Song.pickKey($0)) }
    }

    private var pickedCount: Int {
        songs.filter { pickedKeys.contains(Song.pickKey($0)) }.count
    }

    private var skippedCount: Int {
        skippedSongs.count
    }

    /// 被剔除的歌名，方便一眼看出是哪几首（同名不同条目会一起算进来）
    private var skippedNamesText: String {
        let names = skippedSongs.map(\.name)
        let head = names.prefix(4).joined(separator: "、")
        return names.count > 4 ? head + " 等" : head
    }

    private var uniqueSongCount: Int {
        Set(pendingSongs.map(\.identityKey)).count
    }

    var body: some View {
        BeansNavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(Color.beansAmber)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(uniqueSongCount > 0 ? "下载 \(uniqueSongCount) 首歌曲" : "没有需要下载的歌曲")
                                .font(BeansFont.appFont(16, .semibold))
                                .foregroundStyle(Color.beansLabel)
                            if skippedCount > 0 {
                                Text("已剔除 \(skippedCount) 首下载过的：\(skippedNamesText)")
                                    .font(BeansFont.appFont(12))
                                    .foregroundStyle(Color.beansComment)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text("按顺序下载并保存在本地，可在完成后一次性分享")
                                    .font(BeansFont.appFont(12))
                                    .foregroundStyle(Color.beansComment)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                if downloader.isDownloading || downloader.totalCount > 0 {
                    Section("下载进度") {
                        VStack(alignment: .leading, spacing: 10) {
                            ProgressView(value: downloader.progress)
                                .tint(Color.beansAmber)
                            HStack {
                                Text(downloader.statusText)
                                Spacer()
                                Text("\(Int((downloader.progress * 100).rounded()))%")
                            }
                            .font(BeansFont.appFont(12, .medium))
                            .foregroundStyle(Color.beansComment)
                            if !downloader.currentSongName.isEmpty {
                                Text(downloader.currentSongName)
                                    .font(BeansFont.appFont(13))
                                    .foregroundStyle(Color.beansLabel)
                                    .lineLimit(1)
                            }
                            if let transfer = transfers.songProgress[downloader.currentSongKey] {
                                if let fraction = transfer.fractionCompleted {
                                    ProgressView(value: fraction)
                                        .tint(Color.beansAmber)
                                    Text("当前歌曲 \(Int((fraction * 100).rounded()))%")
                                        .font(BeansFont.appFont(12, .medium))
                                        .foregroundStyle(Color.beansComment)
                                        .monospacedDigit()
                                } else {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text("正在获取歌曲…")
                                            .font(BeansFont.appFont(12))
                                            .foregroundStyle(Color.beansComment)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)

                        if downloader.isDownloading {
                            Button(role: .destructive) {
                                downloader.cancel()
                            } label: {
                                Label("取消下载", systemImage: "xmark.circle")
                            }
                        }

                        if !downloader.failedSongs.isEmpty {
                            Text("未完成：\(downloader.failedSongs.prefix(5).joined(separator: "、"))\(downloader.failedSongs.count > 5 ? "等" : "")")
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(2)
                        }
                    }
                }

                Section {
                    ForEach(Array(songs.enumerated()), id: \.offset) { _, song in
                        Button {
                            let key = Song.pickKey(song)
                            if pickedKeys.contains(key) {
                                pickedKeys.remove(key)
                            } else {
                                pickedKeys.insert(key)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: pickedKeys.contains(Song.pickKey(song)) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .foregroundStyle(pickedKeys.contains(Song.pickKey(song)) ? Color.beansAmber : Color.beansComment)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.name)
                                        .font(BeansFont.appFont(14, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Text(song.artists)
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(Color.beansComment)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if library.hasDownload(song) {
                                    Text("已下载")
                                        .font(BeansFont.appFont(10, .medium))
                                        .foregroundStyle(Color.beansComment)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    HStack {
                        Text("选择要下载的歌（已选 \(pickedCount)/\(songs.count)）")
                        Spacer()
                        Button(allPicked ? "全不选" : "全选") {
                            if allPicked {
                                pickedKeys.removeAll()
                            } else {
                                pickedKeys = Set(songs.map { Song.pickKey($0) })
                            }
                        }
                        .font(BeansFont.appFont(12, .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.beansAmber)
                    }
                }

                Section("下载音质（选一次，勾上的歌全按这个下）") {
                    // 和播放页点下载那个面板同一套档位和说法，只是这里选一次管一整批
                    ForEach(DownloadQuality.allCases) { quality in
                        Button {
                            BeansHaptics.select()
                            selectedQuality = quality
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selectedQuality == quality ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20))
                                    .foregroundStyle(selectedQuality == quality ? Color.beansAmber : Color.secondary.opacity(0.55))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(quality.displayName)
                                        .font(BeansFont.appFont(15, .semibold))
                                        .foregroundStyle(Color.beansLabel)
                                    Text(Self.qualitySubtitle(quality))
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(Color.beansComment)
                                }
                                Spacer(minLength: 8)
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(downloader.isDownloading)
                    }
                }

                Section {
                    LocalSongAutoImportToggle()
                }

                Section {
                    Button {
                        UserDefaults.standard.set(selectedQuality.rawValue, forKey: ThirdPartyAudioQuality.downloadStorageKey)
                        BeansHaptics.medium()
                        downloader.start(songs: pendingSongs, quality: selectedQuality)
                    } label: {
                        Label(
                            downloader.totalCount > 0 && !downloader.isDownloading ? "重新批量下载" : "开始批量下载",
                            systemImage: "arrow.down.to.line.compact"
                        )
                    }
                    .disabled(uniqueSongCount == 0 || downloader.isDownloading)
                }
            }
            .beansScrollContentBackgroundHidden()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onDisappear {
            if downloader.isDownloading {
                downloader.cancel()
            }
        }
        .modifier(BeansSheetModifier(detents: [.medium, .large], dragIndicator: true))
    }

    private static func qualitySubtitle(_ quality: DownloadQuality) -> String {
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
