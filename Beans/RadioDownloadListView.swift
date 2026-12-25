import SwiftUI
import UIKit

/// 电台下载管理：每个节目一行，可单个导出/删除，也可全部导出/删除。
///
/// 独立页面，和歌曲下载没有任何关系，只从电台首页的「已下载的节目」入口进来。
struct RadioDownloadListView: View {
    @EnvironmentObject private var radio: RadioManager
    @StateObject private var downloads = RadioDownloadManager.shared

    /// 播放后让外层 push 到播放页
    var onOpenPlayer: () -> Void = {}

    @State private var showDeleteAll = false
    @State private var exportURLs: [URL] = []
    @State private var showShare = false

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
                        Text("在央广电台的资料页里，点节目右边的下载按钮")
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
                    }
                } header: {
                    HStack {
                        Text("共 \(downloads.items.count) 个")
                        Spacer()
                        Text(downloads.totalSizeText)
                    }
                } footer: {
                    Text("左滑可以删除或导出单个节目。这些文件只属于电台，不会出现在歌曲的下载列表里。")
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
                        exportAll()
                    } label: {
                        Label("全部导出", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        showDeleteAll = true
                    } label: {
                        Label("全部删除", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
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
            RadioExportSheet(items: exportURLs)
        }
    }

    private func row(_ item: RadioDownloadItem) -> some View {
        Button {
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
                StationCover(urlString: item.cover, size: 46)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.body)
                        .lineLimit(1)
                    Text("\(item.stationName) · \(item.date)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 3) {
                    if radio.currentProgram?.id == item.id && radio.isPlaying {
                        Image(systemName: "waveform")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Image(systemName: "play.circle")
                            .font(.system(size: 20))
                            .foregroundStyle(Color.accentColor)
                    }
                    if let size = RadioDownloadStore.sizeText(for: item.id) {
                        Text(size)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                downloads.remove(item.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
            if let local = downloads.localURL(for: item.id) {
                ShareLink(item: local) {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .tint(.blue)
            }
        }
    }

    private func exportAll() {
        let urls = downloads.items.compactMap { downloads.localURL(for: $0.id) }
        guard !urls.isEmpty else { return }
        exportURLs = urls
        showShare = true
    }
}

/// 系统分享面板，用来一次导出多个文件
struct RadioExportSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
