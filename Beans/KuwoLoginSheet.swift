import SwiftUI
import WebKit

/// 酷我音乐登录：网页登录（在 App 里打开酷我网页版）或直接粘贴 cookie。
/// 登录态只用来把 cookie 带给酷我接口，好处是拿到完整音频，不再听那段“酷我音乐已开启…”的试听口播。
struct KuwoLoginSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .web

    enum Mode: String, CaseIterable, Identifiable {
        case web = "网页登录"
        case paste = "粘贴Cookie"
        var id: String { rawValue }
    }

    var body: some View {
        let _ = theme.accent
        ZStack {
            GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            VStack(spacing: 16) {
                Capsule()
                    .fill(Color.beansComment.opacity(0.3))
                    .frame(width: 38, height: 4)
                    .padding(.top, 12)

                HStack {
                    Text("登录酷我音乐")
                        .font(BeansFont.appFont(20, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Button {
                        BeansHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.beansComment)
                    }
                    .buttonStyle(GlassPressButtonStyle(scale: 0.9))
                }
                .padding(.horizontal, 24)

                Picker("登录方式", selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 24)

                Group {
                    switch mode {
                    case .web:
                        KuwoWebLoginPanel(onSuccess: { dismiss() })
                    case .paste:
                        KuwoCookieImportPanel(onSuccess: { dismiss() })
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - 网页登录

struct KuwoWebLoginPanel: View {
    @EnvironmentObject private var theme: ThemeStore
    @State private var pageLoaded = false
    @State private var syncing = false
    @State private var message = ""
    @State private var webView: WKWebView?
    let onSuccess: () -> Void

    var body: some View {
        let _ = theme.accent
        VStack(spacing: 10) {
            Text("下方是酷我网页版（已缩小显示整页）。点右上角「登录」，可以用微信扫码或手机号登录；登录完再点「同步登录状态」")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)

            ZStack {
                KuwoWebView(onLoaded: { pageLoaded = true }, onReady: { webView = $0 })
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    .padding(.horizontal, 20)

                if !pageLoaded {
                    ProgressView("正在加载酷我…")
                        .tint(Color.beansAmber)
                }
            }
            .frame(maxHeight: .infinity)

            if !message.isEmpty {
                Text(message)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(message.hasPrefix("✓") ? Color.beansSage : Color.red.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }

            Button {
                syncNow()
            } label: {
                HStack(spacing: 6) {
                    if syncing {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    Text(syncing ? "正在读取登录状态…" : "同步登录状态")
                }
                .font(BeansFont.appFont(14, .semibold))
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.beansAmber, in: Capsule())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.96))
            .disabled(syncing)
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }

    private func syncNow() {
        syncing = true
        message = ""
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            var dict: [String: String] = [:]
            for cookie in cookies where cookie.domain.lowercased().contains("kuwo") {
                dict[cookie.name] = cookie.value
            }
            // 有些站点的登录态只写在页面自己的 document.cookie 里，
            // store 里没有凭证时再让页面交一次兜底。
            if !KuwoAuth.hasLoginCookie(KuwoAuth.cookieHeader(from: dict)), let view = webView {
                view.evaluateJavaScript("document.cookie") { value, _ in
                    var merged = dict
                    if let text = value as? String {
                        for (name, value) in KuwoAuth.parseCookieHeader(text) { merged[name] = value }
                    }
                    DispatchQueue.main.async { finishSync(merged) }
                }
            } else {
                DispatchQueue.main.async { finishSync(dict) }
            }
        }
    }

    private func finishSync(_ dict: [String: String]) {
        let header = KuwoAuth.cookieHeader(from: dict)
        let names = dict.keys.sorted().joined(separator: "、")
        syncing = false
        guard KuwoAuth.hasLoginCookie(header) else {
            message = dict.isEmpty
                ? "没读到酷我的 cookie，可能是网页还没加载完或登录没提交成功，稍等一下再点一次"
                : "读到了 \(dict.count) 个 cookie（\(names)），但没有登录凭证。再确认一下网页里是不是真的显示已登录，然后立刻点一次同步"
            return
        }
        KuwoAuth.shared.save(cookie: header, nickname: nil)
        message = "✓ 酷我音乐登录成功"
        BeansHaptics.success()
        ToastCenter.shared.show("酷我音乐登录成功")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            onSuccess()
        }
    }
}

// MARK: - 粘贴 Cookie

struct KuwoCookieImportPanel: View {
    @EnvironmentObject private var theme: ThemeStore
    @State private var cookieText = ""
    @State private var message = ""
    let onSuccess: () -> Void

    var body: some View {
        let _ = theme.accent
        VStack(spacing: 12) {
            Text("电脑浏览器打开 https://www.kuwo.cn 登录后，F12 → Application → Cookies，把整段 cookie（a=1; b=2 那种）粘到下面")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)

            TextEditor(text: $cookieText)
                .font(BeansFont.appFont(11, .regular, .monospaced))
                .beansScrollContentBackgroundHidden()
                .padding(10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(height: 160)
                .padding(.horizontal, 20)

            if !message.isEmpty {
                Text(message)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(message.hasPrefix("✓") ? Color.beansSage : Color.red.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }

            Button {
                importCookie()
            } label: {
                Label("保存 Cookie", systemImage: "arrow.down.doc")
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.beansAmber, in: Capsule())
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.96))
            .padding(.horizontal, 20)

            Spacer(minLength: 8)
        }
        .padding(.top, 8)
    }

    private func importCookie() {
        let dict = KuwoAuth.parseCookieHeader(cookieText)
        let header = KuwoAuth.cookieHeader(from: dict)
        guard KuwoAuth.hasLoginCookie(header) else {
            message = "这段 cookie 里没有登录凭证（kw_token），请确认复制的是登录后的完整 cookie"
            return
        }
        KuwoAuth.shared.save(cookie: header, nickname: nil)
        message = "✓ 酷我音乐登录成功"
        BeansHaptics.success()
        ToastCenter.shared.show("酷我音乐登录成功")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            onSuccess()
        }
    }
}

// MARK: - WKWebView 封装（酷我网页版）

struct KuwoWebView: UIViewRepresentable {
    let onLoaded: () -> Void
    var onReady: ((WKWebView) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoaded: onLoaded)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"
        // 酷我网页版是宽屏布局，1:1 在手机上会把右侧的「登录」挤到屏幕外，
        // 整页缩到 0.62，右上角登录入口和微信扫码按钮才点得到。
        webView.pageZoom = 0.62
        webView.navigationDelegate = context.coordinator
        if let url = URL(string: "https://www.kuwo.cn/") {
            webView.load(URLRequest(url: url))
        }
        if let onReady {
            DispatchQueue.main.async { onReady(webView) }
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onLoaded: () -> Void

        init(onLoaded: @escaping () -> Void) {
            self.onLoaded = onLoaded
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.onLoaded()
            }
        }
    }
}