import Foundation

/// 视频来源的接口地址全部走远程配置：以后接口换了只改 mv-config/sources.json，不用重新出包。
/// 代码里只留配置文件的地址；下面那几条默认值只是断网时的兜底。
final class MVSourceConfig {
    static let shared = MVSourceConfig()

    private let lock = NSLock()
    private var table: [String: String] = [:]
    private var fetchedAt: Date?

    private let mirrors = [
        "https://raw.githubusercontent.com/ways0210/walkman-Music/beandev/opt/mv-config/sources.json",
        "https://cdn.jsdelivr.net/gh/ways0210/walkman-Music@beandev/opt/mv-config/sources.json",
        "https://ghfast.top/https://raw.githubusercontent.com/ways0210/walkman-Music/beandev/opt/mv-config/sources.json"
    ]

    /// 断网兜底（和线上配置一致）
    private static let fallback: [String: String] = [
        "bili.search": "https://api.bilibili.com/x/web-interface/search/type?search_type=video&keyword={keyword}&page={page}&order=totalrank&duration=1",
        "bili.view": "https://api.bilibili.com/x/web-interface/view?bvid={bvid}",
        "bili.playurl": "https://api.bilibili.com/x/player/playurl?bvid={bvid}&cid={cid}&qn={qn}&fnval=1&fnver=0&fourk=0&platform=html5&high_quality=1",
        "kugou.search": "https://mobiles.kugou.com/api/v3/search/mv",
        "kugou.detail": "https://m.kugou.com/app/i/mv.php?cmd=100&hash={hash}&ismp3=0",
        "kugou.page": "https://www.kugou.com/mv/{id}.html",
        "qq.api": "https://u.y.qq.com/cgi-bin/musicu.fcg",
        "qq.page": "https://y.qq.com/n/ryqq_v2/mv/{vid}",
        "netease.domain": "https://music.163.com"
    ]

    /// 取一条地址模板（没配过就用兜底）
    func value(_ key: String) -> String {
        lock.lock()
        let hit = table[key]
        lock.unlock()
        if let hit, !hit.isEmpty { return hit }
        return Self.fallback[key] ?? ""
    }

    /// 填占位符：{keyword} {page} {bvid} {cid} {qn} {hash} {id} {vid}
    func fill(_ key: String, _ args: [String: String] = [:]) -> String {
        var text = value(key)
        for (name, value) in args {
            text = text.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return text
    }

    func url(_ key: String, _ args: [String: String] = [:]) -> URL? {
        URL(string: fill(key, args))
    }

    /// 冷启动拉一次，10 分钟内复用
    func load() async {
        lock.lock()
        let recent = fetchedAt.map { Date().timeIntervalSince($0) < 600 } ?? false
        lock.unlock()
        if recent { return }

        for text in mirrors {
            guard let url = URL(string: text) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request) else { continue }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { continue }
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            var parsed: [String: String] = [:]
            for (key, value) in object {
                if let text = value as? String, !text.isEmpty { parsed[key] = text }
            }
            guard !parsed.isEmpty else { continue }
            lock.lock()
            table = parsed
            fetchedAt = Date()
            lock.unlock()
            BeansLogger.shared.log("视频来源：远程接口配置已更新（\(parsed.count) 条）", level: .info)
            return
        }

        lock.lock()
        fetchedAt = Date()
        lock.unlock()
    }
}
