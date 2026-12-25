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
/// 之所以走网页，是因为 QQ 音乐的两个接口一个加密一个签名，直接调拿不到地址。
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
          var keep = /^DOM:|^MEDIA:|mv|video|stream|qqmusic|\.mp4|\.m3u8/i.test(u)
                  || /"vid"|mvlist|video_info|\.mp4|\.m3u8/i.test(b);
          if (!keep) { return; }
          // 同一条只留一次，否则 DOM 每秒重抓会把接口 JSON 挤出去
          var key = u + '#' + (b ? b.length : 0);
          if (window.__beansSeen[key]) { return; }
          window.__beansSeen[key] = 1;
          // 响应体不能截太狠，截断了 JSON 就解析不出来
          window.__beansBuff.push({ u: u.slice(0, 2000), b: b.slice(0, 600000) });
          if (window.__beansBuff.length > 12) { window.__beansBuff.shift(); }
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
        xhr.addEventListener('load', function () {
          try { push(xhr.__beansURL, xhr.responseText); } catch (e) {}
        });
        return rawSend.apply(this, arguments);
      };
      setInterval(function () {
        try {
          var list = document.querySelectorAll('video, audio, source');
          for (var i = 0; i < list.length; i++) {
            var src = list[i].currentSrc || list[i].src;
            if (src) { push('MEDIA:' + src, ''); }
          }
        } catch (e) {}
        // 搜索页默认可能停在「单曲」，帮它点一下 MV 这个标签（只点一次）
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
        // 接口数据拿不到时，直接把页面里 MV 链接和文字抓出来兜底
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

        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 780), configuration: config)
        web.isOpaque = false
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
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

final class QQMusicMVService {
    static let shared = QQMusicMVService()

    private static func searchURL(_ keyword: String) -> URL? {
        let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "https://y.qq.com/n/ryqq/search?w=\(encoded)&t=mv")
    }

    /// 搜 MV 列表：页面自己的请求里就有 vid / 歌名 / 歌手，直接挖出来
    func search(keyword: String, limit: Int = 12) async -> [QQMVItem] {
        guard let url = Self.searchURL(keyword) else { return [] }
        let entries = await HiddenWebHarvester.shared.harvest(url: url, waitSeconds: 12) { list in
            !Self.items(from: list).isEmpty
        }
        BeansLogger.shared.log("QQ MV 网页线索 \(entries.count) 条", level: .debug)
        var items: [QQMVItem] = []
        var seen = Set<String>()
        for item in Self.items(from: entries) where !item.vid.isEmpty {
            guard seen.insert(item.vid).inserted else { continue }
            items.append(item)
            if items.count >= limit { break }
        }
        BeansLogger.shared.log("QQ MV 搜索「\(keyword)」线索 \(entries.count) 条，命中 \(items.count) 条", level: .debug)
        return items
    }

    /// 播放地址：打开这个 MV 的网页，从它请求的资源里挑一条能播的
    func playURL(vid: String) async -> URL? {
        guard !vid.isEmpty, let url = URL(string: "https://y.qq.com/n/ryqq/mv/\(vid)") else { return nil }
        let entries = await HiddenWebHarvester.shared.harvest(url: url, waitSeconds: 11) { list in
            Self.pick(from: list) != nil
        }
        let found = Self.pick(from: entries)
        BeansLogger.shared.log(
            "QQ MV 取址 \(vid)：线索 \(entries.count) 条，\(found == nil ? "没取到" : "拿到地址")",
            level: found == nil ? .warn : .info
        )
        return found
    }

    // MARK: 解析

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
        // JSONP：只留最外层对象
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
            let vidText = (dict["vid"] as? String)
                ?? (dict["mvid"] as? String)
                ?? (dict["mv_id"] as? String)
                ?? (dict["mvId"] as? String)
            let vidNumber = (dict["vid"] as? Int).map(String.init)
            if let vid = vidText ?? vidNumber, !vid.isEmpty {
                let title = (dict["title"] as? String)
                    ?? (dict["mv_name"] as? String)
                    ?? (dict["mvname"] as? String)
                    ?? (dict["songname"] as? String)
                    ?? (dict["name"] as? String)
                    ?? ""
                let singer = (dict["singername"] as? String)
                    ?? (dict["singer_name"] as? String)
                    ?? (dict["singerName"] as? String)
                    ?? (dict["singer"] as? String)
                    ?? ""
                if !title.isEmpty {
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

    private static func cover(_ dict: [String: Any]) -> String? {
        let raw = (dict["cover_pic"] as? String)
            ?? (dict["picurl"] as? String)
            ?? (dict["pic"] as? String)
            ?? (dict["imgurl"] as? String)
        guard var text = raw, !text.isEmpty else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        return text.replacingOccurrences(of: "http://", with: "https://")
    }

    // MARK: 挑地址

    /// 从抓到的请求里挑一条最像正片的：mp4 优先，其次 m3u8；带 720/1080 的加分，广告降权
    static func pick(from entries: [NetEntry]) -> URL? {
        var candidates: [String] = []
        for entry in entries {
            if entry.url.hasPrefix("MEDIA:") {
                candidates.append(String(entry.url.dropFirst(6)))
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
        if lower.contains(".mp4") { value += 40 } else if lower.contains(".m3u8") { value += 30 }
        if lower.contains("m800") || lower.contains("720") || lower.contains("1080") || lower.contains("m1000") { value += 20 }
        if lower.contains("vkey") { value += 10 }
        if lower.contains("preroll") || lower.contains("advert") || lower.contains("/ad/") || lower.contains("trailer") { value -= 60 }
        if lower.contains("blob:") { value -= 80 }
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

        for word in ["翻唱", "伴奏", "remix", "dj", "ktv", "片段", "预告"] where item.title.lowercased().contains(word) {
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