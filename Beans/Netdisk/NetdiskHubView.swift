import SwiftUI
import Combine

/// 网盘首页：所有分享合成一套，「视频」「音频」两个文件夹。
/// 不再一条分享一页，贴进来就自动归到对应文件夹里。
struct NetdiskHubView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = WeiyunShareStore.shared
    @ObservedObject private var downloader = NetdiskDownloader.shared
    @StateObject private var model = NetdiskHubModel()
    @State private var showAdd = false
    @State private var showManage = false
    /// 来源分享默认折叠，展开才一条条列
    @State private var sharesExpanded = false

    private var downloadingCount: Int { downloader.downloading.count }

    private var downloadSubtitle: String {
        if downloader.records.isEmpty && downloadingCount == 0 { return "还没有下载过东西" }
        var parts: [String] = []
        if !downloader.records.isEmpty {
            parts.append("已下载 \(downloader.records.count) 个")
            if !downloader.totalSizeText.isEmpty { parts.append(downloader.totalSizeText) }
        }
        if downloadingCount > 0 { parts.append("\(downloadingCount) 个正在下载") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            List {
                if store.shares.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "link.badge.plus")
                                .font(.system(size: 38, weight: .light))
                                .foregroundStyle(.secondary)
                            Text("还没有添加过分享")
                                .font(BeansFont.appFont(15, .semibold))
                            Text("点右上角「＋」把微云分享链接贴一次，\n视频和音频会自动分好，以后不用再粘。")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 26)
                    }
                } else {
                    Section {
                        entryRow(title: "视频", count: model.videoFiles.count, icon: "film.fill", isVideo: true)
                        entryRow(title: "音频", count: model.audioFiles.count, icon: "music.note.list", isVideo: false)
                    } footer: {
                        footer
                    }

                    Section {
                        NavigationLink {
                            NetdiskDownloadManagerView()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .background(Color.orange, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("下载管理")
                                        .font(BeansFont.appFont(15, .semibold))
                                    Text(downloadSubtitle)
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                if downloadingCount > 0 {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                    }

                    if !store.shares.isEmpty {
                        Section {
                            if sharesExpanded {
                                ForEach(store.shares) { share in
                                    shareRow(share)
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            Button(role: .destructive) {
                                                remove(share)
                                            } label: {
                                                Label("删除", systemImage: "trash")
                                            }
                                        }
                                }
                            }
                        } header: {
                            Button {
                                BeansHaptics.select()
                                withAnimation(.easeInOut(duration: 0.2)) { sharesExpanded.toggle() }
                            } label: {
                                HStack(spacing: 6) {
                                    Text("来源分享")
                                        .font(BeansFont.appFont(11))
                                    Text("\(store.shares.count) 条")
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Image(systemName: sharesExpanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("网盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                        .font(BeansFont.appFont(14))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showAdd = true } label: { Label("添加分享", systemImage: "plus") }
                        Button { showManage = true } label: { Label("管理分享", systemImage: "trash") }
                        Divider()
                        Button {
                            Task { await model.syncAll(full: true) }
                        } label: { Label("全量重扫（云端变了才用）", systemImage: "arrow.clockwise") }
                        Button {
                            Task { await model.syncAll(full: false) }
                        } label: { Label("同步（接着上次）", systemImage: "arrow.triangle.2.circlepath") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
            }
            .task { await model.start() }
            .sheet(isPresented: $showAdd) {
                // 只扫刚加的这一条：不再把已有的全重扫一遍（那样又慢又容易被微云限流）
                WeiyunAddSheet(onAdded: { key in
                    Task { await model.syncOne(shareKey: key) }
                })
            }
            .sheet(isPresented: $showManage) {
                NetdiskShareManageView()
                    // 管理页里删掉的分享，回来要立刻从「视频 / 音频」里消失
                    .onDisappear { model.reloadFromCache() }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 5) {
            if model.syncing {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text(model.progress.isEmpty ? "正在同步…" : model.progress)
                        .font(BeansFont.appFont(11))
                }
            } else if let last = model.lastSyncText {
                Text(last)
                    .font(BeansFont.appFont(11))
            } else {
                Text("按扩展名自动分好，mkv、ape 这类机内播不了的先不列。")
                    .font(BeansFont.appFont(11))
                if let stats = model.statsText {
                    Text(stats)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(.secondary)
                }
            }
            if let error = model.errorText, !error.isEmpty {
                Text(error)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(.red)
            }
        }
    }

    private func shareRow(_ share: WeiyunShare) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "cloud.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(share.title)
                    .font(BeansFont.appFont(13))
                    .lineLimit(1)
                Text("\(store.cachedFiles(share.key).count) 个文件")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button {
                BeansHaptics.tap()
                Task { await model.syncOne(shareKey: share.key) }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .disabled(model.syncing)
        }
    }

    private func remove(_ share: WeiyunShare) {
        store.remove(share.key)
        store.clearScan(share.key)
        store.clearProgress(share.key)
        NetdiskSearchIndex.shared.invalidate()
        model.reloadFromCache()
        ToastCenter.shared.show("已移出「\(share.title)」，微云里的文件没动")
    }

    private func entryRow(title: String, count: Int, icon: String, isVideo: Bool) -> some View {
        HStack(spacing: 8) {
            NavigationLink {
                NetdiskFileListView(title: title, isVideo: isVideo, model: model)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 16))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(BeansFont.appFont(15, .semibold))
                        Text(count > 0 ? "\(count) 个" : (model.syncing ? "正在读…" : "暂时没有"))
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
            }

            Button {
                BeansHaptics.tap()
                Task { await model.syncAll(full: false) }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(8)
            }
            .buttonStyle(.plain)
            .disabled(model.syncing)
        }
    }
}

/// 分享管理：只删本地记录，不动微云里的文件
struct NetdiskShareManageView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = WeiyunShareStore.shared
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.shares) { share in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(share.title)
                            .font(BeansFont.appFont(14, .semibold))
                        Text(share.link)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .onDelete { indexSet in
                    let keys = indexSet.map { store.shares[$0].key }
                    for key in keys {
                        store.remove(key)
                        store.clearScan(key)
                        store.clearProgress(key)
                    }
                    NetdiskSearchIndex.shared.invalidate()
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("管理分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                        .font(BeansFont.appFont(14))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAdd) {
                WeiyunAddSheet(onAdded: { _ in NetdiskSearchIndex.shared.invalidate() })
            }
            .safeAreaInset(edge: .bottom) {
                Text("左滑删除。只删本地这条记录，不会动你微云里的文件。")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
        }
    }
}

/// 视频 / 音频的清单：排序、搜索、播放、下载、导出
struct NetdiskFileListView: View {
    let title: String
    let isVideo: Bool
    @ObservedObject var model: NetdiskHubModel

    @ObservedObject private var player = NetdiskPlayer.shared
    @ObservedObject private var downloader = NetdiskDownloader.shared
    @State private var search = ""
    @State private var videoTarget: VideoTarget?
    @State private var showPlayer = false
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var shareItems: [URL] = []
    @State private var showShare = false

    private var files: [NetdiskFile] { isVideo ? model.videoFiles : model.audioFiles }

    private var filtered: [NetdiskFile] {
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return files }
        return files.filter { file in
            NetdiskNaming.displayName(file.name).localizedCaseInsensitiveContains(keyword)
                || (model.artists[file.id] ?? "").localizedCaseInsensitiveContains(keyword)
        }
    }

    var body: some View {
        List {
            ForEach(filtered) { file in
                Button {
                    if selecting {
                        BeansHaptics.tap()
                        toggle(file.id)
                    } else {
                        BeansHaptics.tap()
                        open(file)
                    }
                } label: {
                    row(file)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button {
                        downloader.download(file)
                    } label: { Label("下载", systemImage: "arrow.down.circle") }
                        .tint(.blue)

                    Button {
                        model.export(file)
                    } label: { Label("导出", systemImage: "square.and.arrow.up") }
                        .tint(.green)
                }
                .contextMenu {
                    Button { open(file) } label: { Label("播放", systemImage: "play.fill") }
                    Button { downloader.download(file) } label: { Label("下载到本机", systemImage: "arrow.down.circle") }
                    Button { model.export(file) } label: { Label("导出 / 分享", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜歌名或歌手")
        .navigationTitle("\(title)（\(files.count)）")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 14) {
                    Button(selecting ? "完成" : "选择") {
                        selecting.toggle()
                        if !selecting { selected.removeAll() }
                    }
                    .font(BeansFont.appFont(14))

                    Menu {
                        ForEach(NetdiskSort.allCases) { item in
                            Button {
                                model.sort = item
                                model.rebuild()
                            } label: {
                                Label(item.title, systemImage: model.sort == item ? "checkmark" : "")
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack(spacing: 12) {
                    Button {
                        let all = filtered.map(\.id)
                        selected = selected.count == all.count ? [] : Set(all)
                    } label: {
                        Text(selected.count == filtered.count ? "取消全选" : "全选")
                            .font(BeansFont.appFont(13))
                    }
                    Spacer()
                    Button {
                        let picked = filtered.filter { selected.contains($0.id) }
                        downloader.download(picked)
                    } label: {
                        Label("下载", systemImage: "arrow.down.circle").font(BeansFont.appFont(13))
                    }
                    .disabled(selected.isEmpty)
                    Spacer()
                    Button {
                        batchExport()
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up").font(BeansFont.appFont(13))
                    }
                    .disabled(selected.isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .overlay {
            if files.isEmpty {
                Text(model.syncing ? "正在读网盘…" : "这里还没有东西")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(.secondary)
            } else if filtered.isEmpty {
                Text("没搜到")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showPlayer) {
            NetdiskPlayerSheet()
        }
        .fullScreenCover(item: $videoTarget) { target in
            NetdiskVideoScreen(playlist: target.playlist, startID: target.id)
        }
        .sheet(item: $model.exportItem) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: shareItems)
        }
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    /// 批量导出：先把选中的都下到本机再一起分享，没下过的下完再弹面板
    private func batchExport() {
        let picked = filtered.filter { selected.contains($0.id) }
        guard !picked.isEmpty else { return }
        guard LicenseGate.allowDownload() else { return }
        Task {
            var urls: [URL] = []
            for file in picked {
                if let existing = downloader.downloadedFile(named: file.name) {
                    urls.append(existing)
                    continue
                }
                if let url = try? await NetdiskStore.shared.playbackURL(for: file) {
                    var headers = NetdiskConfigStore.shared.snapshot.headers(defaultUA: XunleiClient.webUA)
                    for (key, value) in await NetdiskStore.shared.extraHeaders(for: file) {
                        headers[key] = value
                    }
                    if let local = try? await NetdiskDownloader.shared.save(url: url, fileName: file.name, headers: headers) {
                        urls.append(local)
                    }
                }
            }
            guard !urls.isEmpty else {
                ToastCenter.shared.show("导出失败，稍后再试")
                return
            }
            shareItems = urls
            showShare = true
        }
    }

    private func row(_ file: NetdiskFile) -> some View {
        HStack(spacing: 10) {
            if selecting {
                Image(systemName: selected.contains(file.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(file.id) ? Color.accentColor : Color.secondary)
            }
            Image(systemName: file.iconName)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(NetdiskNaming.displayName(file.name))
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    let artist = model.artists[file.id] ?? ""
                    if !artist.isEmpty {
                        Text(artist)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(file.sizeText)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(.secondary)
                    if downloader.downloading.contains(file.id) {
                        Text("下载中 \(Int(((downloader.progress[file.id] ?? 0) * 100).rounded()))%")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.accentColor)
                    } else if downloader.done.contains(file.id) {
                        Text("已下载")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(.green)
                    }
                }
                if downloader.downloading.contains(file.id) {
                    ProgressView(value: downloader.progress[file.id] ?? 0)
                        .tint(Color.accentColor)
                        .padding(.top, 1)
                }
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

    private func open(_ file: NetdiskFile) {
        if file.isVideo {
            videoTarget = VideoTarget(id: file.id, playlist: filtered)
        } else {
            player.play(files: filtered, startAt: file.id)
            showPlayer = true
        }
    }
}

enum NetdiskSort: String, CaseIterable, Identifiable {
    case name
    case artist
    case date

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "歌名"
        case .artist: return "歌手"
        case .date: return "时间"
        }
    }

    static func from(_ raw: String) -> NetdiskSort {
        NetdiskSort(rawValue: raw) ?? .name
    }
}

/// 合并后的网盘状态：所有分享的音频/视频合成一套，负责同步、排序、导出
@MainActor
final class NetdiskHubModel: ObservableObject {
    @Published var videoFiles: [NetdiskFile] = []
    @Published var audioFiles: [NetdiskFile] = []
    @Published var artists: [String: String] = [:]
    @Published var syncing = false
    @Published var progress = ""
    @Published var lastSyncText: String?
    /// 统计口径的明细，比如「共 1494 个文件：重复 61、格式不支持 43、名字乱 13」
    @Published var statsText: String?
    @Published var errorText: String?
    @Published var exportItem: NetdiskExportItem?
    @Published var sort: NetdiskSort = .name {
        didSet { rebuild() }
    }

    private var all: [WeiyunCachedFile] = []
    private let scanner = WeiyunScanner()
    private var cancellables = Set<AnyCancellable>()

    init() {
        scanner.$progress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in
                guard let self, !text.isEmpty else { return }
                self.progress = text
            }
            .store(in: &cancellables)
    }

    /// 进页面：先按本地索引显示，什么都没有才自动同步一次
    func start() async {
        _ = await NetdiskConfigStore.shared.current()
        let configured = NetdiskSort.from(NetdiskConfigStore.shared.snapshot.defaultSort)
        if sort != configured { sort = configured } else { rebuild() }
        reloadFromCache()
        if all.isEmpty && !WeiyunShareStore.shared.shares.isEmpty {
            await syncAll(full: false)
        }
    }

    func reloadFromCache() {
        var merged: [WeiyunCachedFile] = []
        var seenId = Set<String>()
        var seenContent = Set<String>()
        for share in WeiyunShareStore.shared.shares {
            for file in WeiyunShareStore.shared.cachedFiles(share.key) {
                guard seenId.insert(file.id).inserted else { continue }
                // 名字完全一样、大小也一样的，只留一个（0 大小的不参与，免得误合并）
                if file.size > 0 {
                    let key = "\(file.name.lowercased())#\(file.size)"
                    if !seenContent.insert(key).inserted { continue }
                }
                merged.append(file)
            }
        }
        all = merged

        // 各条分享加起来会重复（同一个文件被多条分享收录），也会混进 mkv/ape 这类播不了的，
        // 所以首页数字一定小于「来源分享」那一列的合计，这里把差额摊开说清楚
        let totalFiles = WeiyunShareStore.shared.shares.reduce(0) { $0 + WeiyunShareStore.shared.cachedFiles($1.key).count }
        let duplicated = max(0, totalFiles - merged.count)
        let unplayable = merged.filter { $0.netdiskFile.isUnplayableMedia }.count
        let garbage = NetdiskConfigStore.shared.snapshot.dropBadNames
            ? merged.filter { NetdiskNaming.isGarbage($0.name) }.count
            : 0
        var parts: [String] = ["共 \(totalFiles) 个文件"]
        if duplicated > 0 { parts.append("重复 \(duplicated)") }
        if unplayable > 0 { parts.append("格式不支持 \(unplayable)") }
        if garbage > 0 { parts.append("名字乱 \(garbage)") }
        statsText = parts.count > 1 ? parts.joined(separator: "，") : nil

        rebuild()
    }

    func rebuild() {
        var list = all
        if NetdiskConfigStore.shared.snapshot.dropBadNames {
            list = list.filter { !NetdiskNaming.isGarbage($0.name) }
        }
        var map: [String: String] = [:]
        for file in list {
            map[file.id] = NetdiskNaming.artist(fileName: file.name, folderName: file.folderName)
        }
        artists = map

        let mapped = list.map { $0.netdiskFile }
        let videos = mapped.filter { $0.isVideo }.sorted(by: order)
        let audios = mapped.filter { $0.isAudio }.sorted(by: order)
        videoFiles = videos
        audioFiles = audios
    }

    private func order(_ lhs: NetdiskFile, _ rhs: NetdiskFile) -> Bool {
        switch sort {
        case .name:
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        case .artist:
            return NetdiskNaming.isOrderedBefore(
                (artists[lhs.id] ?? "", lhs.name),
                (artists[rhs.id] ?? "", rhs.name)
            )
        case .date:
            return (lhs.modified ?? .distantPast) > (rhs.modified ?? .distantPast)
        }
    }

    /// 同步：默认接着上次没扫完的继续；full = true 才从根目录全量重来
    func syncAll(full: Bool) async {
        guard !syncing else { return }
        let shares = WeiyunShareStore.shared.shares
        guard !shares.isEmpty else { return }
        syncing = true
        errorText = nil
        _ = await NetdiskConfigStore.shared.current()

        for (index, share) in shares.enumerated() {
            progress = "正在同步「\(share.title)」（\(index + 1)/\(shares.count)）"
            await scanner.scan(shareKey: share.key, full: full)
            if let error = scanner.errorText, !error.isEmpty { errorText = error }
            reloadFromCache()
        }

        progress = ""
        syncing = false
        lastSyncText = "已存 \(videoFiles.count) 个视频、\(audioFiles.count) 个音频"
        BeansLogger.shared.log("网盘：同步完成，视频 \(videoFiles.count) 个、音频 \(audioFiles.count) 个", level: .info)
    }

    /// 只同步一条分享（新加的那条、或者某一条单独重扫）
    func syncOne(shareKey: String, full: Bool = false) async {
        guard !syncing else { return }
        guard let share = WeiyunShareStore.shared.share(for: shareKey) else { return }
        syncing = true
        errorText = nil
        _ = await NetdiskConfigStore.shared.current()
        progress = "正在同步「\(share.title)」"
        await scanner.scan(shareKey: shareKey, full: full)
        if let error = scanner.errorText, !error.isEmpty { errorText = error }
        reloadFromCache()
        progress = ""
        syncing = false
        lastSyncText = "已存 \(videoFiles.count) 个视频、\(audioFiles.count) 个音频"
    }

    /// 导出：先取到本机，再交给系统分享面板自己选存哪、发给谁
    func export(_ file: NetdiskFile) {
        Task {
            do {
                let local = try await NetdiskDownloader.shared.localCopy(of: file)
                exportItem = NetdiskExportItem(url: local)
            } catch {
                ToastCenter.shared.show("导出失败：\(error.localizedDescription)")
            }
        }
    }
}

struct NetdiskExportItem: Identifiable {
    let id = UUID()
    let url: URL
}
