import SwiftUI
import AVFoundation

/// 一条剪好的铃声：`Documents/我的铃声/xxx.m4r`
struct RingtoneItem: Identifiable, Hashable {
    let url: URL
    let name: String
    var id: String { url.standardizedFileURL.path }
}

/// 「我的铃声」的存储层：一个目录，加上增删查。
/// 剪好的 m4r 都放这儿，「文件」App → 随身听 → 我的铃声 里看到的也是同一份，不用另存。
enum RingtoneLibrary {
    static let folderName = "我的铃声"
    /// 老版本存的目录叫「铃声」，换名字后搬过来，别让人以为做的铃声丢了
    static let legacyFolderName = "铃声"

    static var directory: URL {
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent(folderName, isDirectory: true)
    }

    @discardableResult
    static func ensureDirectory() -> URL? {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        migrateLegacy()
        return directory
    }

    private static func migrateLegacy() {
        let manager = FileManager.default
        let root = manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let legacy = root.appendingPathComponent(legacyFolderName, isDirectory: true)
        guard manager.fileExists(atPath: legacy.path) else { return }
        let files = (try? manager.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension.lowercased() == "m4r" {
            var target = directory.appendingPathComponent(file.lastPathComponent)
            var index = 2
            while manager.fileExists(atPath: target.path) {
                let base = file.deletingPathExtension().lastPathComponent
                target = directory.appendingPathComponent("\(base) (\(index)).m4r")
                index += 1
            }
            try? manager.moveItem(at: file, to: target)
        }
        try? manager.removeItem(at: legacy)
    }

    /// 列表：按修改时间倒序，刚做的在最上面
    static func list() -> [RingtoneItem] {
        guard let dir = ensureDirectory() else { return [] }
        let manager = FileManager.default
        let urls = (try? manager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let sorted = urls
            .filter { $0.pathExtension.lowercased() == "m4r" }
            .map { url -> (URL, Date) in
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                return (url, date)
            }
            .sorted { $0.1 > $1.1 }
        return sorted.map { RingtoneItem(url: $0.0, name: $0.0.deletingPathExtension().lastPathComponent) }
    }

    /// 存一份：m4a 直接复制成 m4r（本来就是 AAC，改个扩展名而已，不转码）
    static func save(audio: URL, title: String) -> URL? {
        guard let dir = ensureDirectory() else { return nil }
        let base = sanitize(title)
        var target = dir.appendingPathComponent("\(base).m4r")
        var index = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("\(base) (\(index)).m4r")
            index += 1
        }
        do {
            try FileManager.default.copyItem(at: audio, to: target)
            return target
        } catch {
            return nil
        }
    }

    static func delete(_ item: RingtoneItem) {
        try? FileManager.default.removeItem(at: item.url)
    }

    static func delete(_ items: [RingtoneItem]) {
        for item in items {
            try? FileManager.default.removeItem(at: item.url)
        }
    }

    static func duration(of url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        guard let time = try? await asset.load(.duration) else { return 0 }
        let seconds = time.seconds
        return seconds.isFinite ? seconds : 0
    }

    static func size(of url: URL) -> Int {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize ?? 0
    }

    private static func sanitize(_ text: String) -> String {
        let cleaned = text
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "铃声" : String(cleaned.prefix(40))
    }
}

/// 「我的铃声」页：列表 + 试听 + 单个导出/删除 + 批量导出/删除
struct RingtoneLibraryView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var items: [RingtoneItem] = []
    @State private var durations: [String: Double] = [:]
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var confirmDelete = false
    @State private var player: AVPlayer?
    @State private var playingId: String?

