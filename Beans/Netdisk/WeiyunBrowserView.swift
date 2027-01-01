import SwiftUI

/// 一条分享里面的东西：自动分成「视频」「音频」两个入口，各带搜索
struct WeiyunBrowserView: View {
    let share: WeiyunShare
    @StateObject private var scanner = WeiyunScanner()

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WeiyunFileListView(title: "视频", files: scanner.video)
                } label: {
                    entryCard(title: "视频", count: scanner.video.count, icon: "film.fill")
                }
                NavigationLink {
                    WeiyunFileListView(title: "音频", files: scanner.audio)
                } label: {
                    entryCard(title: "音频", count: scanner.audio.count, icon: "music.note.list")
                }
            } footer: {
                if scanner.scanning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(scanner.progress.isEmpty ? "正在读分享…" : scanner.progress)
                            .font(BeansFont.appFont(11))
                    }
                } else {
                    Text("按文件扩展名自动分开，mkv、ape 这类机内播不了的先不列。")
                        .font(BeansFont.appFont(11))
                }
            }

            if let errorText = scanner.errorText {
                Section {
                    Text(errorText)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(.red)
                }
            }

            Section {
                if let updated = scanner.lastSynced {
                    HStack {
                        Text("上次同步")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(updated)
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(share.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    BeansHaptics.tap()
                    Task { await scanner.scan(shareKey: share.key) }
                } label: {
                    if scanner.scanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
                .disabled(scanner.scanning)
            }
        }
        .task {
            await scanner.loadCachedOrScan(shareKey: share.key)
        }
    }

    private func entryCard(title: String, count: Int, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(BeansFont.appFont(15, .semibold))
                Text(count > 0 ? "\(count) 个" : (scanner.scanning ? "正在读…" : "暂时没有"))
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

/// 视频 / 音频 的清单，带层内搜索
struct WeiyunFileListView: View {
    let title: String
    let files: [NetdiskFile]

    @ObservedObject private var player = NetdiskPlayer.shared
    @State private var search = ""
    @State private var showPlayer = false
    @State private var videoTarget: VideoTarget?

    private var filtered: [NetdiskFile] {
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return files }
        return files.filter { $0.name.localizedCaseInsensitiveContains(keyword) }
    }

    var body: some View {
        List {
            ForEach(filtered) { file in
                Button {
                    BeansHaptics.tap()
                    if file.isVideo {
                        videoTarget = VideoTarget(id: file.id, playlist: filtered)
                    } else {
                        player.play(files: filtered, startAt: file.id)
                        showPlayer = true
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: file.iconName)
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name)
                                .font(BeansFont.appFont(14))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text(file.sizeText)
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜名字")
        .navigationTitle("\(title)（\(files.count)）")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if files.isEmpty {
                Text("这里还没有东西")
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
    }
}

struct VideoTarget: Identifiable {
    let id: String
    let playlist: [NetdiskFile]
}

/// 扫一遍分享里的东西；扫过的结果存起来，下次进来直接用，不再重复翻文件夹
@MainActor
final class WeiyunScanner: ObservableObject {
    @Published var video: [NetdiskFile] = []
    @Published var audio: [NetdiskFile] = []
    @Published var scanning = false
    @Published var progress = ""
    @Published var errorText: String?
    @Published var lastSynced: String?
    @Published var failedDirs: [String] = []

    // 这几个上限都从远程配置来，改配置就行，不用重新出包
    private var maxFiles: Int { NetdiskConfigStore.shared.snapshot.syncMaxFiles }
    private var maxDepth: Int { NetdiskConfigStore.shared.snapshot.syncMaxDepth }
    private var maxFolders: Int { NetdiskConfigStore.shared.snapshot.syncMaxFolders }
    /// 这次同步里因为格式、名字被跳过的数量
    private var skippedFormat = 0
    private var skippedName = 0

    /// 有缓存就直接显示，没有才扫
    func loadCachedOrScan(shareKey: String) async {
        WeiyunShareStore.shared.touch(shareKey)
        if applyCache(shareKey) { return }
        await scan(shareKey: shareKey)
    }

    private func applyCache(_ shareKey: String) -> Bool {
        let cached = WeiyunShareStore.shared.cachedFiles(shareKey)
        guard !cached.isEmpty else { return false }
        rebuild(cached)
        lastSynced = "已存下 \(cached.count) 个文件"
        return true
    }

    /// 同步。默认接着上次没扫完的地方继续，已经读过的文件夹不再重复读；
    /// full = true 时丢掉进度，从根目录全量重来（云端内容变了才需要）。
    func scan(shareKey: String, full: Bool = false) async {
        guard !scanning else { return }
        scanning = true
        errorText = nil
        progress = ""
        failedDirs = []
        skippedFormat = 0
        skippedName = 0
        let startedAt = Date()
        if full { WeiyunShareStore.shared.clearProgress(shareKey) }

        var collected: [WeiyunCachedFile] = []
        var seen = Set<String>()
        var doneDirs = Set<String>()
        var queue: [WeiyunScanTask] = []
        var resumeText = ""

        if let saved = WeiyunShareStore.shared.progress(shareKey), !saved.finished {
            // 上次没扫完：已经拿到的、已经读过的全部沿用
            collected = saved.files
            seen = Set(collected.map(\.id))
            doneDirs = Set(saved.doneDirs)
            queue = saved.pendingDirs
            resumeText = "接着上次继续，已存 \(collected.count) 个"
            progress = resumeText
            rebuild(collected)
        } else {
            do {
                let root = try await WeiyunClient.shared.loadRoot(shareKey: shareKey)
                // 根目录下直接放的文件也可能超过 100 个，再用列目录接口翻一遍补全
                var rootFiles = root.files
                if let rootFull = try? await WeiyunClient.shared.listDir(shareKey: shareKey, dirKey: ""),
                   rootFull.files.count > rootFiles.count {
                    rootFiles = rootFull.files
                }
                for file in rootFiles {
                    if let entry = cachedEntry(file, pdirKey: "", folderName: nil, shareKey: shareKey), seen.insert(entry.id).inserted {
                        collected.append(entry)
                    }
                }
                for dir in root.dirs {
                    queue.append(WeiyunScanTask(dirKey: dirKey(from: dir), depth: 1, name: dir.name))
                }
            } catch {
                errorText = error.localizedDescription
            }
        }

        var retryNextTime: [WeiyunScanTask] = []
        var lastPersist = Date.distantPast

        while !queue.isEmpty && collected.count < maxFiles && doneDirs.count < maxFolders {
            let task = queue.removeFirst()
            guard task.depth <= maxDepth, !doneDirs.contains(task.dirKey) else { continue }
            do {
                let content = try await WeiyunClient.shared.listDir(shareKey: shareKey, dirKey: task.dirKey)
                for file in content.files {
                    if let entry = cachedEntry(file, pdirKey: task.dirKey, folderName: task.name, shareKey: shareKey), seen.insert(entry.id).inserted {
                        collected.append(entry)
                    }
                }
                doneDirs.insert(task.dirKey)
                if task.depth < maxDepth {
                    for dir in content.dirs {
                        queue.append(WeiyunScanTask(dirKey: dirKey(from: dir), depth: task.depth + 1, name: dir.name))
                    }
                }
                progress = "已读 \(doneDirs.count) 个文件夹，找到 \(collected.count) 个能播的"
                // 边扫边存，但不用每读一个都写盘（文件多时写盘本身会拖慢），最多两秒存一次
                if Date().timeIntervalSince(lastPersist) > 2 {
                    lastPersist = Date()
                    WeiyunShareStore.shared.saveProgress(shareKey, WeiyunScanProgress(
                        files: collected,
                        doneDirs: Array(doneDirs),
                        pendingDirs: queue + retryNextTime,
                        startedAt: startedAt,
                        finished: false
                    ))
                }
                rebuild(collected)
            } catch {
                failedDirs.append(task.name.isEmpty ? "某个文件夹" : task.name)
                if errorText == nil { errorText = error.localizedDescription }
                // 这次没读成功的，留给下次，不占这次的时间
                retryNextTime.append(task)
            }
        }

        if !collected.isEmpty {
            WeiyunShareStore.shared.saveScan(shareKey, files: collected)
        }
        rebuild(collected)

        if retryNextTime.isEmpty && queue.isEmpty {
            WeiyunShareStore.shared.clearProgress(shareKey)
        } else {
            // 还有没读完的，保留进度，下次继续
            WeiyunShareStore.shared.saveProgress(shareKey, WeiyunScanProgress(
                files: collected,
                doneDirs: Array(doneDirs),
                pendingDirs: queue + retryNextTime,
                startedAt: startedAt,
                finished: false
            ))
        }

        var notes: [String] = ["已存 \(collected.count) 个"]
        var skipped: [String] = []
        if skippedFormat > 0 { skipped.append("格式不支持 \(skippedFormat)") }
        if skippedName > 0 { skipped.append("名字乱 \(skippedName)") }
        if !skipped.isEmpty { notes.append("跳过 \(skipped.joined(separator: "、"))") }
        if !failedDirs.isEmpty { notes.append("失败 \(failedDirs.count) 个文件夹（下次自动补）") }
        if WeiyunShareStore.shared.hasUnfinished(shareKey) { notes.append("还没扫完") }
        lastSynced = notes.joined(separator: "，")
        progress = ""
        scanning = false
    }

    private func rebuild(_ files: [WeiyunCachedFile]) {
        let mapped = files.map { $0.netdiskFile }
        video = mapped.filter { $0.isVideo }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        audio = mapped.filter { $0.isAudio }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func cachedEntry(_ file: NetdiskFile, pdirKey: String, folderName: String? = nil, shareKey: String = "") -> WeiyunCachedFile? {
        guard file.isPlayable else {
            // 是音视频但机内解不了（mkv / ape 之类），单独记一笔，好跟用户交代差在哪
            if file.isUnplayableMedia { skippedFormat += 1 }
            return nil
        }
        // 名字是乱码的不收（远程配置里可以关掉这条）
        if NetdiskConfigStore.shared.snapshot.dropBadNames, NetdiskNaming.isGarbage(file.name) {
            skippedName += 1
            return nil
        }
        return WeiyunCachedFile(
            id: file.id,
            name: file.name,
            size: file.size,
            pdirKey: pdirKey,
            modified: file.modified,
            folderName: folderName,
            shareKey: shareKey.isEmpty ? nil : shareKey
        )
    }

    private func dirKey(from folder: NetdiskFile) -> String {
        folder.id.hasPrefix("dir:") ? String(folder.id.dropFirst(4)) : folder.id
    }
}
