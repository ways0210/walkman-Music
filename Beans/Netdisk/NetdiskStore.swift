import Foundation
import SwiftUI

/// 网盘页面的状态中枢：授权、当前目录、筛选、搜索
@MainActor
final class NetdiskStore: ObservableObject {
    static let shared = NetdiskStore()

    private static let rootsKey = "beans.netdisk.xunlei.roots"

    @Published var authorized: Bool = XunleiClient.shared.isAuthorized
    @Published var loading = false
    @Published var errorText: String?
    @Published var files: [NetdiskFile] = []
    /// 当前所在路径；空表示停在「已选的几个文件夹」这一层
    @Published var path: [NetdiskFile] = []
    @Published var roots: [NetdiskFile] = []
    @Published var rootCandidates: [NetdiskFile] = []
    @Published var pickingRoots = false
    @Published var filter: NetdiskFilter = .all
    @Published var searchText = ""
    /// 是否把 mkv / ape 这类播不了的也列出来
    @Published var showUnplayable = false
    @Published var deviceCode: XunleiDeviceCode?
    @Published var authorizing = false
    @Published var authHint = ""

    private var pollTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?

    init() {
        roots = Self.loadRoots()
        if !roots.isEmpty && !authorized {
            roots = []
        }
    }

    var atRoot: Bool { path.isEmpty }

    var breadcrumb: String {
        if path.isEmpty { return "网盘" }
        return (["网盘"] + path.map(\.name)).joined(separator: " / ")
    }

    /// 屏幕上真正显示的那一批
    var visibleFiles: [NetdiskFile] {
        var list = files
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !keyword.isEmpty {
            list = list.filter { $0.name.lowercased().contains(keyword) }
        }
        if atRoot {
            return list.filter { $0.isFolder || $0.isMedia }
        }
        list = list.filter { file in
            if file.isFolder { return true }
            if !file.isPlayable {
                guard file.isUnplayableMedia && showUnplayable else { return false }
            }
            return filter.matches(file)
        }
        let folders = list.filter { $0.isFolder }
        let rest = list.filter { !$0.isFolder }
        return folders + rest
    }

    var playableInCurrentFolder: [NetdiskFile] {
        files.filter { $0.isPlayable }
    }

    // MARK: - 授权

