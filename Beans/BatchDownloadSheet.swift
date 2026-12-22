import SwiftUI

/// 已解锁下载权限时，顺序下载列表中的歌曲到应用本地下载目录，并允许完成后分享。
/// 下载入口在顶部：勾好歌点一下，直接弹音质的那个面板（和单曲下载同一个样子）。
struct BatchDownloadSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var library = DownloadedLibraryIndex.shared

    let songs: [Song]
    let title: String

    @State private var selectedQuality: DownloadQuality
    /// 这一次要下哪几首：默认全选，可以一首首点掉
    @State private var pickedKeys: Set<String>
    @State private var showQuality = false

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

    private var uniqueSongCount: Int {
        Set(pendingSongs.map(\.identityKey)).count
    }

    /// 面板上显示「歌手 · N 首」，不用逐首列歌名
    private var artistName: String {
        let first = songs.first
        if let name = beansFirstArtistName(first?.artists), !name.isEmpty { return name }
        return title
    }

    private var subtitleText: String {
        var parts = ["\(artistName) · 已选 \(pickedCount)/\(songs.count)"]
        if skippedCount > 0 {
            parts.append("已剔除 \(skippedCount) 首下载过的")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        BeansNavigationStack {
            List {
                Section {
                    Button {
                        BeansHaptics.tap()
                        showQuality = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(Color.beansAmber)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(uniqueSongCount > 0 ? "下载 \(uniqueSongCount) 首歌曲" : "没有需要下载的歌曲")
                                    .font(BeansFont.appFont(16, .semibold))
                                    .foregroundStyle(uniqueSongCount > 0 ? Color.beansLabel : Color.beansComment)
                                Text(subtitleText)
                                    .font(BeansFont.appFont(12))
                                    .foregroundStyle(Color.beansComment)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.beansComment.opacity(0.7))
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(uniqueSongCount == 0)
                }

                BatchDownloadProgressSection()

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
        .sheet(isPresented: $showQuality) {
            BatchQualitySheet(
                songs: pendingSongs,
                artistName: artistName,
                quality: $selectedQuality
            ) { quality in
                UserDefaults.standard.set(quality.rawValue, forKey: ThirdPartyAudioQuality.downloadStorageKey)
                BeansHaptics.medium()
                BatchDownloadManager.shared.start(songs: pendingSongs, quality: quality)
            }
            .environmentObject(theme)
        }
        .modifier(BeansSheetModifier(detents: [.medium, .large], dragIndicator: true))
    }
}

/// 下载进度单独成块：只有它跟着进度刷新，别把一整张歌单表格一起重画。
private struct BatchDownloadProgressSection: View {
    @ObservedObject private var downloader = BatchDownloadManager.shared
    @ObservedObject private var transfers = DownloadManager.shared

    var body: some View {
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
    }
}