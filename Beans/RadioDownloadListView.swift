import SwiftUI

/// 电台下载管理：每个节目一行，可单个导出/删除，也可全部导出/删除。
///
/// 独立页面，和歌曲下载没有任何关系，只从电台首页的「下载管理」进来。
struct RadioDownloadListView: View {
    @EnvironmentObject private var radio: RadioManager
    @StateObject private var downloads = RadioDownloadManager.shared

    /// 播放后让外层 push 到播放页
    var onOpenPlayer: () -> Void = {}

    @State private var showDeleteAll = false
    @State private var exportURLs: [URL] = []
    @State private var showShare = false
    @State private var exportingId: String?
    @State private var isExportingAll = false

    var body: some View {
        List {
            if downloads.items.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 34))
                            .foregroundStyle(.tertiary)
                        Text("还没有下载的节目")
                            .font(.callout)
                        Text("在电台资料页的「回听」里，点节目右边的下载按钮")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
                }
            } else {
                Section {
                    ForEach(downloads.items) { item in
                        row(item)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    downloads.remove(item.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button {
                                    Task { await export(item) }
                                } label: {
                                    Label("导出到文件", systemImage: "square.and.arrow.up")
                                }
                                Button(role: .destructive) {
                                    downloads.remove(item.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                    }
                } header: {
                    HStack {
                        Text("共 \(downloads.items.count) 个")
                        Spacer()
                        Text(downloads.totalSizeText)
                    }
                } footer: {
                    Text("点右边的 ⋯ 可以导出或删除。导出的文件会存成标准 m4a，别的播放器也能直接打开。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await exportAll() }
                    } label: {
                        Label("全部导出", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        showDeleteAll = true
                    } label: {
                        Label("全部删除", systemImage: "trash")
                    }
                } label: {
                    if isExportingAll {
                        ProgressView()
                    } else {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                .disabled(downloads.items.isEmpty)
            }
        }
        .alert("删除全部下载？", isPresented: $showDeleteAll) {
            Button("取消", role: .cancel) {}
            Button("全部删除", role: .destructive) {
                downloads.removeAll()
            }
        } message: {
            Text("会删掉 \(downloads.items.count) 个节目文件，删了要重新下载。")
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: exportURLs)
        }
    }

    private func row(_ item: RadioDownloadItem) -> some View {
        HStack(spacing: 6) {
            Button {
                guard item.canPlayInside else { return }
                radio.play(
                    RadioProgram(
                        id: item.id,
                        title: item.title,
                        stationName: item.stationName,
                        broadcastId: "",
                        date: item.date,
                        audioURL: "",
                        duration: 0,
                        cover: item.cover
                    )
                )
                onOpenPlayer()
            } label: {
                HStack(spacing: 12) {
                    StationCover(urlString: item.cover, size: 46, title: item.title)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.body)
                            .lineLimit(1)
                        Text("\(item.stationName) · \(item.date)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if !item.canPlayInside {
                            Text("这个文件 App 里放不了，导出到别处听")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 3) {
                        if radio.currentProgram?.id == item.id && radio.isPlaying {
                            Image(systemName: "waveform")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        } else if exportingId == item.id {
                            ProgressView()
                                .frame(width: 20, height: 20)
                        } else if item.canPlayInside {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 21))
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Image(systemName: "exclamationmark.circle")
                                .font(.system(size: 19))
                                .foregroundStyle(Color.secondary.opacity(0.6))
                        }
                        if let size = RadioDownloadStore.sizeText(for: item.id) {
                            Text(size)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 长按不一定按得出来，这里再给一个看得见的入口
            Menu {
                Button {
                    Task { await export(item) }
                } label: {
                    Label("导出到文件", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    downloads.remove(item.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
        }
    }

    private func export(_ item: RadioDownloadItem) async {
        exportingId = item.id
        if let url = await RadioExportService.prepare(item) {
            exportURLs = [url]
            showShare = true
        }
        exportingId = nil
    }

    private func exportAll() async {
        guard !downloads.items.isEmpty else { return }
        isExportingAll = true
        var urls: [URL] = []
        for item in downloads.items {
            if let url = await RadioExportService.prepare(item) {
                urls.append(url)
            }
        }
        isExportingAll = false
        guard !urls.isEmpty else { return }
        exportURLs = urls
        showShare = true
    }
}
