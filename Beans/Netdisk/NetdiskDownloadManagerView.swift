import SwiftUI
import AVKit

/// 网盘的下载管理：只看网盘下到本机的东西。
/// 支持单个/批量删除、单个/批量导出，也能直接在这儿听歌、看视频。
struct NetdiskDownloadManagerView: View {
    @ObservedObject private var downloader = NetdiskDownloader.shared
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var shareItems: [URL] = []
    @State private var showShare = false
    @State private var playing: NetdiskLocalPlayItem?

    private var downloadingIDs: [String] { Array(downloader.downloading).sorted() }

    var body: some View {
        List {
            if !downloadingIDs.isEmpty {
                Section("正在下载") {
                    ForEach(downloadingIDs, id: \.self) { id in
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.down.circle")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(displayName(forDownloading: id))
                                    .font(BeansFont.appFont(13))
                                    .lineLimit(1)
                                ProgressView(value: downloader.progress[id] ?? 0)
                                    .tint(Color.accentColor)
                                Text(percentText(downloader.progress[id] ?? 0))
                                    .font(BeansFont.appFont(11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if downloader.records.isEmpty && downloadingIDs.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("还没有下载过东西")
                            .font(BeansFont.appFont(14, .semibold))
                        Text("在「视频」「音频」里左滑或长按，选「下载」就到了这里。")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else if !downloader.records.isEmpty {
                Section {
                    ForEach(downloader.records) { record in
                        row(record)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if selecting { toggle(record.id) } else { play(record) }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    downloader.remove([record.id])
                                } label: { Label("删除", systemImage: "trash") }

                                Button {
                                    export([record.id])
                                } label: { Label("导出", systemImage: "square.and.arrow.up") }
                                    .tint(.green)
                            }
                    }
                } header: {
                    Text("已下载 \(downloader.records.count) 个" + (downloader.totalSizeText.isEmpty ? "" : " · \(downloader.totalSizeText)"))
                        .font(BeansFont.appFont(11))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !downloader.records.isEmpty {
                    Button(selecting ? "完成" : "选择") {
                        selecting.toggle()
                        if !selecting { selected.removeAll() }
                    }
                    .font(BeansFont.appFont(14))
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack(spacing: 10) {
                    Button {
                        selected = Set(downloader.records.map(\.id))
                    } label: {
                        Text("全选").font(BeansFont.appFont(13))
                    }
                    Spacer()
                    Button {
                        export(Array(selected))
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up").font(BeansFont.appFont(13))
                    }
                    .disabled(selected.isEmpty)
                    Spacer()
                    Button {
                        let audioOnly = downloader.records.filter { selected.contains($0.id) && !$0.isVideo }.map(\.id)
                        Task { await downloader.importToLibrary(audioOnly) }
                    } label: {
                        Label("导入本地", systemImage: "music.note").font(BeansFont.appFont(13))
                    }
                    .disabled(selected.isEmpty)
                    Spacer()
                    Button(role: .destructive) {
                        downloader.remove(Array(selected))
                        selected.removeAll()
                        selecting = false
                    } label: {
                        Label("删除", systemImage: "trash").font(BeansFont.appFont(13))
                    }
                    .disabled(selected.isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: shareItems)
        }
        .fullScreenCover(item: $playing) { item in
            NetdiskLocalPlayerView(url: item.url, isVideo: item.isVideo, title: item.title)
        }
    }

    private func row(_ record: NetdiskDownloader.Record) -> some View {
        HStack(spacing: 10) {
            if selecting {
                Image(systemName: selected.contains(record.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(record.id) ? Color.accentColor : Color.secondary)
            }
            Image(systemName: record.isVideo ? "film" : "music.note")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.name)
                    .font(BeansFont.appFont(14))
                    .lineLimit(2)
                Text(record.sizeText)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if !selecting {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.vertical, 2)
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func play(_ record: NetdiskDownloader.Record) {
        guard let url = downloader.url(for: record.id) else {
            ToastCenter.shared.show("文件不见了，可能被系统清理过")
            return
        }
        playing = NetdiskLocalPlayItem(url: url, isVideo: record.isVideo, title: record.name)
    }

    private func export(_ ids: [String]) {
        let urls = ids.compactMap { downloader.url(for: $0) }
        guard !urls.isEmpty else { return }
        shareItems = urls
        showShare = true
    }

    private func percentText(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    /// 正在下载的还没落记录，名字从网盘列表里找；找不到就显示占位
    private func displayName(forDownloading id: String) -> String {
        if let record = downloader.records.first(where: { $0.id == id }) { return record.name }
        return "正在下载…"
    }
}

struct NetdiskLocalPlayItem: Identifiable {
    let id = UUID()
    let url: URL
    let isVideo: Bool
    let title: String
}

/// 本机文件的播放页：视频直接全屏放，音频给个简单的播控
struct NetdiskLocalPlayerView: View {
    let url: URL
    let isVideo: Bool
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var isPlaying = false
    @State private var progress: Double = 0
    @State private var duration: Double = 0
    @State private var observer: Any?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                if isVideo, let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .top)
                } else {
                    Spacer()
                    Image(systemName: "music.note")
                        .font(.system(size: 66, weight: .light))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(title)
                        .font(BeansFont.appFont(16, .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                    Spacer()
                }

                HStack(spacing: 34) {
                    Button {
                        seek(-15)
                    } label: {
                        Image(systemName: "gobackward.15").font(.system(size: 26)).foregroundStyle(.white)
                    }
                    Button {
                        toggle()
                    } label: {
                        Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 58))
                            .foregroundStyle(.white)
                    }
                    Button {
                        seek(15)
                    } label: {
                        Image(systemName: "goforward.15").font(.system(size: 26)).foregroundStyle(.white)
                    }
                }
                .padding(.bottom, 24)
            }

            VStack {
                HStack {
                    Button {
                        player?.pause()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                    Spacer()
                    if !isVideo {
                        Text(title)
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
        .onAppear(perform: start)
        .onDisappear {
            player?.pause()
            if let observer, let player { player.removeTimeObserver(observer) }
        }
    }

    private func start() {
        let item = AVPlayer(url: url)
        player = item
        item.play()
        isPlaying = true
        observer = item.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { time in
            progress = time.seconds.isFinite ? time.seconds : 0
            if let total = item.currentItem?.duration.seconds, total.isFinite, total > 0 { duration = total }
            isPlaying = item.timeControlStatus == .playing
        }
    }

    private func toggle() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    private func seek(_ delta: Double) {
        guard let player else { return }
        let target = max(0, min(progress + delta, duration > 0 ? duration : progress + delta))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }
}