    func startAuthorization() {
        guard !authorizing else { return }
        authorizing = true
        deviceCode = nil
        errorText = nil
        authHint = "正在向迅雷申请授权…"
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            do {
                let code = try await XunleiClient.shared.requestDeviceCode()
                self.deviceCode = code
                self.authHint = "用浏览器登录迅雷账号，点同意就行"
                while !Task.isCancelled {
                    if Date() > code.expiresAt {
                        throw NetdiskError.expired
                    }
                    try? await Task.sleep(nanoseconds: UInt64(max(code.interval, 2) * 1_000_000_000))
                    if Task.isCancelled { return }
                    do {
                        _ = try await XunleiClient.shared.pollToken(deviceCode: code.deviceCode)
                        self.finishAuthorization()
                        return
                    } catch NetdiskError.pending {
                        continue
                    }
                }
            } catch is CancellationError {
                self.authorizing = false
            } catch {
                self.authorizing = false
                self.deviceCode = nil
                self.authHint = error.localizedDescription
                BeansLogger.shared.log("网盘授权失败：\(error.localizedDescription)", level: .error)
            }
        }
    }

    /// 网页版登录成功后的收尾
    func webLoginSucceeded() {
        authorized = XunleiClient.shared.isAuthorized
        authorizing = false
        deviceCode = nil
        authHint = ""
        errorText = nil
        if roots.isEmpty {
            beginPickRoots()
        } else {
            loadCurrent()
        }
    }

    func cancelAuthorization() {
        pollTask?.cancel()
        pollTask = nil
        authorizing = false
        deviceCode = nil
        authHint = ""
    }

    private func finishAuthorization() {
        cancelAuthorization()
        authorized = true
        errorText = nil
        if roots.isEmpty {
            beginPickRoots()
        } else {
            loadCurrent()
        }
    }

    func signOut() {
        cancelAuthorization()
        XunleiClient.shared.signOut()
        authorized = false
        roots = []
        files = []
        path = []
        rootCandidates = []
        pickingRoots = false
        Self.saveRoots([])
    }

    // MARK: - 选根文件夹

    func beginPickRoots() {
        pickingRoots = true
        loading = true
        errorText = nil
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await XunleiClient.shared.list(parentID: "")
                self.rootCandidates = list
                    .filter { $0.isFolder || $0.isMedia }
                    .sorted { lhs, rhs in
                        if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
                        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                    }
                self.loading = false
            } catch {
                self.loading = false
                self.errorText = error.localizedDescription
            }
        }
    }

    func confirmRoots(_ picked: [NetdiskFile]) {
        roots = picked
        Self.saveRoots(picked)
        pickingRoots = false
        path = []
        loadCurrent()
    }

    // MARK: - 目录浏览

    func enter(_ folder: NetdiskFile) {
        guard folder.isFolder else { return }
        path.append(folder)
        loadCurrent()
    }

    func goBack() {
        guard !path.isEmpty else { return }
        path.removeLast()
        loadCurrent()
    }

    func goTo(index: Int) {
        guard index < path.count else { return }
        path = Array(path.prefix(index))
        loadCurrent()
    }

    func loadCurrent() {
        guard authorized else { return }
        guard let current = path.last else {
            files = roots
            loading = false
            return
        }
        loadTask?.cancel()
        loading = true
        errorText = nil
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await XunleiClient.shared.list(parentID: current.id)
                self.files = list
                self.loading = false
            } catch is CancellationError {
            } catch {
                self.loading = false
                self.errorText = error.localizedDescription
                BeansLogger.shared.log("网盘列目录失败：\(error.localizedDescription)", level: .error)
            }
        }
    }

    func refresh() {
        loadCurrent()
    }

    // MARK: - 播放直链

    func playbackURL(for file: NetdiskFile) async throws -> URL {
        // 刚取过的地址直接用，不重复请求（微云的地址带有效期，20 分钟内有效）
        if let cached = NetdiskPlaybackCache.shared.cached(file.id) {
            return cached.url
        }
        if WeiyunClient.shared.has(file.id) {
            let result = try await WeiyunClient.shared.playURL(for: file.id)
            NetdiskPlaybackCache.shared.store(result.0, cookie: result.1, for: file.id)
            return result.0
        }
        let url = try await XunleiClient.shared.playbackURL(for: file)
        NetdiskPlaybackCache.shared.store(url, cookie: nil, for: file.id)
        return url
    }

    /// 微云的直链要带一个 cookie 才给数据
    func extraHeaders(for file: NetdiskFile) async -> [String: String] {
        if let cached = NetdiskPlaybackCache.shared.cached(file.id), let cookie = cached.cookie {
            return ["Cookie": cookie]
        }
        if let cookie = WeiyunClient.shared.cookieHeader(for: file.id) {
            return ["Cookie": cookie]
        }
        return [:]
    }

    // MARK: - 持久化

    private struct StoredRoot: Codable {
        var id: String
        var name: String
    }

    private static func loadRoots() -> [NetdiskFile] {
        guard let data = UserDefaults.standard.data(forKey: rootsKey),
              let list = try? JSONDecoder().decode([StoredRoot].self, from: data) else { return [] }
        return list.map { NetdiskFile(id: $0.id, name: $0.name, isFolder: true, size: 0, modified: nil) }
    }

    private static func saveRoots(_ list: [NetdiskFile]) {
        let stored = list.map { StoredRoot(id: $0.id, name: $0.name) }
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: rootsKey)
        }
    }
}