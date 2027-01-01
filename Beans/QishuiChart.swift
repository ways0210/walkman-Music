import Foundation

// MARK: - 汽水热歌榜
//
// 数据来源是星愿榜单的公开 JSON（每 30 分钟更新一次，不用登录、不用抓包）。
// 榜单里只写「这首在哪些平台也有」，不给别的平台的歌曲 ID；每首歌的详情页 HTML
// 才带各平台的真实链接（QQ songmid / 酷狗 hash / 酷我 rid / 网易 songId）。
// 所以进页面先拉一次榜，再逐首把 ID 抠出来，点歌时按账号权益挑一个平台取链播放。
// 全程不按歌名去搜歌，同名/翻唱/现场版不会串。

struct QishuiTrack: Identifiable, Equatable {
    let rank: Int
    let title: String
    let artists: String
    let songPath: String
    /// 汽水自己的 track_id：四大平台都没有这首歌时，靠它让第三方音源（支持汽水的源）去解析
    var qishuiID: String = ""
    /// key: "qq" / "kugou" / "kuwo" / "netease"，value: 该平台这首歌的 ID
    var ids: [String: String] = [:]

    var id: Int { rank }
    /// 只要还留着汽水自己的 ID，就总有第三方源可以试，所以不轻易判死
    var canPlay: Bool { !ids.isEmpty || !qishuiID.isEmpty }

    /// 按优先级挑一个平台，构成能直接交给播放器的 Song
    @MainActor
    func asSong() -> Song? {
        let stable = QishuiTrack.stableID(rank: rank, title: title)
        for key in QishuiChartStore.sourcePriority {
            guard let value = ids[key], !value.isEmpty else { continue }
            switch key {
            case "kugou":
                return Song(id: stable, name: title, artists: artists, album: "", coverURL: nil,
                            duration: 0, source: .kugou, kugouHash: value)
            case "kuwo":
                guard let rid = Int(value) else { continue }
                return Song(id: rid, name: title, artists: artists, album: "", coverURL: nil,
                            duration: 0, source: .kuwo)
            case "qq":
                return Song(id: stable, name: title, artists: artists, album: "", coverURL: nil,
                            duration: 0, source: .qq, qqMid: value)
            case "netease":
                guard let sid = Int(value) else { continue }
                return Song(id: sid, name: title, artists: artists, album: "", coverURL: nil,
                            duration: 0, source: .netease)
            default:
                continue
            }
        }
        // 四大平台都没有：先看自己云盘里有没有（自己上传的等于自己有版权，最稳）
        if let cloudSong = CloudDiskIndexStore.shared.match(title: title, artists: artists) {
            return cloudSong
        }
        // 云盘也没有：交给第三方音源按汽水的 ID 去解析（装了就播得出来，没装就报解析失败）
        guard !qishuiID.isEmpty else { return nil }
        return Song(id: stable, name: title, artists: artists, album: "", coverURL: nil,
                    duration: 0, source: .qishui, qishuiID: qishuiID)
    }

    /// 榜单里的歌没有数字 id，给一个页面内稳定、又不和真实歌冲突的数字
    static func stableID(rank: Int, title: String) -> Int {
        var hash = 5381
        for byte in title.utf8 {
            hash = (hash &* 33) &+ Int(byte)
        }
        return -(abs(hash) % 900_000 + rank)
    }
}

enum QishuiChartError: LocalizedError {
    case badResponse

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return "榜单没读出来，稍后下拉重试"
        }
    }
}

@MainActor
final class QishuiChartStore: ObservableObject {
    static let shared = QishuiChartStore()

    @Published private(set) var tracks: [QishuiTrack] = []
    @Published private(set) var didLoad = false
    @Published private(set) var isLoading = false
    @Published private(set) var errorText = ""

    /// 挑平台的顺序：酷狗是真会员（VIP 曲能拿全曲），酷我是免费听歌时长换的会员，
    /// 再 QQ、网易兜免费曲；四家都没有的，最后交第三方音源按汽水 ID 解析。
    /// 全在后台走，界面上不显示是哪个平台。
    static let sourcePriority = ["kugou", "kuwo", "qq", "netease"]

    private static let boardURL = URL(string: "https://xingyuan.beer/charts.json")!
    private static let siteBase = "https://xingyuan.beer"
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"

