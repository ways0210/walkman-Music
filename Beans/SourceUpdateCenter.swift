import Foundation

/// 音源更新：记住每个音源的导入地址，重新拉取后原地覆盖。
@MainActor
final class SourceUpdateCenter: ObservableObject {
    static let shared = SourceUpdateCenter()

    @Published private(set) var updatingIDs: Set<String> = []
    @Published private(set) var messages: [String: String] = [:]
    @Published private(set) var isCheckingAll = false

    private let lastAutoCheckKey = "beans.sourceUpdate.lastAutoCheckAt"
    private let autoCheckInterval: TimeInterval = 6 * 3600

    private init() {}

    private var store: UnblockSourceStore { UnblockSourceStore.shared }

    /// 带有 http(s) 导入地址的音源才支持检查更新。
    func canUpdate(_ source: ThirdPartySource) -> Bool {
        guard let raw = source.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    var updatableCount: Int {
        store.sources.filter(canUpdate).count
    }

    func message(for sourceID: String) -> String? {
        messages[sourceID]
    }

    /// 检查单个音源。silent 为 true 时失败不弹提示。
    func check(_ source: ThirdPartySource, silent: Bool = false) async {
        guard canUpdate(source), !updatingIDs.contains(source.id) else { return }
        guard let raw = source.sourceURL, let url = URL(string: raw) else { return }
        updatingIDs.insert(source.id)
        messages[source.id] = "正在检查…"
        defer { updatingIDs.remove(source.id) }

        do {
            let fresh = try await ThirdPartySourceImportParser.fetch(url: url)
            guard !fresh.isEmpty else {
                messages[source.id] = "地址里没有解析到音源"
                return
            }
            guard let candidate = fresh.first(where: { $0.name == source.name }) ?? (fresh.count == 1 ? fresh[0] : nil) else {
                messages[source.id] = "地址里已经没有同名音源"
                return
            }
            let unchanged = candidate.script == source.script
                && candidate.template == source.template
                && candidate.version == source.version
                && candidate.headers == source.headers
            if unchanged {
                messages[source.id] = "已是最新（\(source.version.isEmpty ? "无版本号" : source.version)）"
                return
            }
            var updated = candidate
            updated.id = source.id
            updated.enabled = source.enabled
            updated.sourceURL = raw
            if updated.version.isEmpty { updated.version = source.version }
            store.upsert(updated)
            let versionText = updated.version.isEmpty ? "新版本" : updated.version
            messages[source.id] = "已更新到 \(versionText)"
            if !silent {
                ToastCenter.shared.show("音源已更新：\(updated.name)（\(versionText)）", duration: 2.5)
                BeansHaptics.success()
            }
        } catch {
            messages[source.id] = "更新失败：\(error.localizedDescription)"
            if !silent {
                ToastCenter.shared.show("音源更新失败：\(source.name)", duration: 2.5)
            }
        }
    }

    /// 检查全部可更新音源。
    func checkAll(silent: Bool = false) async {
        guard !isCheckingAll else { return }
        isCheckingAll = true
        defer { isCheckingAll = false }
        let targets = store.sources.filter(canUpdate)
        for source in targets {
            await check(source, silent: silent)
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastAutoCheckKey)
        if !silent, !targets.isEmpty {
            let updatedCount = targets.filter { messages[$0.id]?.hasPrefix("已更新到") == true }.count
            ToastCenter.shared.show(
                updatedCount > 0 ? "检查完成，已更新 \(updatedCount) 个音源" : "检查完成，音源都是最新的",
                duration: 2.5
            )
        }
    }

    /// 启动时静默检查一次，最多 6 小时一次。
    func automaticallyCheckIfNeeded() async {
        let last = UserDefaults.standard.double(forKey: lastAutoCheckKey)
        let now = Date().timeIntervalSince1970
        guard last == 0 || now - last > autoCheckInterval else { return }
        guard updatableCount > 0 else {
            UserDefaults.standard.set(now, forKey: lastAutoCheckKey)
            return
        }
        await checkAll(silent: true)
    }
}