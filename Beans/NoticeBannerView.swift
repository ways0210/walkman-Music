import SwiftUI
import Combine

// MARK: - 顶栏临时公告条

/// 状态机：拉配置 → 有没弹过的内容就出现 → 只在前台计时 → 到点淡出收起 → 记下已弹。
final class NoticeBannerModel: ObservableObject {
    @Published private(set) var item: NoticeItem?
    @Published private(set) var visible = false
    @Published private(set) var bannerHeight: CGFloat = 26

    private var remaining: TimeInterval = 0
    private var ticker: Task<Void, Never>?
    private var isForeground = true
    private var didBoot = false

    func bootIfNeeded() async {
        guard !didBoot else { return }
        didBoot = true

        let config = await NoticeBannerStore.refreshIfNeeded()
        guard let active = NoticeBannerStore.activeItem(from: config) else { return }
        let minutes = NoticeBannerStore.showMinutes(for: config)
        let height = NoticeBannerStore.bannerHeight(for: config)

        onMain {
            self.item = active
            self.bannerHeight = height
            self.remaining = minutes * 60
            withAnimation(.easeOut(duration: 0.32)) { self.visible = true }
        }
        startTicker()
    }

    func setForeground(_ active: Bool) {
        isForeground = active
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { return }
                // 切后台不计时：只有真正看着它的时候才算「影响观感」
                guard self.isForeground else { continue }
                self.remaining -= 0.5
                if self.remaining <= 0 {
                    self.finish()
                    return
                }
            }
        }
    }

    private func finish() {
        guard let current = item else { return }
        // 记下已弹：这条以后再也不会出现，不用回头改配置
        NoticeBannerStore.markSeen(current.resolvedKey)
        ticker?.cancel()
        ticker = nil

        onMain { withAnimation(.easeInOut(duration: 0.32)) { self.visible = false } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
            guard let self else { return }
            withAnimation(.easeInOut(duration: 0.22)) { self.item = nil }
        }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}

struct NoticeBannerBar: View {
    @StateObject private var model = NoticeBannerModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let item = model.item, model.visible {
                NoticeBannerRow(
                    text: item.text,
                    level: item.level ?? "info",
                    speed: CGFloat(max(12, item.speed ?? 26)),
                    barHeight: model.bannerHeight
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .task { await model.bootIfNeeded() }
        .onChange(of: scenePhase) { phase in
            model.setForeground(phase == .active)
        }
        .onDisappear { model.setForeground(false) }
    }
}

private struct NoticeBannerRow: View {
    let text: String
    let level: String
    let speed: CGFloat
    let barHeight: CGFloat

    private var inkColor: Color {
        switch level.lowercased() {
        case "warn", "warning", "alert", "important":
            return Color(red: 0.99, green: 0.48, blue: 0.42)
        case "tip", "success", "ok":
            return Color(red: 0.74, green: 0.93, blue: 0.80)
        default:
            return .white
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(inkColor)
                .frame(width: 6, height: 6)

            // 装得下就静静摆着，装不下才滚
            ViewThatFits(in: .horizontal) {
                Text(text)
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(inkColor)
                    .lineLimit(1)
                    .fixedSize()

                MarqueeLine(text: text, speed: speed, color: inkColor)
                    .frame(height: 19)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: barHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 固定深底：浅底配浅字在有些页面上会糊在一起，黑底白字/红字最稳
        .background(Color(red: 0.09, green: 0.09, blue: 0.10))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}

/// 跑马灯：用 TimelineView 按时间算位置，不靠 repeatForever，
/// 前后台自动冻结、界面重算也不会跳位
private struct MarqueeLine: View {
    let text: String
    let speed: CGFloat
    var color: Color = .white

    @State private var textWidth: CGFloat = 0
    @State private var startDate = Date()

    var body: some View {
        GeometryReader { geo in
            let container = max(1, geo.size.width)
            let span = Double(max(1, textWidth + container + 24))

            TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: textWidth <= 0)) { context in
                let elapsed = context.date.timeIntervalSince(startDate)
                let travelled = (elapsed * Double(speed)).truncatingRemainder(dividingBy: span)
                Text(text)
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: MarqueeWidthKey.self, value: proxy.size.width)
                        }
                    )
                    .offset(x: container + 12 - CGFloat(travelled))
            }
            .onPreferenceChange(MarqueeWidthKey.self) { width in
                if width > 0, abs(width - textWidth) > 0.5 {
                    textWidth = width
                    startDate = Date()
                }
            }
        }
        .clipped()
    }
}

private struct MarqueeWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
