import SwiftUI

/// 酷狗概念版扫码登录。
/// 跟主号是两套凭证，扫错了只会把主号再存一遍，所以这里要提示
/// 用概念版 App 扫。
struct KugouConceptLoginSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var conceptAuth = KugouConceptAuth.shared
    @State private var qr: KugouConceptAuth.QRLogin?
    @State private var status: QRStatus = .loading
    @State private var timer: Timer?

    var body: some View {
        let _ = theme.accent
        ZStack {
            GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            VStack(spacing: 18) {
                Capsule()
                    .fill(Color.beansComment.opacity(0.3))
                    .frame(width: 38, height: 4)
                    .padding(.top, 12)

                HStack {
                    Text("登录酷狗概念版")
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

                qrArea
                    .frame(width: 250, height: 250)
                    .padding(18)
                    .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 30, style: .continuous)) }
                    .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                    .shadow(color: .black.opacity(0.2), radius: 20, y: 10)

                statusView

                Text("请打开酷狗概念版 App 扫码。登录后它只干两件事：主号拿不到播放地址时用它的账号再试一次；每天听歌领会员。")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                Spacer(minLength: 0)
            }
        }
        .onAppear { startLogin() }
        .onDisappear { timer?.invalidate() }
    }

    @ViewBuilder
    private var qrArea: some View {
        ZStack {
            if let qr {
                QRCodeView(text: qr.url)
            } else {
                ProgressView().tint(Color.beansAmber)
            }
            if status == .expired || isError {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .font(.system(size: 34))
                    Text(isError ? errorText : "二维码已过期")
                        .font(BeansFont.appFont(13))
                    GlassButton(title: "刷新", systemName: "arrow.clockwise", prominent: true) {
                        startLogin()
                    }
                }
                .foregroundStyle(Color.beansLabel)
                .frame(width: 210, height: 210)
                .background(.black.opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private var statusView: some View {
        Group {
            switch status {
            case .loading:
                Text("正在生成概念版二维码...")
            case .waiting:
                Label("请用酷狗概念版 App 扫码", systemImage: "qrcode.viewfinder")
            case .scanned:
                Label("已扫码，请在手机上确认登录", systemImage: "checkmark.circle")
            case .success:
                Label("登录成功", systemImage: "checkmark.seal.fill")
            case .expired:
                Text("二维码已过期")
            case .error(let message):
                Text(message)
            }
        }
        .font(BeansFont.appFont(13))
        .foregroundStyle(isError ? Color.red.opacity(0.85) : Color.beansComment)
        .multilineTextAlignment(.center)
        .frame(height: 44)
    }

    private var isError: Bool {
        if case .error = status { return true }
        return false
    }

    private var errorText: String {
        if case .error(let message) = status { return message }
        return ""
    }

    private func startLogin() {
        timer?.invalidate()
        timer = nil
        status = .loading
        qr = nil
        Task {
            do {
                let newQR = try await conceptAuth.fetchQR()
                await MainActor.run {
                    qr = newQR
                    status = .waiting
                    startPolling(key: newQR.key)
                }
            } catch {
                await MainActor.run { status = .error(error.localizedDescription) }
            }
        }
    }

    private func startPolling(key: String) {
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            Task {
                do {
                    let state = try await conceptAuth.pollQR(key: key)
                    await MainActor.run { handle(state) }
                } catch {
                    // 网络抖动时等下一轮
                }
            }
        }
    }

    private func handle(_ state: KugouMusicAPI.QRState) {
        switch state {
        case .waiting:
            if status == .scanned { status = .waiting }
        case .scanned:
            status = .scanned
        case .expired:
            timer?.invalidate()
            timer = nil
            status = .expired
        case .success(let name):
            timer?.invalidate()
            timer = nil
            status = .success
            ToastCenter.shared.show("酷狗概念版已登录：\(name)")
            dismiss()
        case .error(let message):
            status = .error(message)
        }
    }
}
