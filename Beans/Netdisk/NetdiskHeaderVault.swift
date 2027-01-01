import Foundation
import WebKit

/// 迅雷网盘的请求头"取鲜器"：
/// 迅雷要求每次请求都带 x-device-id 和一个有效期只有 5 分钟的 x-captcha-token，
/// 这两个东西没法自己造，只能让已登录的网页自己发一次请求，我们再抄下来。
/// 做法：在后台悄悄开一个网页版迅雷（共用登录状态），等它自己请求目录时把头抓走。
final class XunleiHeaderVault: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let shared = XunleiHeaderVault()

    private var webView: WKWebView?
    private var pending: CheckedContinuation<[String: String]?, Never>?
    private var timeoutWork: DispatchWorkItem?
    private var busy = false

    /// 拿一套最新的请求头；失败返回 nil
    func harvest(timeout: TimeInterval = 25) async -> [String: String]? {
        if busy { return nil }
        busy = true
        defer { busy = false }
        let headers: [String: String]? = await withCheckedContinuation { (continuation: CheckedContinuation<[String: String]?, Never>) in
            DispatchQueue.main.async {
                self.pending = continuation
                self.startLoading(timeout: timeout)
            }
        }
        return headers
    }

    private func startLoading(timeout: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)

        let view = makeWebViewIfNeeded()
        guard let url = URL(string: "https://pan.xunlei.com/?beans=\(Int(Date().timeIntervalSince1970))") else {
            finish(nil)
            return
        }
        view.load(URLRequest(url: url))
    }

    private func makeWebViewIfNeeded() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.add(self, name: "beans")
        config.userContentController.addUserScript(
            WKUserScript(source: Self.hook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"
        view.navigationDelegate = self
        webView = view
        return view
    }

    private func finish(_ headers: [String: String]?) {
        timeoutWork?.cancel()
        timeoutWork = nil
        guard let continuation = pending else { return }
        pending = nil
        continuation.resume(returning: headers)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any], (dict["kind"] as? String) == "req" else { return }
        guard let raw = dict["headers"] as? [String: Any] else { return }
        var merged: [String: String] = [:]
        for (key, value) in raw {
            if let text = value as? String, !text.isEmpty { merged[key.lowercased()] = text }
        }
        // 必须拿到验证码和 device，否则不算
        guard merged["x-captcha-token"] != nil, merged["x-device-id"] != nil else { return }
        finish(merged)
    }

    static let hook = """
    (function(){
      function post(obj){ try{ window.webkit.messageHandlers.beans.postMessage(obj); }catch(e){} }
      function want(url){ var s = String(url||''); return s.indexOf('api-pan.xunlei.com') >= 0 && s.indexOf('/drive/') >= 0; }
      function report(url, method, headers){
        try{
          if(!want(url)) return;
          var out = {};
          if(headers && typeof headers.forEach === 'function'){ headers.forEach(function(v,k){ out[k] = String(v); }); }
          else if(headers && typeof headers === 'object'){ for(var k in headers){ try{ out[k] = String(headers[k]); }catch(e){} } }
          if(!out['x-captcha-token'] && !out['X-Captcha-Token']) return;
          post({kind:'req', url:String(url), method:String(method||'GET'), headers: out});
        }catch(err){}
      }
      var oOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(m,u){ try{ this.__bURL = u; this.__bM = m; }catch(e){} return oOpen.apply(this, arguments); };
      var oSet = XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.setRequestHeader = function(k,v){ try{ this.__bH = this.__bH || {}; this.__bH[k] = v; }catch(e){} return oSet.apply(this, arguments); };
      var oSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(){
        try{ report(this.__bURL, this.__bM, this.__bH); }catch(e){}
        return oSend.apply(this, arguments);
      };
      var oFetch = window.fetch;
      if(oFetch){
        window.fetch = function(input, init){
          try{
            var url = (typeof input === 'string') ? input : (input && input.url);
            var m = (init && init.method) || 'GET';
            report(url, m, (init && init.headers) || null);
          }catch(e){}
          return oFetch.apply(this, arguments);
        };
      }
    })();
    """
}