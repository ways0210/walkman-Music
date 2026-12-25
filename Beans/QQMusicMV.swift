import Foundation
import WebKit
import UIKit

// MARK: - 不显示的网页：只用来把页面自己算好的视频地址捞出来

struct NetEntry {
    let url: String
    let body: String
}

/// 一个永远不会出现在界面上的网页。页面里的 XHR / fetch 和 media 元素地址
/// 先写进 window.__beansBuff，外面每隔 0.7 秒取一次。
/// 搜索已经改成直接调接口了，这里只负责把「播放地址」抠出来——
/// QQ 音乐的 MV 地址是按次生成的，必须当场从播放页里拿。
final class HiddenWebHarvester {
    static let shared = HiddenWebHarvester()

    @MainActor private var webView: WKWebView?

    private static let hookScript = #"""
    (function () {
      if (window.__beansHooked) { return; }
      window.__beansHooked = true;
      window.__beansBuff = [];
      window.__beansSeen = {};
      function push(u, b) {
        try {
          u = String(u || ''); b = String(b || '');
          var keep = /^DOM:|^MEDIA:|\.mp4|\.m3u8/i.test(u)
                  || /"vid"|mvlist|video_info|\.mp4|\.m3u8|#EXTM3U/i.test(b);
          if (!keep) { return; }
          // 同一条只留一次，否则 DOM 每秒重抓会把接口数据挤出去
          var key = u + '#' + (b ? b.length : 0);
          if (window.__beansSeen[key]) { return; }
          window.__beansSeen[key] = 1;
          window.__beansBuff.push({ u: u.slice(0, 2000), b: b.slice(0, 400000) });
          if (window.__beansBuff.length > 20) { window.__beansBuff.shift(); }
        } catch (e) {}
      }
      var rawFetch = window.fetch;
      if (rawFetch) {
        window.fetch = function () {
          var args = arguments;
          return rawFetch.apply(this, args).then(function (resp) {
            try {
              resp.clone().text().then(function (t) { push(resp.url, t); }).catch(function () {});
            } catch (e) {}
            return resp;
          });
        };
      }
      var rawOpen = XMLHttpRequest.prototype.open;
      var rawSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (m, u) { this.__beansURL = u; return rawOpen.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        // 光知道请求地址就够了（m3u8 的地址就是我们要的那条），响应体也顺手存着
        push(xhr.__beansURL, '');
        xhr.addEventListener('load', function () {
          try { push(xhr.__beansURL, xhr.responseText); } catch (e) {}
        });
        return rawSend.apply(this, arguments);
      };
      // media 元素的原生 HLS 地址（Safari 内核里常直接是 m3u8）
      function mediaSrc() {
        try {
          var list = document.querySelectorAll('video, audio, source');
          for (var i = 0; i < list.length; i++) {
            var src = list[i].currentSrc || list[i].src;
            if (src) { push('MEDIA:' + src, ''); }
            try { if (list[i].play && list[i].paused) { list[i].play(); } } catch (e) {}
          }
        } catch (e) {}
      }
      function clickPlay() {
        if (window.__beansPlayDone) { return; }
        try {
          var cands = document.querySelectorAll('[class*=play],[id*=play],button');
          for (var p = 0; p < cands.length; p++) {
            var box = cands[p].getBoundingClientRect();
            if (box.width > 20 && box.width < 260 && box.height > 20 && box.height < 260) {
              cands[p].click();
              window.__beansPlayDone = 1;
              return;
            }
          }
        } catch (e) {}
      }
      setInterval(function () {
        mediaSrc();
        clickPlay();
        if (!window.__beansTabDone) {
          try {
            var tabs = document.querySelectorAll('a, button, li, div, span');
            for (var k = 0; k < tabs.length; k++) {
              var t = (tabs[k].innerText || '').trim();
              var box = tabs[k].getBoundingClientRect();
              if ((t === 'MV' || t === 'MV视频') && box.height > 0 && box.height < 60 && box.width < 140) {
                tabs[k].click();
                window.__beansTabDone = true;
                break;
              }
            }
          } catch (e) {}
        }
        try {
          var links = document.querySelectorAll('a[href*="/mv/"]');
          for (var j = 0; j < links.length; j++) {
            var href = links[j].getAttribute('href') || '';
            var m = /\/mv\/([0-9A-Za-z]+)/.exec(href);
            if (!m) { continue; }
            var txt = (links[j].innerText || links[j].textContent || '').replace(/\s+/g, ' ').slice(0, 160);
            push('DOM:' + m[1] + '|' + txt, '');
          }
        } catch (e) {}
      }, 900);
    })();
    """#

    @MainActor
    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let controller = WKUserContentController()
        controller.addUserScript(
            WKUserScript(
                source: Self.hookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        config.userContentController = controller

        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        web.isOpaque = false
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        // 必须用电脑版 UA：用手机 UA 打开 QQ 音乐会被甩到「下载 App」页面，
        // 播放器压根不加载；电脑版 UA 才会在网页里正常播，地址也才出得来
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
        return web
    }

    /// 挂在窗口最底层、几乎全透明，保证页面定时器和媒体请求照常跑，又看不见也点不到
    @MainActor
    private func attach(_ web: WKWebView) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
            let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
            let root = window.rootViewController?.view else {
            return
        }
        root.insertSubview(web, at: 0)
    }

    @MainActor
    private func keep(_ web: WKWebView) {
        webView = web
    }

    @MainActor
    private func load(_ web: WKWebView, _ request: URLRequest) {
        web.load(request)
    }

    @MainActor
    private func detach() {
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
    }

    @MainActor
    private func drain(_ web: WKWebView) async -> [NetEntry] {
        let script = "JSON.stringify(window.__beansBuff || [])"
        let raw = try? await web.evaluateJavaScript(script)
        guard let text = raw as? String, text.count > 2,
              let data = text.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }
        return array.compactMap { dict in
            guard let u = dict["u"] as? String, !u.isEmpty else { return nil }
            return NetEntry(url: u, body: (dict["b"] as? String) ?? "")
        }
    }

    func harvest(url: URL, waitSeconds: Double, stopWhen: (([NetEntry]) -> Bool)? = nil) async -> [NetEntry] {
        await detach()
        let web = await makeWebView()
        await attach(web)
        await keep(web)

        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(
            "https://y.qq.com/",
            forHTTPHeaderField: "Referer"
        )
        await load(web, request)

        let steps = max(1, Int(waitSeconds / 0.7))
        var latest: [NetEntry] = []
        for _ in 0..<steps {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { break }
            latest = await drain(web)
            if let stopWhen, !latest.isEmpty, stopWhen(latest) { break }
        }
        await detach()
        return latest
    }
}

// MARK: - QQ 音乐 MV

struct QQMVItem {
    let vid: String
    let title: String
    let singer: String
    let duration: Int
    let cover: String?
}

/// 一条 MV 视频的一个切片：可能指向同一个 .ts 文件的不同字节区间
struct QQMVSegment {
    let url: URL
    /// 该段在文件里的起始字节；nil 表示从文件开头算
    let offset: Int64?
    /// 该段长度；nil 表示一直到文件结尾
    let length: Int64?
    /// 这段对应多长播放时间（#EXTINF）
    let duration: Double
}

/// 一条 MV 的整段视频切片清单
struct QQMVSplit {
    let playlist: URL
    let segments: [QQMVSegment]
    let expectedBytes: Int64
}

final class QQMusicMVService {
    static let shared = QQMusicMVService()

    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// 搜 MV 列表：直接问接口（不用登录、不用签名）。
    /// 接口偶尔会说「问太快了」，歇一下再问一次；还不行这次就只出别的平台。
    func search(keyword: String, limit: Int = 12) async -> [QQMVItem] {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let hit = cached(key) {
            return Array(hit.prefix(limit))
        }
        guard let items = await requestSearch(keyword: keyword, limit: limit) else { return [] }
        store(items, for: key)
        BeansLogger.shared.log("QQ MV 搜索「\(keyword)」接口命中 \(items.count) 条", level: .debug)
        return Array(items.prefix(limit))
    }

    // MARK: 结果缓存（搜过的词 5 分钟内不再重复问，省得撞限流）

    private var cache: [String: (items: [QQMVItem], time: Date)] = [:]
    private let cacheLock = NSLock()

    private func cached(_ key: String) -> [QQMVItem]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = cache[key], Date().timeIntervalSince(entry.time) < 300 else { return nil }
        return entry.items
    }

    private func store(_ items: [QQMVItem], for key: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if cache.count > 40 { cache.removeAll() }
        cache[key] = (items, Date())
    }

    // MARK: 接口搜索

    private func requestSearch(keyword: String, limit: Int, allowRetry: Bool = true) async -> [QQMVItem]? {
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return nil }
        let payload: [String: Any] = [
            "comm": ["ct": "19", "cv": "1859", "uin": "0"],
            "req": [
                "method": "DoSearchForQQMusicDesktop",
                "module": "music.search.SearchCgiService",
                "param": [
                    "num_per_page": max(limit, 10),
                    "page_num": 1,
                    "query": keyword,
                    "search_type": 4
                ]
            ]
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = body

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            let code = ((object["req"] as? [String: Any])?["code"] as? Int) ?? -1
            if code != 0 {
                // 2001 = 短时间问太勤，歇一下再问一次
                if allowRetry {
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    return await requestSearch(keyword: keyword, limit: limit, allowRetry: false)
                }
                BeansLogger.shared.log("QQ MV 接口限流（code \(code)），这次先不出 QQ 结果", level: .warn)
                return nil
            }
            return Self.items(fromSearchResponse: object, limit: limit)
        } catch {
            BeansLogger.shared.log("QQ MV 接口搜索失败：\(error.localizedDescription)", level: .warn)
            return nil
        }
    }

    /// 接口返回是 {"req":{"data":{"body":{...}}}}，body 有时还是被转义的字符串
    static func items(fromSearchResponse object: [String: Any], limit: Int) -> [QQMVItem] {
        guard let req = object["req"] as? [String: Any],
              let data = req["data"] as? [String: Any] else { return [] }
        var body = data["body"]
        if let text = body as? String {
            body = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        }
        guard let bodyObject = body as? [String: Any],
              let mv = bodyObject["mv"] as? [String: Any],
              let list = mv["list"] as? [[String: Any]] else { return [] }

        var results: [QQMVItem] = []
        var seen = Set<String>()
        for item in list {
            let vid = (item["v_id"] as? String)
                ?? (item["vid"] as? String)
                ?? (item["mvid"] as? String)
                ?? ""
            guard !vid.isEmpty, seen.insert(vid).inserted else { continue }

            let title = plain((item["mv_name"] as? String) ?? (item["title"] as? String) ?? "")
            let singer = plain((item["singer_name"] as? String) ?? "")
            guard title.count >= 2, !singer.isEmpty else { continue }

            let lower = title.lowercased()
            if ["ktv", "翻唱", "伴奏", "混剪", "片段", "预告", "dj版", "自制"].contains(where: { lower.contains($0) }) {
                continue
            }

            let duration = (item["duration"] as? Int) ?? Int((item["duration"] as? Double) ?? 0)
            results.append(QQMVItem(vid: vid, title: title, singer: singer, duration: duration, cover: cover(item)))
            if results.count >= limit { break }
        }
        return results
    }

    private static func plain(_ text: String) -> String {
        let stripped = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return stripped
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cover(_ dict: [String: Any]) -> String? {
        let raw = (dict["mv_pic_url"] as? String)
            ?? (dict["cover_pic"] as? String)
            ?? (dict["picurl"] as? String)
            ?? (dict["imgurl"] as? String)
        guard var text = raw, !text.isEmpty else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        return text.replacingOccurrences(of: "http://", with: "https://")
    }

// MARK: 播放地址

    /// 拿一条 MV 的切片清单。
    /// 地址本身很稳定，所以存一份在磁盘上，有效期 20 小时，期间点开直接用，不再开网页。
    /// refresh = true 时强制重新取（缓存地址播不出来时用）。
    func source(vid: String, refresh: Bool = false) async -> QQMVSplit? {
        guard !vid.isEmpty else { return nil }
        if !refresh, let stored = storedSplit(vid: vid) {
            BeansLogger.shared.log("QQ MV 用缓存地址 \(vid)：\(stored.segments.count) 段", level: .info)
            return stored
        }
        playLock.lock()
        let memory = splitCache[vid]
        playLock.unlock()
        if !refresh, let memory, Date().timeIntervalSince(memory.time) < 600 {
            return memory.split
        }

        guard let page = URL(string: "https://y.qq.com/n/ryqq_v2/mv/\(vid)") else { return nil }
        let entries = await HiddenWebHarvester.shared.harvest(url: page, waitSeconds: 16) { list in
            Self.pick(from: list) != nil
        }
        guard let found = Self.pick(from: entries) else {
            BeansLogger.shared.log("QQ MV 取址 \(vid)：线索 \(entries.count) 条，没取到", level: .warn)
            return nil
        }
        guard let text = await Self.fetchText(found) else {
            BeansLogger.shared.log("QQ MV 取址 \(vid)：清单打不开 \(found.absoluteString.prefix(70))", level: .warn)
            return nil
        }
        let segments = Self.segments(from: text, base: found)
        guard !segments.isEmpty else {
            BeansLogger.shared.log("QQ MV 取址 \(vid)：清单里没有切片", level: .warn)
            return nil
        }
        let bytes = segments.reduce(Int64(0)) { $0 + ($1.length ?? 0) }
        BeansLogger.shared.log(
            "QQ MV 取址 \(vid)：\(segments.count) 段 共 \(max(bytes / 1024 / 1024, 1))MB",
            level: .info
        )

        let split = QQMVSplit(playlist: found, segments: segments, expectedBytes: bytes)
        playLock.lock()
        if splitCache.count > 12 { splitCache.removeAll() }
        splitCache[vid] = (split, Date())
        playLock.unlock()
        storeSplit(split, vid: vid)
        return split
    }

    private var splitCache: [String: (split: QQMVSplit, time: Date)] = [:]
    private let playLock = NSLock()

    // MARK: 地址缓存（只存地址，不存视频）

    private struct StoredSegment: Codable {
        let url: String
        let offset: Int64?
        let length: Int64?
        let duration: Double
    }

    private struct StoredSplit: Codable {
        let vid: String
        let playlist: String
        let segments: [StoredSegment]
        let savedAt: Date
    }

    private static let storeMaxAge: TimeInterval = 20 * 3600

    private var storeURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("qqmv-sources.json")
    }

    private func loadStore() -> [String: StoredSplit] {
        guard let url = storeURL, let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: StoredSplit].self, from: data)) ?? [:]
    }

    private func saveStore(_ store: [String: StoredSplit]) {
        guard let url = storeURL, let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func storeSplit(_ split: QQMVSplit, vid: String) {
        var store = loadStore()
        let now = Date()
        store = store.filter { now.timeIntervalSince($0.value.savedAt) < Self.storeMaxAge * 3 }
        let pieces = split.segments.map {
            StoredSegment(url: $0.url.absoluteString, offset: $0.offset, length: $0.length, duration: $0.duration)
        }
        store[vid] = StoredSplit(vid: vid, playlist: split.playlist.absoluteString, segments: pieces, savedAt: now)
        if store.count > 60 {
            let keep = store.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(60)
            store = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        saveStore(store)
    }

    private func storedSplit(vid: String) -> QQMVSplit? {
        guard let item = loadStore()[vid], Date().timeIntervalSince(item.savedAt) < Self.storeMaxAge else { return nil }
        guard let playlist = URL(string: item.playlist) else { return nil }
        let segments = item.segments.compactMap { piece -> QQMVSegment? in
            guard let url = URL(string: piece.url) else { return nil }
            return QQMVSegment(url: url, offset: piece.offset, length: piece.length, duration: piece.duration)
        }
        guard !segments.isEmpty else { return nil }
        let bytes = segments.reduce(Int64(0)) { $0 + ($1.length ?? 0) }
        return QQMVSplit(playlist: playlist, segments: segments, expectedBytes: bytes)
    }

    /// 缓存的地址播不出来时把这条记录丢掉，下一轮重新取
    func dropStoredSplit(vid: String) {
        var store = loadStore()
        guard store.removeValue(forKey: vid) != nil else { return }
        saveStore(store)
    }

    /// 解析清单：同一个 .ts 被按字节区间切段的写法（#EXT-X-BYTERANGE）也认
    static func segments(from text: String, base: URL) -> [QQMVSegment] {
        var result: [QQMVSegment] = []
        var pendingLength: Int64?
        var pendingOffset: Int64?
        var pendingDuration: Double = 0
        var cursor: Int64 = 0
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF:") {
                let value = line.replacingOccurrences(of: "#EXTINF:", with: "")
                    .split(separator: ",").first.map(String.init) ?? ""
                pendingDuration = Double(value) ?? 0
                continue
            }
            if line.hasPrefix("#EXT-X-BYTERANGE:") {
                let spec = line.replacingOccurrences(of: "#EXT-X-BYTERANGE:", with: "").split(separator: "@")
                if let length = Int64(spec.first ?? ""), length > 0 {
                    pendingLength = length
                    if spec.count > 1, let offset = Int64(spec[1]) { pendingOffset = offset }
                }
                continue
            }
            if line.hasPrefix("#") { continue }
            guard let url = URL(string: line, relativeTo: base)?.absoluteURL else { continue }
            let offset = pendingOffset ?? (pendingLength != nil ? cursor : nil)
            result.append(QQMVSegment(url: url, offset: offset, length: pendingLength, duration: pendingDuration))
            if let length = pendingLength, let start = offset { cursor = start + length }
            pendingLength = nil
            pendingOffset = nil
            pendingDuration = 0
        }
        return result
    }

    private static func fetchText(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    // MARK: 解析网页线索

    static func items(from entries: [NetEntry]) -> [QQMVItem] {
        var results: [QQMVItem] = []
        for entry in entries {
            if entry.url.hasPrefix("DOM:") {
                if let item = item(fromDOM: entry.url) { results.append(item) }
            } else {
                results.append(contentsOf: items(fromBody: entry.body))
            }
        }
        return results
    }

    /// 兜底：DOM 里抓到的 "DOM:vid|歌名 歌手" 这种线索
    private static func item(fromDOM text: String) -> QQMVItem? {
        let payload = String(text.dropFirst(4))
        let parts = payload.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first else { return nil }
        let vid = String(first).trimmingCharacters(in: .whitespaces)
        guard !vid.isEmpty else { return nil }
        let rawText = parts.count > 1 ? String(parts[1]) : ""
        let pieces = rawText
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "·" })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard let title = pieces.first, !title.isEmpty else { return nil }
        let singer = pieces.count > 1 ? pieces[1] : ""
        return QQMVItem(vid: vid, title: title, singer: singer, duration: 0, cover: nil)
    }

    private static func items(fromBody body: String) -> [QQMVItem] {
        guard body.count > 20 else { return [] }
        var text = body
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            text = String(text[start...end])
        } else {
            return []
        }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var results: [QQMVItem] = []
        collect(from: object, into: &results)
        return results
    }

    private static func collect(from object: Any, into results: inout [QQMVItem]) {
        if let dict = object as? [String: Any] {
            let vid = (dict["v_id"] as? String)
                ?? (dict["vid"] as? String)
                ?? (dict["mvid"] as? String)
                ?? (dict["mv_id"] as? String)
                ?? ""
            if !vid.isEmpty {
                let title = plain((dict["mv_name"] as? String)
                    ?? (dict["title"] as? String)
                    ?? (dict["mvname"] as? String)
                    ?? (dict["songname"] as? String)
                    ?? "")
                let singer = plain((dict["singer_name"] as? String)
                    ?? (dict["singername"] as? String)
                    ?? (dict["singer"] as? String)
                    ?? "")
                if title.count >= 2 {
                    results.append(QQMVItem(
                        vid: vid,
                        title: title,
                        singer: singer,
                        duration: seconds(dict),
                        cover: cover(dict)
                    ))
                }
            }
            for value in dict.values { collect(from: value, into: &results) }
        } else if let array = object as? [Any] {
            for value in array { collect(from: value, into: &results) }
        }
    }

    private static func seconds(_ dict: [String: Any]) -> Int {
        if let value = dict["duration"] as? Int { return value }
        if let value = dict["duration"] as? Double { return Int(value) }
        if let text = dict["duration"] as? String {
            let parts = text.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 { return parts[0] * 60 + parts[1] }
            if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
            return Int(text) ?? 0
        }
        return 0
    }

    // MARK: 挑地址

    /// 从抓到的请求里挑一条最像正片的。
    /// 关键：请求地址本身也是候选（HLS 的 m3u8 常常只出现在请求地址里，
    /// 播放器拿到的是 blob，光看 currentSrc 是抓不到的）。
    static func pick(from entries: [NetEntry]) -> URL? {
        var candidates: [String] = []
        for entry in entries {
            if entry.url.hasPrefix("MEDIA:") {
                candidates.append(String(entry.url.dropFirst(6)))
            } else if !entry.url.hasPrefix("DOM:") {
                let lower = entry.url.lowercased()
                if lower.contains(".m3u8") || lower.contains(".mp4") {
                    candidates.append(entry.url)
                }
            }
            if !entry.body.isEmpty {
                candidates.append(contentsOf: urls(in: entry.body))
            }
        }
        var seen = Set<String>()
        let ranked = candidates
            .map { $0.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "&amp;", with: "&") }
            .filter { seen.insert($0).inserted }
            .map { (text: $0, score: Self.score($0)) }
            .filter { $0.score > 0 }
            .sorted { $0.score > $1.score }

        for item in ranked {
            if let url = normalized(item.text) { return url }
        }
        return nil
    }

    private static func urls(in text: String) -> [String] {
        let pattern = #"https?://[^"'\s<>\\]+?\.(?:mp4|m3u8)[^"'\s<>\\]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static func score(_ text: String) -> Int {
        let lower = text.lowercased()
        var value = 0
        if lower.contains(".m3u8") { value += 46 } else if lower.contains(".mp4") { value += 40 }
        if lower.contains("music.tc.qq.com") { value += 26 }
        if lower.contains("m800") || lower.contains("720") || lower.contains("1080") || lower.contains("m1000") { value += 18 }
        if lower.contains("vkey") { value += 10 }
        if lower.contains("preroll") || lower.contains("advert") || lower.contains("/ad/") || lower.contains("trailer") { value -= 60 }
        if lower.hasPrefix("blob:") { value -= 80 }
        return value
    }

    private static func normalized(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "&amp;", with: "&")
        if value.hasPrefix("//") { value = "https:" + value }
        guard value.lowercased().hasPrefix("http") else { return nil }
        return URL(string: value)
    }
}

/// 和网易云那套同一个尺子：歌名对得上、歌手对得上、时长贴不贴
enum QQMusicMVMatcher {
    static func score(item: QQMVItem, song: Song) -> Int? {
        let songKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(song.name))
        let titleKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(item.title))
        guard songKey.count >= 2 else { return nil }
        guard titleKey == songKey || titleKey.contains(songKey) || songKey.contains(titleKey) else { return nil }

        let artistKey = BiliMVMatcher.normalize(BiliMVMatcher.primaryArtist(song.artists))
        let singerKey = BiliMVMatcher.normalize(item.singer)
        guard !artistKey.isEmpty, !singerKey.isEmpty else { return nil }
        guard singerKey.contains(artistKey) || artistKey.contains(singerKey) else { return nil }

        for word in ["翻唱", "伴奏", "remix", "dj", "ktv", "片段", "预告", "混剪", "自制"] where item.title.lowercased().contains(word) {
            return nil
        }

        var value = 40 + 33
        if song.duration > 30, item.duration > 0 {
            let diff = abs(Double(item.duration) - song.duration)
            if diff <= 5 { value += 25 }
            else if diff <= 15 { value += 12 }
            else if diff > 60 { return nil }
        }
        return value
    }

    static func find(song: Song) async -> BiliMV? {
        let artist = BiliMVMatcher.primaryArtist(song.artists)
        guard BiliMVMatcher.normalize(song.name).count >= 2, !BiliMVMatcher.normalize(artist).isEmpty else { return nil }
        let items = await QQMusicMVService.shared.search(keyword: "\(song.name) \(artist)", limit: 8)
        var best: (score: Int, item: QQMVItem)?
        for item in items {
            guard let value = score(item: item, song: song) else { continue }
            if value > (best?.score ?? 0) { best = (value, item) }
        }
        guard let best, best.score >= 75 else { return nil }
        return BiliMV(
            bvid: "",
            title: best.item.title,
            author: best.item.singer,
            cover: best.item.cover,
            durationSeconds: best.item.duration,
            playCount: 0,
            score: best.score,
            neteaseId: nil,
            platform: "qq",
            fallbackBvid: nil,
            qqVid: best.item.vid
        )
    }
}