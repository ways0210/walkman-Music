import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 本地歌曲整页

/// 「我的」页 → 本地歌曲：整页的离线曲库。
/// 支持从外部文件导入、从已下载歌曲导入（都支持单首和多选批量），
/// 支持按歌曲名 / 歌手名 / 导入时间排序，删除支持单首和全部（不用左右滑动）。
struct LocalSongsView: View {
    @Environment(\.dismiss) private var dismiss
    /// 这里不直接观察 player：它每 0.18 秒发一次播放进度，几百首的列表会被拖着一直重算
    private var player: PlayerManager? { PlayerManager.shared }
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
    @State private var renameTarget: LocalSongItem?
    @State private var renameText = ""
    @State private var infoTarget: LocalSongItem?
    /// 剪铃声：长按菜单里点了「剪为铃声」就把它带进面板
    @State private var ringtoneTarget: LocalSongItem?
    @ObservedObject private var metaStore = LocalSongMetaStore.shared
    /// 只看「当前哪首 / 在不在播」，不跟着播放进度重绘整个列表
    @ObservedObject private var nowPlaying = NowPlayingFlag.shared
    /// 这个页面里自己的搜索：只在这个本地列表里筛，跟首页的全局搜索完全分开
    @State private var showLocalSearch = false
    @State private var localSearchText = ""

    private var sort: LocalSongSort { LocalSongSort(rawValue: sortRaw) ?? .importedAt }
    /// 排好序的列表：以前每次 body 重算都要把几百首重新按本地化规则比一遍，
    /// 滚动时等于每帧都在排序，主线程全被这个吃掉了。现在只在歌单或排序变了才重排
    @State private var sortedSongs: [LocalSongItem] = []
    private var songs: [LocalSongItem] { sortedSongs }

