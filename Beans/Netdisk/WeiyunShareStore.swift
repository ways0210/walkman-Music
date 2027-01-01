import Foundation

/// 存下来的微云分享（可以存很多条，音频的视频的各管各的）
struct WeiyunShare: Identifiable, Codable, Hashable {
    var key: String
    var link: String
    var title: String
    var addedAt: Date
    var lastOpened: Date?
    var fileCount: Int

    var id: String { key }
}

/// 存下来的「这一条分享扫到过什么」，第二次进来直接显示，不再重新翻文件夹
struct WeiyunCachedFile: Codable, Hashable {
    var id: String
    var name: String
    var size: Int64
    var pdirKey: String
    var modified: Date?
    /// 所在文件夹的名字，用来当歌手（微云里通常一个文件夹一个歌手）
    var folderName: String?
    /// 来自哪条分享（多条分享合并后还能认回去）
    var shareKey: String?

    var netdiskFile: NetdiskFile {
        NetdiskFile(id: id, name: name, isFolder: false, size: size, modified: modified)
    }
}

/// 一条分享「还没扫完」的进度：已经读过的文件夹、还没读的、已经拿到的文件。
/// 断网、退出、被限流打断之后，下次接着往下走，不从头再来。
struct WeiyunScanProgress: Codable {
    var files: [WeiyunCachedFile]
    var doneDirs: [String]
    var pendingDirs: [WeiyunScanTask]
    var startedAt: Date
    var finished: Bool
}

struct WeiyunScanTask: Codable, Hashable {
    var dirKey: String
    var depth: Int
    var name: String
}

/// 分享列表的本地存储
@MainActor
final class WeiyunShareStore: ObservableObject {
    static let shared = WeiyunShareStore()

    private static let storageKey = "beans.weiyun.shares"
    private static let scanKey = "beans.weiyun.scans"
    private static let progressKey = "beans.weiyun.progress"

    @Published var shares: [WeiyunShare] = []
    private var scans: [String: [WeiyunCachedFile]] = [:]
    private var progresses: [String: WeiyunScanProgress] = [:]

    init() {
        load()
    }

    func add(link: String, title: String, fileCount: Int) -> WeiyunShare? {
        guard let key = WeiyunClient.shareKey(from: link) else { return nil }
        var share = WeiyunShare(
            key: key,
            link: link.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title,
            addedAt: Date(),
            lastOpened: nil,
            fileCount: fileCount
        )
        if let index = shares.firstIndex(where: { $0.key == key }) {
            share.addedAt = shares[index].addedAt
            share.lastOpened = shares[index].lastOpened
            if share.fileCount == 0 { share.fileCount = shares[index].fileCount }
            shares[index] = share
        } else {
            shares.insert(share, at: 0)
        }
        persist()
        return share
    }

    func touch(_ key: String) {
        guard let index = shares.firstIndex(where: { $0.key == key }) else { return }
        shares[index].lastOpened = Date()
        persist()
    }

    func updateCount(_ key: String, count: Int) {
        guard let index = shares.firstIndex(where: { $0.key == key }) else { return }
        guard shares[index].fileCount != count else { return }
        shares[index].fileCount = count
        persist()
    }

    func remove(_ key: String) {
        shares.removeAll { $0.key == key }
        persist()
        NetdiskSearchIndex.shared.invalidate()
    }

    func share(for key: String) -> WeiyunShare? {
        shares.first { $0.key == key }
    }

    /// 读缓存：有就直接用，不用再去扫
    func cachedFiles(_ key: String) -> [WeiyunCachedFile] {
        scans[key] ?? []
    }

    func hasCache(_ key: String) -> Bool {
        !(scans[key]?.isEmpty ?? true)
    }

    func saveScan(_ key: String, files: [WeiyunCachedFile]) {
        scans[key] = files
        persistScans()
        updateCount(key, count: files.count)
        for file in files {
            WeiyunClient.shared.remember(fileID: file.id, pdirKey: file.pdirKey, shareKey: key)
        }
        NetdiskSearchIndex.shared.invalidate()
    }

    func clearScan(_ key: String) {
        scans.removeValue(forKey: key)
        persistScans()
    }

    // MARK: - 同步进度（断点续传）

    func progress(_ key: String) -> WeiyunScanProgress? {
        progresses[key]
    }

    func saveProgress(_ key: String, _ progress: WeiyunScanProgress) {
        progresses[key] = progress
        persistProgress()
    }

    func clearProgress(_ key: String) {
        progresses.removeValue(forKey: key)
        persistProgress()
    }

    /// 有没有扫到一半的活
    func hasUnfinished(_ key: String) -> Bool {
        guard let p = progresses[key] else { return false }
        return !p.finished && (!p.pendingDirs.isEmpty || !p.files.isEmpty)
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let list = try? JSONDecoder().decode([WeiyunShare].self, from: data) {
            shares = list
        }
        if let data = UserDefaults.standard.data(forKey: Self.scanKey),
           let stored = try? JSONDecoder().decode([String: [WeiyunCachedFile]].self, from: data) {
            scans = stored
        }
        if let data = UserDefaults.standard.data(forKey: Self.progressKey),
           let stored = try? JSONDecoder().decode([String: WeiyunScanProgress].self, from: data) {
            progresses = stored
        }
        // 重启后把「这个文件属于哪条分享」重新登记一次，否则点开会说没授权
        for (key, files) in scans {
            for file in files {
                WeiyunClient.shared.remember(fileID: file.id, pdirKey: file.pdirKey, shareKey: file.shareKey ?? key)
            }
        }
    }

    private func persistProgress() {
        guard let data = try? JSONEncoder().encode(progresses) else { return }
        UserDefaults.standard.set(data, forKey: Self.progressKey)
    }

    private func persistScans() {
        guard let data = try? JSONEncoder().encode(scans) else { return }
        UserDefaults.standard.set(data, forKey: Self.scanKey)
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(shares) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}