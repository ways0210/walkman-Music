import Foundation

/// 更新检查：只认自己的仓库（公开），从 Releases 里拿最新 ipa 直链。
/// 版本号约定：对外版本（2.0.3）不变，第 4 位是构建号（CI 每次 +1），显示成 2.0.3.137。
struct UpdateChecker {
    static let repoPath = "ways0210/walkman-Music"
    static let releasePageURL = URL(string: "https://github.com/\(repoPath)/releases")!
    private static let latestAPI = URL(string: "https://api.github.com/repos/\(repoPath)/releases/latest")!
    private static let releasesAPI = URL(string: "https://api.github.com/repos/\(repoPath)/releases?per_page=30")!

    // MARK: - 开关与每日提醒次数

    /// 「启动检查更新」开关，默认开
    static let autoCheckKey = "beans.update.autoCheck"
    private static let promptDayKey = "beans.update.promptDay"
    private static let promptCountKey = "beans.update.promptCount"
    /// 同一天最多主动提醒几次（点「下次再说」也算一次）
    static let maxPromptsPerDay = 3
    /// 一次冷启动只自动查一次
    private static var didCheckThisLaunch = false

    static var autoCheckEnabled: Bool {
        if UserDefaults.standard.object(forKey: autoCheckKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: autoCheckKey)
    }

    private static var todayKey: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// 今天还能不能主动弹（换天自动清零）
    static func canPromptToday() -> Bool {
        let day = UserDefaults.standard.string(forKey: promptDayKey) ?? ""
        guard day == todayKey else { return true }
        return UserDefaults.standard.integer(forKey: promptCountKey) < maxPromptsPerDay
    }

    /// 弹过一次就记一次，跨天自动归零
    static func recordPromptShown() {
        let day = UserDefaults.standard.string(forKey: promptDayKey) ?? ""
        if day == todayKey {
            UserDefaults.standard.set(UserDefaults.standard.integer(forKey: promptCountKey) + 1, forKey: promptCountKey)
        } else {
            UserDefaults.standard.set(todayKey, forKey: promptDayKey)
            UserDefaults.standard.set(1, forKey: promptCountKey)
        }
    }

    /// 手动检查过了，就把今天的自动提醒份额用完，避免同一天又被自动弹一次
    static func consumeTodayPrompts() {
        UserDefaults.standard.set(todayKey, forKey: promptDayKey)
        UserDefaults.standard.set(maxPromptsPerDay, forKey: promptCountKey)
    }

    // MARK: - 版本

    struct ReleaseInfo {
        let version: String
        let build: Int?
        let name: String
        let body: String
        let htmlURL: URL
        let assetURL: URL?
        let notesImageURL: URL?
        let notesTextColorHex: String?
    }

    enum CheckResult {
        case update(ReleaseInfo)
        case upToDate
        case failed
    }

    /// 系统里认的版本，保持三段（2.0.3），避免四段被系统或签名工具截断
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    /// 构建号（CI 每次构建 +1），也就是第 4 位
    static var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    /// 界面上显示的完整版本：2.0.3.137
    static var displayVersion: String {
        currentBuild > 0 ? "\(currentVersion).\(currentBuild)" : currentVersion
    }

    // MARK: - 检查

    /// 冷启动自动检查：开关关掉、今天已经弹满、这次启动已经查过，都不再查
    static func checkIfNeeded() async -> ReleaseInfo? {
        guard autoCheckEnabled else { return nil }
        guard !didCheckThisLaunch else { return nil }
        didCheckThisLaunch = true
        guard canPromptToday() else { return nil }
        guard let info = try? await fetchLatest(), isNewer(info) else { return nil }
        return info
    }

    static func checkNow() async -> CheckResult {
        do {
            let info = try await fetchLatest()
            return isNewer(info) ? .update(info) : .upToDate
        } catch {
            return .failed
        }
    }

    /// 新版本判断：优先比构建号（第 4 位），没有构建号再按版本段比
    static func isNewer(_ info: ReleaseInfo) -> Bool {
        if let remoteBuild = info.build, currentBuild > 0 {
            return remoteBuild > currentBuild
        }
        return isNewer(info.version, than: displayVersion)
    }

    static func isNewer(_ remote: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(separator: ".").compactMap { Int($0) }
        }
        let r = parts(remote)
        let c = parts(current)
        let count = max(r.count, c.count)
        for i in 0..<count {
            let a = i < r.count ? r[i] : 0
            let b = i < c.count ? c[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    // MARK: - 取数据

    static func fetchLatest() async throws -> ReleaseInfo {
        var request = URLRequest(url: latestAPI)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Sushenting/\(displayVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let release = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        guard let info = releaseInfo(from: release) else { throw URLError(.cannotParseResponse) }
        return info
    }

    static func fetchHistory() async throws -> [ReleaseInfo] {
        var request = URLRequest(url: releasesAPI)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Sushenting/\(displayVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let releases = try JSONDecoder().decode([GitHubReleasePayload].self, from: data)
        return releases.compactMap { releaseInfo(from: $0) }
    }

    private static func releaseInfo(from release: GitHubReleasePayload) -> ReleaseInfo? {
        guard !release.draft, !release.prerelease,
              let tag = release.tagName,
              let htmlURL = URL(string: release.htmlURL) else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let body = release.body ?? ""
        let assetURL = release.assets
            .compactMap { URL(string: $0.browserDownloadURL) }
            .first(where: { $0.pathExtension.lowercased() == "ipa" })
        return ReleaseInfo(
            version: version,
            build: buildNumber(fromTag: tag, body: body),
            name: release.name ?? "随身听 \(version)",
            body: body,
            htmlURL: htmlURL,
            assetURL: assetURL,
            notesImageURL: nil,
            notesTextColorHex: nil
        )
    }

    /// 构建号：优先读发布说明里的 build=xxx，其次取 tag 最后一段（v2.0.3.137）
    private static func buildNumber(fromTag tag: String, body: String) -> Int? {
        for line in body.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("build=") else { continue }
            let value = trimmed.dropFirst("build=".count).trimmingCharacters(in: .whitespaces)
            if let number = Int(value) { return number }
        }
        let segments = (tag.hasPrefix("v") ? String(tag.dropFirst()) : tag).split(separator: ".")
        guard segments.count >= 4, let last = segments.last, let number = Int(last) else { return nil }
        return number
    }
}

private struct GitHubReleasePayload: Decodable {
    let tagName: String?
    let name: String?
    let body: String?
    let htmlURL: String
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case assets
    }

    struct GitHubAsset: Decodable {
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case browserDownloadURL = "browser_download_url"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decodeIfPresent(String.self, forKey: .tagName)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        htmlURL = try container.decode(String.self, forKey: .htmlURL)
        draft = try container.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        assets = try container.decodeIfPresent([GitHubAsset].self, forKey: .assets) ?? []
    }
}