    /// 搜索时用这一份；没搜就是全部
    private var displaySongs: [LocalSongItem] {
        let keyword = localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return songs }
        return songs.filter { item in
            item.title.lowercased().contains(keyword)
                || item.displayArtist.lowercased().contains(keyword)
                || item.album.lowercased().contains(keyword)
        }
    }

    /// 正在播的那首本地歌（列表里能对上才有值，对不上就不显示定位按钮）
    private var currentLocalItemID: UUID? {
        guard let key = nowPlaying.key else { return nil }
        return displaySongs.first { store.identityKey(for: $0) == key }?.id
    }

    private var sizeText: String {
        ByteCountFormatter.string(fromByteCount: store.totalSize, countStyle: .file)
    }

    private var summaryText: String {
        store.items.isEmpty ? "还没有导入歌曲" : "\(store.items.count) 首 · \(sizeText)"
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                if showLocalSearch {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                            TextField("搜索本地歌曲、歌手、专辑", text: $localSearchText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(BeansFont.appFont(15))
                            if !localSearchText.isEmpty {
                                Button {
                                    localSearchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if songs.isEmpty {
                    emptySection
                } else if displaySongs.isEmpty {
                    Section {
                        Text("这个列表里没有匹配「\(localSearchText)」的歌")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    songsSection
                }
            }
            .listStyle(.insetGrouped)
            .beansScrollContentBackgroundHidden()
            .overlay(alignment: .bottomTrailing) {
                SongLocatorButton(shows: currentLocalItemID != nil) {
                    guard let id = currentLocalItemID else { return }
                    withAnimation(.easeInOut(duration: 0.28)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
                .padding(.trailing, 20)
                .padding(.bottom, 24)
            }
            }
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
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showLocalSearch.toggle()
                                if !showLocalSearch { localSearchText = "" }
                            }
                        } label: {
                            Label(showLocalSearch ? "收起搜索" : "搜索歌曲", systemImage: "magnifyingglass")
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
            .beansSwipeBack()
            // 底下留一个小播放条，跟歌单、歌手主页那些页面对齐，一抬手就能播/暂停
            .beansDetailMiniPlayer(hidden: isSelecting)
            .onAppear {
                refreshSortedSongs()
                // 进来先按「已下载」的记录把歌名/歌手顺序纠正一次，
                // 以前按反了的那些歌，写真和歌词就都能对上人了
                let fixed = store.repairMetadataFromDownloads()
                if fixed > 0 {
                    ToastCenter.shared.show("已修正 \(fixed) 首歌名/歌手顺序")
                }
            }
            .onChange(of: sortRaw) { _ in refreshSortedSongs() }
            .onChange(of: store.items) { _ in refreshSortedSongs() }
            .sheet(isPresented: $showDocPicker) {
                LocalSongDocumentPicker { urls in
                    Task { await importExternal(urls) }
                }
            }
            .fullScreenCover(isPresented: $showPlayer) {
                if let player {
                    // 和其它入口用同一个播放页容器：转场和下拉关闭都统一，
                    // 也不至于进页面的第一帧自己再排一次版（那一下就是「抖」的来头）
                    BeansNowPlayingPresentation(isPresented: $showPlayer, usesSystemInteractiveDismissal: false) {
                        PlayerView(isPresented: $showPlayer)
                            .environmentObject(favorites)
                            .environmentObject(player)
                            .environmentObject(player.clock)
                            .environmentObject(auth)
                            .environmentObject(theme)
                    }
                }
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
            .alert("重命名", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("歌曲名", text: $renameText)
                Button("保存") { commitRename() }
                Button("取消", role: .cancel) { renameTarget = nil }
            } message: {
                Text("只改本机歌单里显示的名字，文件本身不动。")
            }
            .sheet(item: $infoTarget) { item in
                LocalSongInfoSheet(
                    item: item,
                    fileURL: store.fileURL(for: item),
                    sizeText: fileSizeText(item),
                    coverURL: ArtistPortraitStore.shared.cachedURL(name: item.displayArtist, source: .netease)
                        ?? metaStore.cachedCover(forPath: store.fileURL(for: item).path),
                    durationText: timeText(item.duration)
                )
                .environmentObject(theme)
            }
            .sheet(item: $ringtoneTarget) { item in
                RingtoneMakerSheet(
                    request: RingtoneRequest(
                        url: store.fileURL(for: item),
                        title: item.title,
                        artist: item.displayArtist
                    )
                )
                .environmentObject(theme)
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
            ForEach(Array(displaySongs.enumerated()), id: \.element.id) { index, item in
                row(item, index: index)
                    .id(item.id)
            }
        } header: {
            Text(showLocalSearch && !localSearchText.isEmpty ? "找到 \(displaySongs.count) 首" : summaryText)
        } footer: {
            Text("排序：\(sort.title)。长按列表外的「选择」可以批量删除。")
        }
    }

    @ViewBuilder
    private func row(_ item: LocalSongItem, index: Int) -> some View {
        let isPlaying = nowPlaying.key == store.identityKey(for: item)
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
                    rowArtwork(item, isPlaying: isPlaying)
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
                    Button {
                        playNext(item)
                    } label: {
                        Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                    }
                    Button {
                        beginRename(item)
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                    Button {
                        infoTarget = item
                    } label: {
                        Label("歌曲信息", systemImage: "info.circle")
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
            Button {
                play(from: index)
            } label: {
                Label("播放", systemImage: "play.fill")
            }
            Button {
                playNext(item)
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                ringtoneTarget = item
            } label: {
                Label("剪为铃声", systemImage: "waveform.badge.plus")
            }
            Button {
                beginRename(item)
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button {
                infoTarget = item
            } label: {
                Label("歌曲信息", systemImage: "info.circle")
            }
            Button(role: .destructive) {
                deleteTarget = item
            } label: {
                Label("从本地歌曲删除", systemImage: "trash")
            }
        }
    }

    /// 左侧图标：有歌手头像用头像，没有就用户专辑封面，都没有才是音符
    @ViewBuilder
    private func rowArtwork(_ item: LocalSongItem, isPlaying: Bool) -> some View {
        let _ = metaStore.revision
        let path = store.fileURL(for: item).path
        let avatar = ArtistPortraitStore.shared.cachedURL(name: item.displayArtist, source: .netease)
        let cover = metaStore.cachedCover(forPath: path)
        if let url = avatar ?? cover {
            CoverImage(url: url, size: 42, cornerRadius: 9)
                .overlay {
                    if isPlaying && nowPlaying.isPlaying {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.beansAmber, lineWidth: 1.4)
                    }
                }
        } else {
            Image(systemName: isPlaying && nowPlaying.isPlaying ? "waveform" : "music.note")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isPlaying ? Color.beansAmber : Color.secondary)
                .frame(width: 42, height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.beansGlassFill)
                )
        }
    }

    private func beginRename(_ item: LocalSongItem) {
        renameText = item.title
        renameTarget = item
    }

    private func commitRename() {
        guard let target = renameTarget else { return }
        store.rename(target, to: renameText)
        renameTarget = nil
        BeansHaptics.tap()
    }

    private func fileSizeText(_ item: LocalSongItem) -> String {
        let path = store.fileURL(for: item).path
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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
        let playingPath = player?.currentSong?.localFilePath
        let wasPlayingDeleted = playingPath.map { removedPaths.contains($0) } ?? false
        for item in removed { store.delete(item) }
        if wasPlayingDeleted {
            playRandomLocalSong()
        }
    }

    private func deleteAllItems() {
        let hadLocalPlaying = player?.currentSong?.localFilePath != nil
        store.deleteAll()
        selected.removeAll()
        isSelecting = false
        if hadLocalPlaying, player?.isPlaying == true { player?.togglePlayPause() }
        ToastCenter.shared.show("本地歌曲已清空")
    }

    private func playRandomLocalSong() {
        let remaining = songs
        guard !remaining.isEmpty else {
            if player?.isPlaying == true { player?.togglePlayPause() }
            ToastCenter.shared.show("本地歌曲已删空，播放已停止")
            return
        }
        let index = Int.random(in: 0..<remaining.count)
        player?.play(songs: remaining.map { store.song(for: $0) }, startAt: index, presentPlayer: false)
        ToastCenter.shared.show("原歌曲已删除，随机播放《\(remaining[index].title)》")
    }

    private func play(from index: Int) {
        let list = displaySongs
        guard list.indices.contains(index) else { return }
        player?.play(songs: list.map { store.song(for: $0) }, startAt: index, presentPlayer: false)
        // 不再自动弹播放页：从本地列表直接跳播放页时，第一帧会先按小尺寸排版再撑开，
        // 看起来就是「跳一下」。现在留在列表里，想听歌点底部播放条进去，一次就位。
    }

    /// 长按 / 菜单里「下一首播放」：插到当前歌后面，不打断正在播的这首
    private func playNext(_ item: LocalSongItem) {
        player?.playNext(store.song(for: item))
        BeansHaptics.tap()
        ToastCenter.shared.show("已安排下一首：\(item.title)")
    }

    /// 只在歌单/排序变化时重排一次，滚动过程中不再重算
    private func refreshSortedSongs() {
        sortedSongs = store.sorted(sort)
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
// MARK: - 本地歌曲信息页

/// 长按本地歌曲 →「歌曲信息」：封面 + 歌曲信息 + 音源信息（对齐网盘歌曲信息页的样子）
struct LocalSongInfoSheet: View {
    let item: LocalSongItem
    let fileURL: URL
    let sizeText: String
    let coverURL: URL?
    let durationText: String

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore

    private var formatText: String {
        let ext = fileURL.pathExtension.lowercased()
        return ext.isEmpty ? "未知" : ext
    }

    private var bitrateText: String {
        guard item.duration > 1 else { return "—" }
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let bytes = (attrs?[.size] as? NSNumber)?.doubleValue ?? 0
        guard bytes > 0 else { return "—" }
        let kbps = Int((bytes * 8 / item.duration / 1000).rounded())
        return "\(kbps)Kbps"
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
                        CoverImage(url: coverURL, size: 168, cornerRadius: 14)
                        Spacer()
                    }
                    .padding(.top, 4)

                    infoCard {
                        infoRow("歌曲", item.title, showChevron: false)
                        catalogLine
                        infoRow("歌手", item.displayArtist, showChevron: false)
                        catalogLine
                        infoRow("专辑", item.album.isEmpty ? "未知专辑" : item.album, showChevron: false)
                        catalogLine
                        infoRow("时长", durationText, showChevron: false)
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
                        infoRow("格式", formatText, showChevron: false)
                        catalogLine
                        infoRow("比特率", bitrateText, showChevron: false)
                        catalogLine
                        infoRow("时长", durationText, showChevron: false)
                        catalogLine
                        infoRow("大小", sizeText, showChevron: false)
                        catalogLine
                        infoRow("文件名", fileURL.lastPathComponent, showChevron: false)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
            .beansScrollIndicatorsHidden()
        }
        .background(Color.beansBackground.ignoresSafeArea())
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

    private func infoRow(_ title: String, _ value: String, showChevron: Bool) -> some View {
        HStack(spacing: 10) {
            Text("\(title)：")
                .font(BeansFont.appFont(14))
                .foregroundStyle(Color.beansSecondary)
            Text(value)
                .font(BeansFont.appFont(14, .medium))
                .foregroundStyle(Color.beansLabel)
                .lineLimit(2)
            Spacer(minLength: 0)
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }
}
