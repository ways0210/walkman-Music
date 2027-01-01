import Foundation
import SwiftUI
import WebKit

/// 迅雷网页版登录：在应用内打开 pan.xunlei.com，用户自己登录，
/// 登录成功后把网页里的凭据和请求头一起抄下来，再照着网页那套去请求接口。
struct NetdiskXunleiLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var bridge = XunleiWebBridge()
    @State private var checking = false
    @State private var message = ""
    @State private var diagnose = ""
    let onSuccess: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Text("1. 在下面登录迅雷 2. 登录后点开「我的云盘」让它把文件加载出来 3. 点最下面的按钮")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)

                ZStack {
                    XunleiWebView(bridge: bridge)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.horizontal, 12)

                    if !bridge.loaded {
                        ProgressView("正在打开迅雷网页版…")
                            .font(BeansFont.appFont(13))
                    }
                }
                .frame(maxHeight: .infinity)

                if !message.isEmpty {
                    Text(message)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(message.hasPrefix("✓") ? Color.green : Color.red.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }

                if !diagnose.isEmpty {
                    VStack(spacing: 6) {
                        ScrollView {
                            Text(diagnose)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 92)
                        .padding(8)
                        .background(Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        Button {
                            UIPasteboard.general.string = diagnose
                            ToastCenter.shared.show("诊断信息已复制")
                        } label: {
                            Text("复制诊断信息")
                                .font(BeansFont.appFont(12, .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                    .padding(.horizontal, 16)
                }

                Button {
                    confirm()
                } label: {
                    HStack(spacing: 6) {
                        if checking {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "checkmark.circle")
                        }
                        Text(checking ? "正在读取登录状态…" : "我登录好了")
                    }
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(checking)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
            .navigationTitle("登录迅雷")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func confirm() {
        checking = true
        message = ""
        diagnose = ""
        bridge.dumpStorage { text in
            let parsed = XunleiWebBridge.parse(text)
            let headers = bridge.capturedHeaders
            var access = parsed.access ?? bridge.lastAccess
            if access == nil, let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
                access = String(auth.dropFirst(7))
            }
            let refresh = parsed.refresh ?? bridge.lastRefresh
            guard (access?.isEmpty == false) || !headers.isEmpty else {
                checking = false
                message = "没读到登录状态。确认网页里已经登录进去了，再点一次这个按钮。"
                return
            }
            XunleiClient.shared.adopt(accessToken: access ?? "", refreshToken: refresh, expiresIn: parsed.expires, headers: headers)
            Task { @MainActor in
                do {
                    _ = try await XunleiClient.shared.list(parentID: "")
                    checking = false
                    BeansHaptics.success()
                    ToastCenter.shared.show("迅雷登录成功")
                    onSuccess()
                    dismiss()
                } catch {
                    checking = false
                    message = "读到凭据了，但验证没通过：\n\(error.localizedDescription)"
                    BeansLogger.shared.log("迅雷网页登录验证失败：\(error.localizedDescription)", level: .error)
                    let headerList = headers.isEmpty ? "一个都没抓到" : headers.keys.sorted().joined(separator: ", ")
                    let captured = bridge.capturedURL.isEmpty ? "没抓到" : bridge.capturedURL
                    diagnose = """
                    令牌长度：\(access?.count ?? 0)
                    有刷新令牌：\(refresh?.isEmpty == false ? "有" : "没有")
                    抄到的请求头：\(headerList)
                    网页最后的接口：\(captured)
                    错误：\(error.localizedDescription)
                    """
                }
            }
        }
    }
}

/// 网页与原生之间的桥
final class XunleiWebBridge: NSObject, ObservableObject, WKScriptMessageHandler {
    @Published var loaded = false
    @Published var lastAccess: String?
    @Published var lastRefresh: String?
    @Published var capturedURL = ""

    private(set) var capturedHeaders: [String: String] = [:]

    weak var webView: WKWebView?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any], let kind = dict["kind"] as? String else { return }
        switch kind {
        case "token":
            if let access = dict["access"] as? String, !access.isEmpty { lastAccess = access }
            if let refresh = dict["refresh"] as? String, !refresh.isEmpty { lastRefresh = refresh }
        case "req":
            guard let headers = dict["headers"] as? [String: Any] else { return }
            var merged: [String: String] = [:]
            for (key, value) in headers {
                if let text = value as? String, !text.isEmpty { merged[key] = text }
            }
            guard !merged.isEmpty else { return }
            if let url = dict["url"] as? String { capturedURL = url }
            for (key, value) in merged { capturedHeaders[key.lowercased()] = value }
        default:
            break
        }
    }

    func dumpStorage(completion: @escaping (String) -> Void) {
        guard let webView else {
            completion("")
            return
        }
        webView.evaluateJavaScript("window.__beansDumpStorage ? window.__beansDumpStorage() : ''") { value, _ in
            completion(value as? String ?? "")
        }
    }

    /// 从本地存储文本里捞 access_token / refresh_token
    static func parse(_ text: String) -> (access: String?, refresh: String?, expires: TimeInterval?) {
        func capture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(location: 0, length: (text as NSString).length)
            guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1 else {
                return nil
            }
            return (text as NSString).substring(with: match.range(at: 1))
        }

        let access = capture("\"access_token\"\\s*:\\s*\"([^\"]+)\"")
            ?? capture("\\\\\"access_token\\\\\"\\s*:\\s*\\\\\"([^\\\\\"]+)")
            ?? capture("access_token[=:]\\s*\"?([A-Za-z0-9._\\-]{20,})")
        let refresh = capture("\"refresh_token\"\\s*:\\s*\"([^\"]+)\"")
            ?? capture("\\\\\"refresh_token\\\\\"\\s*:\\s*\\\\\"([^\\\\\"]+)")
            ?? capture("refresh_token[=:]\\s*\"?([A-Za-z0-9._\\-]{20,})")
        var expires: TimeInterval?
        if let textValue = capture("\"expires_in\"\\s*:\\s*(\\d+)"), let value = TimeInterval(textValue) {
            expires = value
        }
        return (access, refresh, expires)
    }

    /// 尽量早地挂上钩子：抓令牌，同时把网页自己发出的请求头抄下来
    static let hookScript = """
    (function(){
      function post(obj){ try{ window.webkit.messageHandlers.beans.postMessage(obj); }catch(e){} }
      function scan(text){
        if(!text || typeof text !== 'string') return;
        try{
          var a = text.match(/"access_token"\\s*:\\s*"([^"]+)"/);
          var r = text.match(/"refresh_token"\\s*:\\s*"([^"]+)"/);
          var e = text.match(/"expires_in"\\s*:\\s*(\\d+)/);
          if(a || r){
            post({kind:'token', access: a ? a[1] : '', refresh: r ? r[1] : '', expires: e ? parseInt(e[1],10) : 0});
          }
        }catch(err){}
      }
      function want(url){ var s = String(url||''); return s.indexOf('xunlei.com') >= 0 && s.indexOf('/drive/') >= 0; }
      function report(url, method, headers){
        try{
          if(!want(url)) return;
          var out = {};
          if(headers && typeof headers.forEach === 'function'){
            headers.forEach(function(v,k){ out[k] = String(v); });
          } else if(headers && typeof headers === 'object'){
            for(var k in headers){ try{ out[k] = String(headers[k]); }catch(e){} }
          }
          post({kind:'req', url:String(url), method:String(method||'GET'), headers: out});
        }catch(err){}
      }
      var oOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(m,u){ try{ this.__beansURL = u; this.__beansMethod = m; }catch(e){} return oOpen.apply(this, arguments); };
      var oSet = XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.setRequestHeader = function(k,v){ try{ this.__beansH = this.__beansH || {}; this.__beansH[k] = v; }catch(e){} return oSet.apply(this, arguments); };
      var oSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(){
        var self = this;
        try{ report(self.__beansURL, self.__beansMethod, self.__beansH); }catch(e){}
        this.addEventListener('load', function(){
          try{
            var u = String(self.__beansURL || '');
            if(u.indexOf('auth/token') >= 0 || u.indexOf('signin') >= 0){ scan(self.responseText); }
          }catch(err){}
        });
        return oSend.apply(this, arguments);
      };
      var oFetch = window.fetch;
      if(oFetch){
        window.fetch = function(input, init){
          try{
            var url = (typeof input === 'string') ? input : (input && input.url);
            var m = (init && init.method) || 'GET';
            var h = (init && init.headers) || null;
            report(url, m, h);
          }catch(e){}
          var p = oFetch.apply(this, arguments);
          try{ p.then(function(res){ try{ res.clone().text().then(scan); }catch(e){} }); }catch(e){}
          return p;
        };
      }
      window.__beansDumpStorage = function(){
        var out = '';
        try{
          for(var i=0;i<localStorage.length;i++){ var k=localStorage.key(i); out += k + '=' + localStorage.getItem(k) + '\\n'; }
          for(var j=0;j<sessionStorage.length;j++){ var k2=sessionStorage.key(j); out += k2 + '=' + sessionStorage.getItem(k2) + '\\n'; }
        }catch(err){}
        return out;
      };
      setTimeout(function(){ scan(window.__beansDumpStorage()); }, 4000);
      setTimeout(function(){ scan(window.__beansDumpStorage()); }, 12000);
    })();
    """
}

struct XunleiWebView: UIViewRepresentable {
    let bridge: XunleiWebBridge

    func makeCoordinator() -> Coordinator {
        Coordinator(bridge: bridge)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.add(bridge, name: "beans")
        config.userContentController.addUserScript(
            WKUserScript(
                source: XunleiWebBridge.hookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"
        webView.navigationDelegate = context.coordinator
        bridge.webView = webView
        if let url = URL(string: "https://pan.xunlei.com/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let bridge: XunleiWebBridge

        init(bridge: XunleiWebBridge) {
            self.bridge = bridge
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            bridge.loaded = true
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            bridge.loaded = true
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            bridge.loaded = true
        }
    }
}