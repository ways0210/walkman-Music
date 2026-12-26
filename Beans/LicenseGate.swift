import SwiftUI
import UIKit
import Foundation

/// 设备授权闸门。
///
/// 只做一件事：启动时问一句服务器「这台设备准不准」，不准就挡在门口。
/// 防的是「下载成品包改个名字再发出去」那种，不是防会改代码的人。
/// 断网不锁死：授权过的设备在宽限期内离线照样能用。
@MainActor
final class LicenseGate: ObservableObject {
    static let shared = LicenseGate()

    enum Phase: Equatable {
        case checking
        case granted
        /// 服务器明确说不认识这台设备
        case needActivation
        /// 没网或者服务器不通，而且以前没授权过
        case networkFailed
    }

    @Published private(set) var phase: Phase = .checking

    /// 校验服务地址：部署完 Cloudflare Worker 后填这里
    private let endpoint = "https://sushenting-license.ways0520.workers.dev/check"

    private let grantedAtKey = "beans.license.grantedAt"
    /// 授权之后离线也能用多少天，避免断网把自己关在门外
    private let graceDays: Double = 30

    /// 本地还有效的授权记录（启动时用来判断要不要等网络）
    private(set) var hasLocalGrant: Bool = false

    var deviceCode: String { DeviceIdentity.userID }

    /// 地址还没填之前一律放行，避免自己把自己锁在门外
    private var isConfigured: Bool {
        !endpoint.contains("REPLACE-WITH")
    }

    var isBlocking: Bool { isConfigured && phase != .granted }

    private init() {
        // 授权过的老用户一开 App 就直接放行，不闪一下授权页、也不用等网络
        if let stamp = UserDefaults.standard.object(forKey: grantedAtKey) as? Date,
           Date().timeIntervalSince(stamp) < graceDays * 86400 {
            hasLocalGrant = true
            phase = .granted
        }
    }

    func start() async {
        if hasLocalGrant {
            // 已经在用了，安静地续一下授权时间就行，不用挡人
            await refresh()
            return
        }
        await refresh()
    }

    func refresh() async {
        guard var components = URLComponents(string: endpoint) else {
            phase = .networkFailed
            return
        }
        components.queryItems = [URLQueryItem(name: "device", value: deviceCode)]
        guard let url = components.url else {
            phase = .networkFailed
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let payload = try? JSONDecoder().decode(Payload.self, from: data)
            else {
                phase = .networkFailed
                return
            }
            if payload.ok {
                // 记一笔时间，之后离线也能续上
                UserDefaults.standard.set(Date(), forKey: grantedAtKey)
                hasLocalGrant = true
                phase = .granted
            } else {
                phase = .needActivation
            }
        } catch {
            if phase == .granted { return }
            phase = .networkFailed
        }
    }

    private struct Payload: Decodable {
        let ok: Bool
    }
}

/// 没授权时挡在最前面的那一屏
struct LicenseGateView: View {
    @ObservedObject var gate: LicenseGate
    @State private var working = false
    @State private var copied = false

    private var title: String {
        switch gate.phase {
        case .networkFailed: return "需要联网验证一次"
        case .needActivation: return "这台设备还没授权"
        default: return "正在验证"
        }
    }

    private var message: String {
        switch gate.phase {
        case .networkFailed:
            return "连不上授权服务器。第一次使用需要联网验证一下，之后断网也能正常听。"
        case .needActivation:
            return "随身听是个人自用软件。把下面这串设备码发给作者，加进名单后点「重新验证」就能进。"
        default:
            return "稍等一下。"
        }
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 8)

                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.primary)

                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 26)

                VStack(spacing: 8) {
                    Text("设备码")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)

                    Text(gate.deviceCode)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )

                    Button {
                        UIPasteboard.general.string = gate.deviceCode
                        BeansHaptics.tap()
                        copied = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            Text(copied ? "已复制" : "复制设备码")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 26)
                .padding(.top, 4)

                Button {
                    working = true
                    Task {
                        await gate.refresh()
                        working = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        if working {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                        Text(working ? "正在验证…" : "重新验证")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor)
                    )
                    .foregroundStyle(Color.white)
                }
                .buttonStyle(.plain)
                .disabled(working)
                .padding(.horizontal, 26)
                .padding(.top, 6)

                Spacer(minLength: 0)

                Text("随身听 \(UpdateChecker.displayVersion)")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.secondary.opacity(0.7))
                    .padding(.bottom, 18)
            }
        }
    }
}