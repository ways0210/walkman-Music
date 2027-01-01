import SwiftUI
import UIKit

/// “我的”页里的下载管理：下载设置（命名 / 换源顺序）+ 已下载歌曲。
/// 两块都做成折叠，默认只露标题，避免页面被堆满。
struct DownloadLibraryView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var files: [URL] = []
    @State private var exportItems: [URL] = []
    @State private var showExporter = false
    @State private var showSettingsExpanded = false
    @State private var showSongsExpanded = true
    @State private var showDeleteAllConfirm = false
    @StateObject private var downloadPolicy = DownloadPolicyStore.shared
    @ObservedObject private var center = DownloadCenter.shared
    @AppStorage(DownloadNameOrder.storageKey) private var downloadNameOrder: DownloadNameOrder = .songFirst
    @State private var importingToLocal = false
    /// 剪铃声：长按某个已下载文件后带进面板
    @State private var ringtoneSource: RingtoneRequest?
    @ObservedObject private var localStore = LocalSongStore.shared

    private var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeansDownloads", isDirectory: true)
    }

    private var totalSizeText: String {
        let total = files.reduce(Int64(0)) { partial, url in
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            return partial + size
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private var songsSummary: String {
        files.isEmpty ? "暂无文件" : "\(files.count) 首 · \(totalSizeText)"
    }

    var body: some View {
        BeansNavigationStack {
            List {
                if !center.tasks.isEmpty {
                    tasksSection
                }
                settingsSection
                songsSection
            }
            .listStyle(.insetGrouped)
            .beansScrollContentBackgroundHidden()
            .navigationTitle("下载管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            exportItems = files
                            showExporter = true
                        } label: {
                            Label("全部导出", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            importToLocal(files)
                        } label: {
                            Label("全部导入本地歌曲", systemImage: "internaldrive")
                        }
                        Button {
                            UIPasteboard.general.string = directory.path
                            ToastCenter.shared.show("文件夹路径已复制")
                        } label: {
                            Label("复制文件夹路径", systemImage: "doc.on.doc")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .disabled(files.isEmpty)
                }
            }
            .onAppear(perform: reload)
        }
        .sheet(isPresented: $showExporter, onDismiss: { exportItems = [] }) {
            ShareSheet(items: exportItems)
        }
        .sheet(item: $ringtoneSource) { request in
            RingtoneMakerSheet(request: request)
        }
        .confirmationDialog("确定删除全部已下载歌曲？删掉后要重新下载。", isPresented: $showDeleteAllConfirm, titleVisibility: .visible) {
            Button("全部删除", role: .destructive) { deleteAll() }
            Button("取消", role: .cancel) {}
        }
        .modifier(BeansSheetModifier(detents: [.large], dragIndicator: true))
    }

    // MARK: - 下载任务（前台不再挂浮窗，进度统一看这里）

    private var tasksSection: some View {
        Section {
            ForEach(center.tasks) { task in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: iconName(for: task.status))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(color(for: task.status))
                        Text(task.title)
                            .font(BeansFont.appFont(14, .medium))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(task.status == .downloading ? progressText(task) : task.status.text)
                            .font(BeansFont.appFont(11, .semibold, .monospaced))
                            .foregroundStyle(Color.beansComment)
                    }
                    HStack(spacing: 6) {
                        Text(task.artist.isEmpty ? "未知歌手" : task.artist)
                            .lineLimit(1)
                        Text("·")
                        Text(Self.friendlyQuality(task.qualityLabel))
                        // 完成后的实际音质如果和点的那档一样就不再重复一遍「128k · 128k」
                        if let detail = task.detail, !detail.isEmpty, detail != task.qualityLabel {
                            Text("·")
                            Text(detail).lineLimit(1)
                        }
                    }
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                    if task.status == .downloading {
                        ProgressView(value: task.progress ?? 0)
                            .tint(Color.beansAmber)
                    }
                }
                .padding(.vertical, 4)
                .contextMenu {
                    if task.status == .finished || task.status == .failed {
                        Button(role: .destructive) {
                            center.remove(task)
                        } label: {
                            Label("从列表移除", systemImage: "trash")
                        }
                    }
                }
            }
            if center.hasFinished {
                Button {
                    BeansHaptics.tap()
                    center.clearFinished()
                } label: {
                    Label("清除已完成 / 失败的任务", systemImage: "checkmark.circle")
                        .font(BeansFont.appFont(13))
                }
            }
        } header: {
            HStack {
                Text("下载任务")
                Spacer()
                if center.activeCount > 0 {
                    Text("进行中 \(center.activeCount)")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
            }
        } footer: {
            Text("点下载只会加入队列，进度显示在这一行右侧；下载成功不弹提示，失败才会单独提醒。")
        }
    }

    /// 音质档位说人话：128k 直接标「标准」，别让人对着码率猜
    private static func friendlyQuality(_ label: String) -> String {
        switch label {
        case "128k": return "标准"
        case "320k": return "高品质"
        case "无损 FLAC", "FLAC": return "无损"
        case "FLAC 24 位", "FLAC 24-bit": return "无损 24bit"
        default: return label
        }
    }

    private func iconName(for status: DownloadCenter.Status) -> String {
        switch status {
        case .queued: return "clock"
        case .downloading: return "arrow.down.circle.fill"
        case .finished: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func color(for status: DownloadCenter.Status) -> Color {
        switch status {
        case .queued: return Color.beansComment
        case .downloading: return Color.beansAmber
        case .finished: return .green
        case .failed: return .red
        }
    }

    private func progressText(_ task: DownloadCenter.Item) -> String {
        guard let progress = task.progress else { return "准备中" }
        return "\(Int((progress * 100).rounded()))%"
    }

    // MARK: - 下载设置（折叠）

    private var settingsSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showSettingsExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("文件命名")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansSecondary)
                    Picker("文件命名", selection: $downloadNameOrder) {
                        ForEach(DownloadNameOrder.allCases) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("下载下来的歌会按这个顺序命名，例如「歌名 - 歌手.flac」")
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.beansComment)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 6) {
                    Text("下载换源顺序")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansSecondary)
                    ForEach(downloadPolicy.steps) { step in
                        policyRow(step)
                    }
                    Text("下载先按你要的音质在当前平台试；不行就照上面的顺序一路放宽，谁先给得出地址就用谁。")
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.beansComment)
                }
                .padding(.vertical, 4)
            } label: {
                Label("下载设置", systemImage: "slider.horizontal.3")
                    .font(BeansFont.appFont(14, .semibold))
            }
        }
    }

    private func policyRow(_ step: DownloadPolicyStep) -> some View {
        HStack(spacing: 10) {
            Image(systemName: step.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(Color.beansLabel)
                Text(step.detail)
                    .font(BeansFont.appFont(10))
                    .foregroundStyle(Color.beansComment)
            }
            Spacer(minLength: 6)
            Button {
                BeansHaptics.tap()
                downloadPolicy.move(step, offset: -1)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            Button {
                BeansHaptics.tap()
                downloadPolicy.move(step, offset: 1)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            Toggle("", isOn: Binding(
                get: { downloadPolicy.isEnabled(step) },
                set: { downloadPolicy.setEnabled($0, for: step) }
            ))
            .labelsHidden()
            .tint(Color.beansAmber)
            .scaleEffect(0.82)
        }
    }

    // MARK: - 已下载歌曲（折叠）

    private var songsSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showSongsExpanded) {
                if files.isEmpty {
                    Text("还没有下载的歌曲")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansComment)
                        .padding(.vertical, 8)
                } else {
                    HStack(spacing: 12) {
                        Button {
                            BeansHaptics.tap()
                            exportItems = files
                            showExporter = true
                        } label: {
                            Label("全部导出", systemImage: "square.and.arrow.up")
                                .font(BeansFont.appFont(12, .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.beansAmber)

                        Button {
                            importToLocal(files)
                        } label: {
                            Label(importingToLocal ? "导入中…" : "全部导入本地", systemImage: "internaldrive")
                                .font(BeansFont.appFont(12, .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.beansAmber)
                        .disabled(importingToLocal)

                        Spacer()

                        Button {
                            BeansHaptics.tap()
                            showDeleteAllConfirm = true
                        } label: {
                            Label("全部删除", systemImage: "trash")
                                .font(BeansFont.appFont(12, .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                    }
                    .padding(.vertical, 4)

                    ForEach(files, id: \.self) { url in
                        row(for: url)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    delete(url)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text("已下载歌曲")
                        .font(BeansFont.appFont(14, .semibold))
                    Text(songsSummary)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
            }
        }
    }

    private func row(for url: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
                .frame(width: 30, height: 30)
                .background(Color.beansAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(BeansFont.appFont(14, .medium))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(fileSubtitle(url))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                    if isInLocalSongs(url) {
                        Text("已在本地")
                            .font(BeansFont.appFont(10, .semibold))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.beansAmber.opacity(0.15), in: Capsule())
                    }
                }
            }
            Spacer(minLength: 8)
            Button {
                exportItems = [url]
                showExporter = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                ringtoneSource = makeRingtoneRequest(for: url)
            } label: {
                Label("剪为铃声", systemImage: "waveform.badge.plus")
            }
            Button {
                importToLocal([url])
            } label: {
                Label("导入到本地歌曲", systemImage: "internaldrive")
            }
            Button {
                exportItems = [url]
                showExporter = true
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                delete(url)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    /// 剪铃声用的请求：优先用下载索引里存着的真歌名，索引没有才退回文件名
    private func makeRingtoneRequest(for url: URL) -> RingtoneRequest {
        let entry = DownloadedLibraryIndex.shared.entry(forFileName: url.lastPathComponent)
        return RingtoneRequest(
            url: url,
            title: entry?.name ?? url.deletingPathExtension().lastPathComponent,
            artist: entry?.artist ?? ""
        )
    }

    private func fileSubtitle(_ url: URL) -> String {
        var parts: [String] = []
        let ext = url.pathExtension.uppercased()
        if !ext.isEmpty { parts.append(ext) }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int64 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let date = attrs[.modificationDate] as? Date {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            parts.append(formatter.string(from: date))
        }
        return parts.joined(separator: " · ")
    }

    private func isInLocalSongs(_ url: URL) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent
        if name.isEmpty { return false }
        return localStore.items.contains { item in
            item.fileName == url.lastPathComponent || name.contains(item.title)
        }
    }

    /// 从「下载列表」把文件导进「本地歌曲」：已有的同款同音质不重复，音质更高的直接替换
    private func importToLocal(_ urls: [URL]) {
        guard !urls.isEmpty, !importingToLocal else { return }
        BeansHaptics.tap()
        importingToLocal = true
        let store = LocalSongStore.shared
        Task {
            var added = 0
            var replaced = 0
            var skipped = 0
            var failed = 0
            for url in urls {
                let bitrate = await LocalSongStore.readBitrate(at: url)
                let quality = LocalSongStore.quality(forBitrate: bitrate, fileURL: url)
                do {
                    let outcome = try await store.importOrReplace(source: url, incomingQuality: quality)
                    switch outcome {
                    case .added: added += 1
                    case .replaced: replaced += 1
                    case .skipped: skipped += 1
                    }
                } catch {
                    failed += 1
                }
            }
            importingToLocal = false
            BeansHaptics.success()
            var text = "导入本地：新增 \(added) 首"
            if replaced > 0 { text += "，替换 \(replaced) 首" }
            if skipped > 0 { text += "，跳过 \(skipped) 首" }
            if failed > 0 { text += "，失败 \(failed) 首" }
            ToastCenter.shared.show(text, duration: 2.6)
        }
    }

    private func delete(_ url: URL) {
        BeansHaptics.tap()
        try? FileManager.default.removeItem(at: url)
        reload()
        ToastCenter.shared.show("已删除", duration: 1.5)
    }

    private func deleteAll() {
        BeansHaptics.tap()
        let count = files.count
        for url in files {
            try? FileManager.default.removeItem(at: url)
        }
        reload()
        BeansHaptics.success()
        ToastCenter.shared.show("已删除 \(count) 首")
    }

    private func reload() {
        // 删过歌之后让音质面板的「已下载」标记跟着恢复
        DownloadedLibraryIndex.shared.reload()
        let manager = FileManager.default
        guard let contents = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            files = []
            return
        }
        files = contents
            .filter { !$0.hasDirectoryPath }
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { lhs, rhs in
                let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return left > right
            }
    }
}