    private init() {}

    func loadIfNeeded() async {
        guard !didLoad, !isLoading else { return }
        await reload()
    }

    func reload() async {
        guard !isLoading else { return }
        isLoading = true
        errorText = ""
        defer { isLoading = false }
        do {
            let list = try await Self.fetchBoard()
            tracks = list
            didLoad = true
        } catch {
            errorText = error.localizedDescription
            didLoad = true
            return
        }
        await resolveIDs()
    }

    /// 逐首去详情页抠平台 ID，一次 5 首，边抠边刷新：前几首很快就能点。
    private func resolveIDs() async {
        let paths = tracks.map(\.songPath)
        guard !paths.isEmpty else { return }
        var index = 0
        while index < paths.count {
            let end = min(index + 5, paths.count)
            let slice = Array(paths[index..<end])
            let base = index
            let parsed = await withTaskGroup(of: (Int, [String: String]).self) { group -> [(Int, [String: String])] in
                for (offset, path) in slice.enumerated() {
                    let real = base + offset
                    group.addTask { (real, await Self.fetchIDs(songPath: path)) }
                }
                var out: [(Int, [String: String])] = []
                for await item in group { out.append(item) }
                return out
            }
            for (i, ids) in parsed where i < tracks.count {
                tracks[i].ids = ids
            }
            index = end
        }
    }

    // MARK: - 网络

    nonisolated private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    nonisolated static func fetchBoard() async throws -> [QishuiTrack] {
        let (data, _) = try await URLSession.shared.data(for: request(boardURL))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let boards = json["boards"] as? [[String: Any]] else {
            throw QishuiChartError.badResponse
        }
        let board = boards.first {
            ($0["platform"] as? String) == "qishui" && ($0["board"] as? String) == "热歌榜"
        }
        guard let list = board?["tracks"] as? [[String: Any]] else {
            throw QishuiChartError.badResponse
        }
        var out: [QishuiTrack] = []
        for item in list {
            let title = (item["title"] as? String) ?? ""
            guard !title.isEmpty else { continue }
            let artists = (item["artists"] as? [String])?.joined(separator: " / ") ?? ""
            let rank = (item["rank"] as? Int) ?? (out.count + 1)
            let path = (item["song_path"] as? String) ?? ""
            let urlText = (item["url"] as? String) ?? ""
            let qishuiID = Self.trackID(in: urlText)
            out.append(QishuiTrack(rank: rank, title: title, artists: artists,
                                   songPath: path, qishuiID: qishuiID))
        }
        guard !out.isEmpty else { throw QishuiChartError.badResponse }
        return out
    }

    nonisolated private static func trackID(in urlText: String) -> String {
        guard let range = urlText.range(of: #"track_id=[0-9]+"#, options: .regularExpression) else { return "" }
        return String(urlText[range]).split(separator: "=").last.map(String.init) ?? ""
    }

    /// 详情页 HTML 里带各平台链接，直接把 ID 抠出来
    nonisolated static func fetchIDs(songPath: String) async -> [String: String] {
        guard !songPath.isEmpty, let url = URL(string: siteBase + songPath) else { return [:] }
        guard let (data, _) = try? await URLSession.shared.data(for: request(url)),
              let html = String(data: data, encoding: .utf8) else { return [:] }
        return parseIDs(html: html)
    }

    nonisolated static func parseIDs(html: String) -> [String: String] {
        // (平台, 正则, 取值时按什么切最后一段)
        let patterns: [(String, String, Character)] = [
            ("qq", #"y\.qq\.com/n/ryqq/songDetail/[A-Za-z0-9]+"#, "/"),
            ("kugou", #"kugou\.com/song/#hash=[0-9A-Fa-f]+"#, "="),
            ("kuwo", #"kuwo\.cn/play_detail/[0-9]+"#, "/"),
            ("netease", #"music\.163\.com/song\?id=[0-9]+"#, "=")
        ]
        var ids: [String: String] = [:]
        for (key, pattern, separator) in patterns {
            guard let range = html.range(of: pattern, options: .regularExpression) else { continue }
            let matched = String(html[range])
            guard let value = matched.split(separator: separator).last.map(String.init), !value.isEmpty else { continue }
            ids[key] = value
        }
        return ids
    }
}
