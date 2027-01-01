import Foundation

/// 微云公开分享：不用登录、不用扫码，拿到分享链接就能列、能播。
/// 做法是照网页自己那套接口走（先访问一次页面拿 cookie，再POST JSON），
/// 播放地址要带一个 FTN5K 的 cookie 才给数据。
final class WeiyunClient {
    static let shared = WeiyunClient()

    struct DirContent {
        var files: [NetdiskFile] = []
        var dirs: [NetdiskFile] = []
        var isEmpty: Bool { files.isEmpty && dirs.isEmpty }
    }

    private let session: URLSession
    private let appID = 30001
    private let lock = NSLock()
    private var registry: [String: Entry] = [:]

    private struct Entry {
        let shareKey: String
        let pdirKey: String
        let fileID: String
        let cookieHeader: String?
    }

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        session = URLSession(configuration: config)
    }

    // MARK: - 对外

    /// 从分享链接里取出分享 key，比如 https://share.weiyun.com/a6gm4m3B?pwd=1234
    static func shareKey(from link: String) -> String? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.hasPrefix("http") ? trimmed : "https://" + trimmed
        guard let url = URL(string: withScheme) else { return nil }
        let host = url.host ?? ""
        guard host.contains("weiyun.com") || !host.isEmpty else { return nil }
        let parts = url.path.components(separatedBy: "/").filter { !$0.isEmpty }
        guard let key = parts.first, key.count >= 6 else { return nil }
        return key
    }

    /// 打开分享的根目录（单文件分享时直接给文件）
    func loadRoot(shareKey: String) async throws -> DirContent {
        try await warmUp(shareKey)
        var content = DirContent()
        do {
            let body = try await call(name: "WeiyunShareView", cmd: 12002, data: [
                "share_key": shareKey,
                "os_info": "web",
                "browser": "chrome",
                "share_pwd": ""
            ])
            let pdirKey = (body["pdir_key"] as? String) ?? ""
            for item in (body["file_list"] as? [[String: Any]]) ?? [] {
                if let file = makeFile(item, shareKey: shareKey, pdirKey: pdirKey) { content.files.append(file) }
            }
            for dir in (body["dir_list"] as? [[String: Any]]) ?? [] {
                if let folder = makeFolder(dir) { content.dirs.append(folder) }
            }
        } catch {
            // 分享信息取不到时再试直接列根目录
        }
        if content.isEmpty {
            content = try await listDir(shareKey: shareKey, dirKey: "")
        }
        return content
    }

    /// 列某一层。接口一页最多给 100 条，超过就要用 start 往后翻，
    /// 否则一个文件夹里 300 首歌只会拿到前 100 首。
    func listDir(shareKey: String, dirKey: String) async throws -> DirContent {
        try await warmUp(shareKey)
        // 根目录的文件要带分享自己的 pdir_key，不然取不到播放地址
        let pdirKey = dirKey.isEmpty ? await rootPdirKey(shareKey) : dirKey
        let settings = NetdiskConfigStore.shared.snapshot
        let pageSize = settings.syncPageSize
        let maxPages = max(1, settings.syncMaxFiles / pageSize)
        var content = DirContent()
        var start = 0
        var page = 0
        while page < maxPages {
            await throttle()
            let body = try await listCall(shareKey: shareKey, dirKey: dirKey, start: start, count: pageSize)
            let items = (body["file_list"] as? [[String: Any]]) ?? []
            for item in items {
                if let file = makeFile(item, shareKey: shareKey, pdirKey: pdirKey) { content.files.append(file) }
            }
            // 子文件夹只在第一页读，翻页时不会重复
            if page == 0 {
                for dir in (body["dir_list"] as? [[String: Any]]) ?? [] {
                    if let folder = makeFolder(dir) { content.dirs.append(folder) }
                }
            }
            // 关键：服务端第一页可能只给 96 条（不是 100），所以必须按「实际回来几条」往后挪，
            // 不能按请求的条数挪，也不能看到「少于 100」就以为到底了。
            let got = items.count
            if got == 0 { break }
            if (body["finish_flag"] as? Bool) == true { break }
            start += got
            page += 1
        }
        return content
    }

    /// 列目录带重试：超时、连接被掐这类临时问题，退避后再试
    private func listCall(shareKey: String, dirKey: String, start: Int, count: Int) async throws -> [String: Any] {
        let settings = NetdiskConfigStore.shared.snapshot
        var attempt = 1
        while true {
            do {
                return try await call(name: "WeiyunShareDirList", cmd: 12031, data: [
                    "share_key": shareKey,
                    "share_pwd": "",
                    "dir_key": dirKey,
                    "dir_name": "",
                    "get_type": 0,
                    "start": start,
                    "count": count,
                    "sort_field": 0,
                    "get_abstract_url": true
                ])
            } catch {
                if attempt >= settings.syncRetryCount { throw error }
                let wait = settings.syncRetryDelay * Double(attempt)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                attempt += 1
            }
        }
    }

    /// 请求之间留间隔，连发太快微云会掐连接
    private func throttle() async {
        let gap = Date().timeIntervalSince(lastListAt)
        let interval = NetdiskConfigStore.shared.snapshot.syncInterval
        if gap < interval {
            try? await Task.sleep(nanoseconds: UInt64(max(0, interval - gap) * 1_000_000_000))
        }
        lastListAt = Date()
    }

    /// 取播放/下载地址（带 cookie）
    func playURL(for fileID: String) async throws -> (URL, String?) {
        guard let entry = entry(for: fileID) else { throw NetdiskError.notAuthorized }
        try await warmUp(entry.shareKey)
        // pdir 必须是文件所在那一层：空值服务端会报 1151，这里用分享根目录兜底一次
        var pdir = entry.pdirKey
        if pdir.isEmpty { pdir = await rootPdirKey(entry.shareKey) }
        let body = try await call(name: "WeiyunSharePartDownload", cmd: 12023, data: [
            "download_type": 20,
            "share_key": entry.shareKey,
            "language": "zh",
            "file_list": [["file_id": entry.fileID, "pdir_key": pdir]]
        ])
        guard let text = (body["https_download_url"] as? String) ?? (body["download_url"] as? String),
              let url = URL(string: text) else {
            throw NetdiskError.empty
        }
        let cookieName = (body["cookie_name"] as? String) ?? "FTN5K"
        let cookieValue = (body["cookie_value"] as? String) ?? ""
        let header = cookieValue.isEmpty ? nil : "\(cookieName)=\(cookieValue)"
        lock.lock()
        registry[fileID] = Entry(shareKey: entry.shareKey, pdirKey: pdir, fileID: fileID, cookieHeader: header)
        lock.unlock()
        return (url, header)
    }

    /// 从缓存恢复时登记一下，这样不用重新扫也能取地址
    func remember(fileID: String, pdirKey: String, shareKey: String) {
        lock.lock()
        let existing = registry[fileID]
        // 扫描缓存里根目录文件的 pdir 是空的，别拿它把已经记对的值冲掉
        let keepKey = (pdirKey.isEmpty && !(existing?.pdirKey.isEmpty ?? true))
            ? (existing?.pdirKey ?? pdirKey)
            : pdirKey
        registry[fileID] = Entry(
            shareKey: shareKey,
            pdirKey: keepKey,
            fileID: fileID,
            cookieHeader: existing?.cookieHeader
        )
        touchOrder(fileID)
        trimRegistryIfNeeded()
        lock.unlock()
    }

    func has(_ fileID: String) -> Bool {
        entry(for: fileID) != nil
    }

    func cookieHeader(for fileID: String) -> String? {
        entry(for: fileID)?.cookieHeader
    }

    // MARK: - 内部

    private var pdirKeys: [String: String] = [:]
    /// 登记顺序，用来做「最早进来的先淘汰」，避免像以前那样一超上限就整表清空
    private var registryOrder: [String] = []
    private var registryOrderSet: Set<String> = []
    /// 上限给足：几千个文件都留得住；真超了只淘汰最老的 800 条
    private let registryLimit = 6000

    /// 记一条，并且只在第一次出现时进顺序表（重复登记不重复占位）
    private func touchOrder(_ fileID: String) {
        if registryOrderSet.contains(fileID) { return }
        registryOrder.append(fileID)
        registryOrderSet.insert(fileID)
    }

    private func trimRegistryIfNeeded() {
        guard registryOrder.count > registryLimit else { return }
        let drop = registryOrder.prefix(800)
        for id in drop { registry.removeValue(forKey: id) }
        for id in drop { registryOrderSet.remove(id) }
        registryOrder.removeFirst(min(800, registryOrder.count))
    }
    private var lastListAt = Date.distantPast

    /// 分享根目录的 pdir_key（根目录下直接放的文件取地址时要用）
    private func rootPdirKey(_ shareKey: String) async -> String {
        lock.lock()
        let cached = pdirKeys[shareKey]
        lock.unlock()
        if let cached, !cached.isEmpty { return cached }
        let body = try? await call(name: "WeiyunShareView", cmd: 12002, data: [
            "share_key": shareKey,
            "os_info": "web",
            "browser": "chrome",
            "share_pwd": ""
        ])
        let key = (body?["pdir_key"] as? String) ?? ""
        if !key.isEmpty {
            lock.lock()
            pdirKeys[shareKey] = key
            lock.unlock()
        }
        return key
    }

    private func entry(for fileID: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return registry[fileID]
    }

    /// 先访问一次页面，让服务器把 cookie 种下来
    private func warmUp(_ shareKey: String) async throws {
        guard let url = URL(string: "https://share.weiyun.com/\(shareKey)") else { throw NetdiskError.badURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        _ = try? await session.data(for: request)
    }

    private func tokenValue(_ name: String) -> String {
        let cookies = HTTPCookieStorage.shared.cookies(for: URL(string: "https://share.weiyun.com")!) ?? []
        return cookies.first { $0.name == name }?.value ?? ""
    }

    private func call(name: String, cmd: Int, data: [String: Any]) async throws -> [String: Any] {
        let header: [String: Any] = [
            "seq": Int.random(in: 1...999_999_999),
            "type": 1,
            "cmd": cmd,
            "appid": appID,
            "version": 3,
            "major_version": 3,
            "minor_version": 3,
            "fix_version": 3,
            "user_flag": 0,
            "env_id": ""
        ]
        let body: [String: Any] = [
            "ReqMsg_body": [
                "ext_req_head": [
                    "token_info": ["token_type": 3, "login_key_type": 1540],
                    "language_info": ["language": "zh", "def_language": "zh"]
                ],
                ".weiyun.\(name)MsgReq_body": data
            ]
        ]
        guard let headerData = try? JSONSerialization.data(withJSONObject: header),
              let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let headerText = String(data: headerData, encoding: .utf8),
              let bodyText = String(data: bodyData, encoding: .utf8),
              let payloadData = try? JSONSerialization.data(withJSONObject: ["req_header": headerText, "req_body": bodyText]) else {
            throw NetdiskError.empty
        }

        let token = tokenValue("wyctoken")
        let urlText = "https://share.weiyun.com/webapp/json/weiyunShareNoLogin/\(name)?refer=Chrome_81&g_tk=\(token)&r=\(Double.random(in: 0...1))"
        guard let url = URL(string: urlText) else { throw NetdiskError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payloadData
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://share.weiyun.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://share.weiyun.com", forHTTPHeaderField: "Origin")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NetdiskError.http(http.statusCode, String(decoding: data.prefix(120), as: UTF8.self))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = root["data"] as? [String: Any] else {
            throw NetdiskError.empty
        }
        if let headerInfo = container["rsp_header"] as? [String: Any],
           let code = headerInfo["retcode"] as? Int, code != 0 {
            let message = (headerInfo["retmsg"] as? String) ?? "微云返回 \(code)"
            throw NetdiskError.http(code, message)
        }
        guard let bodyContainer = container["rsp_body"] as? [String: Any],
              let message = bodyContainer["RspMsg_body"] as? [String: Any] else {
            throw NetdiskError.empty
        }
        return message
    }

    private func makeFolder(_ dir: [String: Any]) -> NetdiskFile? {
        guard let dirKey = dir["dir_key"] as? String else { return nil }
        let name = (dir["dir_name"] as? String) ?? "文件夹"
        let files = (dir["total_file_count"] as? NSNumber)?.intValue ?? 0
        return NetdiskFile(id: "dir:\(dirKey)", name: name, isFolder: true, size: Int64(files), modified: nil)
    }

    /// 目录接口里文件名是 filename，分享信息接口里是 file_name，两个都认
    private func makeFile(_ item: [String: Any], shareKey: String, pdirKey: String) -> NetdiskFile? {
        guard let fileID = item["file_id"] as? String else { return nil }
        let name = (item["filename"] as? String)
            ?? (item["file_name"] as? String)
            ?? (item["name"] as? String)
            ?? ""
        guard !name.isEmpty else { return nil }
        var size: Int64 = 0
        if let number = item["file_size"] as? NSNumber { size = number.int64Value }
        var modified: Date?
        for key in ["file_mtime", "file_ctime"] {
            if let millis = item[key] as? NSNumber, millis.doubleValue > 0 {
                modified = Date(timeIntervalSince1970: millis.doubleValue / 1000)
                break
            }
        }
        lock.lock()
        registry[fileID] = Entry(shareKey: shareKey, pdirKey: pdirKey, fileID: fileID, cookieHeader: registry[fileID]?.cookieHeader)
        touchOrder(fileID)
        trimRegistryIfNeeded()
        lock.unlock()
        return NetdiskFile(id: fileID, name: name, isFolder: false, size: size, modified: modified)
    }
}