    private var selectedItems: [RingtoneItem] {
        items.filter { selection.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    emptyState
                } else {
                    listContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.beansBackground.ignoresSafeArea())
            .navigationTitle("我的铃声")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                        .font(BeansFont.appFont(14, .medium))
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !items.isEmpty {
                        Button(selecting ? "取消" : "选择") {
                            selecting.toggle()
                            if !selecting { selection.removeAll() }
                        }
                        .font(BeansFont.appFont(14, .medium))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting && !items.isEmpty { batchBar }
            }
        }
        .task {
            reload()
            await loadDurations()
        }
        .onDisappear {
            player?.pause()
            player = nil
            playingId = nil
        }
        .onReceive(Timer.publish(every: 0.3, on: .main, in: .common).autoconnect()) { _ in
            guard let current = player, playingId != nil else { return }
            let seconds = current.currentTime().seconds
            let total = current.currentItem?.duration.seconds ?? 0
            if total.isFinite, total > 0, seconds >= total - 0.1 {
                current.pause()
                player = nil
                playingId = nil
            }
        }
        .confirmationDialog(
            "删掉选中的 \(selection.count) 个铃声？",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) { deleteSelected() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删了就找不回来了，「文件」App 里那份也会一起没。")
        }
    }

    // MARK: - 内容

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bell.slash")
                .font(.system(size: 30))
                .foregroundStyle(Color.beansComment)
            Text("还没做过铃声")
                .font(BeansFont.appFont(14, .semibold))
                .foregroundStyle(Color.beansLabel)
            Text("在本地歌曲或下载管理里长按一首歌，选「剪为铃声」，做完就存在这儿")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
    }

    private var listContent: some View {
        List {
            ForEach(items) { item in
                row(item)
                    .listRowBackground(Color.beansCard)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !selecting {
                            Button(role: .destructive) {
                                delete(item)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ item: RingtoneItem) -> some View {
        HStack(spacing: 10) {
            if selecting {
                Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(selection.contains(item.id) ? Color.beansAmber : Color.beansComment)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                Text(detail(item))
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if selecting {
                    toggle(item)
                } else {
                    play(item)
                }
            }

            if !selecting {
                Image(systemName: playingId == item.id ? "stop.fill" : "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    .onTapGesture { play(item) }

                ShareLink(
                    item: item.url,
                    preview: SharePreview(item.name, image: Image(systemName: "bell"))
                ) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 3)
    }

    private var batchBar: some View {
        HStack(spacing: 14) {
            Button(selection.count == items.count ? "取消全选" : "全选") {
                BeansHaptics.select()
                if selection.count == items.count {
                    selection.removeAll()
                } else {
                    selection = Set(items.map { $0.id })
                }
            }
            .font(BeansFont.appFont(13, .semibold))
            .foregroundStyle(Color.beansLabel)

            Spacer()

            if selection.isEmpty {
                Text("选中要导出或删除的铃声")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
            } else {
                // items 版的 preview 必须按条目给闭包，不能直接塞一个 SharePreview，否则泛型推不出来
                ShareLink(
                    items: selectedItems.map { $0.url },
                    preview: { url in
                        SharePreview(
                            url.deletingPathExtension().lastPathComponent,
                            image: Image(systemName: "bell")
                        )
                    }
                ) {
                    Label("导出 \(selection.count) 个", systemImage: "square.and.arrow.up")
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(Color.beansAmber)
                }
                .buttonStyle(.plain)

                Button {
                    confirmDelete = true
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
    }

    // MARK: - 动作

    private func detail(_ item: RingtoneItem) -> String {
        var parts: [String] = []
        if let seconds = durations[item.id], seconds > 0 {
            parts.append(String(format: "%.1f 秒", seconds))
        } else {
            parts.append("时长读取中")
        }
        let bytes = RingtoneLibrary.size(of: item.url)
        if bytes > 0 {
            parts.append(String(format: "%.0f KB", Double(bytes) / 1024))
        }
        parts.append("m4r")
        return parts.joined(separator: " · ")
    }

    private func reload() {
        items = RingtoneLibrary.list()
    }

    private func loadDurations() async {
        for item in items where durations[item.id] == nil {
            let value = await RingtoneLibrary.duration(of: item.url)
            await MainActor.run { durations[item.id] = value }
        }
    }

    private func toggle(_ item: RingtoneItem) {
        BeansHaptics.select()
        if selection.contains(item.id) {
            selection.remove(item.id)
        } else {
            selection.insert(item.id)
        }
    }

    private func play(_ item: RingtoneItem) {
        BeansHaptics.select()
        if playingId == item.id {
            player?.pause()
            player = nil
            playingId = nil
            return
        }
        player?.pause()
        let next = AVPlayer(url: item.url)
        player = next
        playingId = item.id
        next.play()
    }

    private func delete(_ item: RingtoneItem) {
        RingtoneLibrary.delete(item)
        if playingId == item.id {
            player?.pause()
            player = nil
            playingId = nil
        }
        selection.remove(item.id)
        reload()
    }

    private func deleteSelected() {
        let doomed = selectedItems
        RingtoneLibrary.delete(doomed)
        if let playing = playingId, doomed.contains(where: { $0.id == playing }) {
            player?.pause()
            player = nil
            playingId = nil
        }
        selection.removeAll()
        reload()
    }
}
