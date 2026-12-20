import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 本地歌曲整页

/// 「我的」页 → 本地歌曲：整页的离线曲库。
/// 支持从外部文件导入、从已下载歌曲导入（都支持单首和多选批量），
/// 支持按歌曲名 / 歌手名 / 导入时间排序，删除支持单首和全部（不用左右滑动）。
struct LocalSongsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    @ObservedObject private var store = LocalSongStore.shared

    @AppStorage(LocalSongSort.storageKey) private var sortRaw = LocalSongSort.importedAt.rawValue
    @State private var showDocPicker = false
    @State private var showPlayer = false
    @State private var showDownloadPicker = false
    @State private var isSelecting = false
    @State private var selected: Set<UUID> = []
    @State private var deleteTarget: LocalSongItem?
    @State private var showDeleteAllConfirm = false

    private var sort: LocalSongSort { LocalSongSort(rawValue: sortRaw) ?? .importedAt }
    private var songs: [LocalSongItem] { store.sorted(sort) }

    private var sizeText: String {
        ByteCountFormatter.string(fromByteCount: store.totalSize, countStyle: .file)
    }

    private var summaryText: String {
        store.items.isEmpty ? "还没有导入歌曲" : "\(store.items.count) 首 · \(sizeText)"
    }

    var body: some View {
        NavigationStack {
            List {
                if songs.isEmpty {
                    emptySection
                } else {
                    songsSection
                }
            }
            .listStyle(.insetGrouped)
            .beansScrollContentBackgroundHidden()
            .navigationTitle("本地歌曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !songs.isEmpty {
                        Button(isSelecting ? "取消" : "选择") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isSelecting.toggle()
                                if !isSelecting { selected.removeAll() }
                            }
                        }
                    }
                    Menu {
                        Button {
                            showDocPicker = true
                        } label: {
                            Label("从文件导入", systemImage: "doc.badge.plus")
                        }
                        Button {
                            showDownloadPicker = true
                        } label: {
                            Label("从已下载歌曲导入", systemImage: "arrow.down.circle")
                        }
                        Divider()
                        Menu {
                            ForEach(LocalSongSort.allCases) { option in
                                Button {
                                    sortRaw = option.rawValue
                                } label: {
                                    if option == sort {
                                        Label(option.title, systemImage: "checkmark")
                                    } else {
                                        Text(option.title)
                                    }
                                }
                            }
                        } label: {
                            Label("排序：\(sort.title)", systemImage: "arrow.up.arrow.down")
                        }
                        if !songs.isEmpty {
                            Divider()
                            Button {
                                cleanDuplicates()
                            } label: {
                                let dup = store.duplicateCount
                                Label(
                                    dup > 0 ? "清理重复歌曲（\(dup) 首）" : "清理重复歌曲",
                                    systemImage: "square.on.square.dashed"
                                )
                            }
                            Button(role: .destructive) {
                                showDeleteAllConfirm = true
                            } label: {
                                Label("全部删除", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    selectionBar
                }
            }
            .sheet(isPresented: $showDocPicker) {
                LocalSongDocumentPicker { urls in
                    Task { await importExternal(urls) }
                }
            }
            .fullScreenCover(isPresented: $showPlayer) {
                PlayerView(isPresented: $showPlayer)
                    .environmentObject(favorites)
                    .environmentObject(player)
                    .environmentObject(player.clock)
                    .environmentObject(auth)
                    .environmentObject(theme)
            }
            .sheet(isPresented: $showDownloadPicker) {
                DownloadedSongsPicker { urls in
                    Task { await importFromDownloads(urls) }
                }
            }
            .confirmationDialog(
                "从本地歌曲里删除这首？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { item in
                Button("删除", role: .destructive) {
                    deleteItems([item])
                    ToastCenter.shared.show("已删除「\(item.title)」")
                    deleteTarget = nil
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            } message: { item in
                Text("只从本地歌曲里移除，不会影响下载管理里的原始文件。")
            }
            .confirmationDialog(
                "全部删除 \(store.items.count) 首本地歌曲？",
                isPresented: $showDeleteAllConfirm,
                titleVisibility: .visible
            ) {
                Button("全部删除", role: .destructive) {
                    deleteAllItems()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后这些文件就不再占空间了，下载管理里的文件不受影响。")
            }
        }
    }

    // MARK: - 内容

    private var emptySection: some View {
        Section {
            VStack(spacing: 14) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.secondary)
                Text("本地歌曲是离线曲库")
                    .font(BeansFont.appFont(16, .semibold))
                Text("把音乐文件导进来，听的时候直接用本机文件，不联网、不缓存。\n可以从「文件」导入，也可以从已经下好的歌里挑。")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button {
                        showDocPicker = true
                    } label: {
                        Label("从文件导入", systemImage: "doc.badge.plus")
                            .font(BeansFont.appFont(13, .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.beansAmber.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        showDownloadPicker = true
                    } label: {
                        Label("从已下载导入", systemImage: "arrow.down.circle")
                            .font(BeansFont.appFont(13, .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
        } footer: {
            Text("播放页里正常下载的歌不会自动进本地歌曲，需要自己在这里导入。")
        }
    }

    private var songsSection: some View {
        Section {
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, item in
                row(item, index: index)
            }
        } header: {
            Text(summaryText)
        } footer: {
            Text("排序：\(sort.title)。长按列表外的「选择」可以批量删除。")
        }
    }

    @ViewBuilder
    private func row(_ item: LocalSongItem, index: Int) -> some View {
        let isPlaying = player.currentSong?.localFilePath == store.fileURL(for: item).path
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(selected.contains(item.id) ? Color.beansAmber : Color.secondary)
            }
            Button {
                if isSelecting {
                    toggleSelection(item)
                } else {
                    play(from: index)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isPlaying && player.isPlaying ? "waveform" : "music.note")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isPlaying ? Color.beansAmber : Color.secondary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(BeansFont.appFont(15, .medium))
                            .foregroundStyle(isPlaying ? Color.beansAmber : Color.primary)
                            .lineLimit(1)
                        Text("\(item.displayArtist) · \(timeText(item.duration))")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isSelecting {
                Menu {
                    Button {
                        play(from: index)
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    }
                    Button(role: .destructive) {
                        deleteTarget = item
                    } label: {
                        Label("从本地歌曲删除", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
            }
        }
        .contextMenu {
            Button(role: .destructive) {
                deleteTarget = item
            } label: {
                Label("从本地歌曲删除", systemImage: "trash")
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Button {
                if selected.count == songs.count {
                    selected.removeAll()
                } else {
                    selected = Set(songs.map(\.id))
                }
            } label: {
                Text(selected.count == songs.count ? "取消全选" : "全选")
                    .font(BeansFont.appFont(13, .medium))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Button(role: .destructive) {
                deleteSelected()
            } label: {
                Label("删除所选（\(selected.count)）", systemImage: "trash")
                    .font(BeansFont.appFont(13, .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        (selected.isEmpty ? Color.secondary.opacity(0.15) : Color.red.opacity(0.16)),
                        in: Capsule()
                    )
                    .foregroundStyle(selected.isEmpty ? Color.secondary : Color.red)
            }
            .buttonStyle(.plain)
            .disabled(selected.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    // MARK: - 动作

    private func toggleSelection(_ item: LocalSongItem) {
        if selected.contains(item.id) {
            selected.remove(item.id)
        } else {
            selected.insert(item.id)
        }
    }

    private func deleteSelected() {
        let targets = store.items.filter { selected.contains($0.id) }
        deleteItems(targets)
        ToastCenter.shared.show("已删除 \(targets.count) 首")
        selected.removeAll()
        isSelecting = false
    }

    /// 删掉的正好是正在播的本地歌曲：从剩下的本地歌曲里随机挑一首接着放，
    /// 别让已经删掉的文件还在响。
    private func deleteItems(_ removed: [LocalSongItem]) {
        guard !removed.isEmpty else { return }
        let removedPaths = Set(removed.map { store.fileURL(for: $0).path })
        let playingPath = player.currentSong?.localFilePath
        let wasPlayingDeleted = playingPath.map { removedPaths.contains($0) } ?? false
        for item in removed { store.delete(item) }
        if wasPlayingDeleted {
            playRandomLocalSong()
        }
    }

    private func deleteAllItems() {
        let hadLocalPlaying = player.currentSong?.localFilePath != nil
        store.deleteAll()
        selected.removeAll()
        isSelecting = false
        if hadLocalPlaying, player.isPlaying { player.togglePlayPause() }
        ToastCenter.shared.show("本地歌曲已清空")
    }

    private func playRandomLocalSong() {
        let remaining = songs
        guard !remaining.isEmpty else {
            if player.isPlaying { player.togglePlayPause() }
            ToastCenter.shared.show("本地歌曲已删空，播放已停止")
            return
        }
        let index = Int.random(in: 0..<remaining.count)
        player.play(songs: remaining.map { store.song(for: $0) }, startAt: index)
        ToastCenter.shared.show("原歌曲已删除，随机播放《\(remaining[index].title)》")
    }

    private func play(from index: Int) {
        let list = songs
        guard list.indices.contains(index) else { return }
        player.play(songs: list.map { store.song(for: $0) }, startAt: index)
        // 直接进正常播放页，返回时回到本地歌曲目录
        showPlayer = true
    }

    private func importExternal(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        ToastCenter.shared.show("正在导入…")
        let outcome = await store.importExternal(urls: urls)
        reportImport(outcome)
    }

    private func importFromDownloads(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let outcome = await store.importDownloaded(urls: urls)
        reportImport(outcome)
    }

    private func reportImport(_ outcome: (added: Int, skipped: Int, failed: Int)) {
        var parts: [String] = []
        if outcome.added > 0 { parts.append("已导入 \(outcome.added) 首") }
        if outcome.skipped > 0 { parts.append("跳过 \(outcome.skipped) 首重复") }
        if outcome.failed > 0 { parts.append("\(outcome.failed) 首失败") }
        if parts.isEmpty {
            ToastCenter.shared.show("没有可导入的歌曲")
        } else {
            ToastCenter.shared.show(parts.joined(separator: "，"))
        }
    }

    private func cleanDuplicates() {
        let removed = store.removeDuplicates()
        if removed > 0 {
            ToastCenter.shared.show("已清理 \(removed) 首重复歌曲")
        } else {
            ToastCenter.shared.show("没有重复歌曲")
        }
    }

    private func timeText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

}

// MARK: - 文件选择器（系统 asCopy：选完文件已经在沙盒里，省掉权限问题）

struct LocalSongDocumentPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff, .item]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = true
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: LocalSongDocumentPicker
        init(_ parent: LocalSongDocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !urls.isEmpty else { return }
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}
    }
}

// MARK: - 从已下载歌曲里挑

/// 下载目录里的音频文件多选清单，选完交给本地歌曲复制一份。
struct DownloadedSongsPicker: View {
    @Environment(\.dismiss) private var dismiss

    let onConfirm: ([URL]) -> Void

    @State private var files: [URL] = []
    @State private var selected: Set<URL> = []

    private var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansDownloads", isDirectory: true)
    }

    private static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aif", "aiff", "alac", "caf", "ogg", "opus"]

    var body: some View {
        NavigationStack {
            List {
                if files.isEmpty {
                    Section {
                        Text("下载管理里还没有歌曲，先去播放页下载几首吧。")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(files, id: \.self) { url in
                            Button {
                                toggle(url)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selected.contains(url) ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 19))
                                        .foregroundStyle(selected.contains(url) ? Color.beansAmber : Color.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text((url.lastPathComponent as NSString).deletingPathExtension)
                                            .font(BeansFont.appFont(14, .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(sizeText(url))
                                            .font(BeansFont.appFont(11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("已下载 \(files.count) 首")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .beansScrollContentBackgroundHidden()
            .navigationTitle("从已下载导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(selected.count == files.count && !files.isEmpty ? "全不选" : "全选") {
                        if selected.count == files.count {
                            selected.removeAll()
                        } else {
                            selected = Set(files)
                        }
                    }
                    .disabled(files.isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        let picked = files.filter { selected.contains($0) }
                        onConfirm(picked)
                        dismiss()
                    } label: {
                        Text("导入所选（\(selected.count)）")
                            .font(BeansFont.appFont(14, .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(selected.isEmpty)
                }
            }
            .onAppear(perform: reload)
        }
    }

    private func toggle(_ url: URL) {
        if selected.contains(url) {
            selected.remove(url)
        } else {
            selected.insert(url)
        }
    }

    private func sizeText(_ url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int64) ?? 0
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private func reload() {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            files = []
            return
        }
        files = contents
            .filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}