import SwiftUI

/// 防误删的清理按钮：点一下先倒计时 3 秒，倒计时走完才出现可点的「确认清理」。
/// 倒计时中途再点一次会取消，确认执行完自动复位。
struct CountdownConfirmButton: View {
    var title: String = "清理"
    var confirmTitle: String = "确认清理"
    var seconds: Int = 3
    var tint: Color = Color.beansAmber
    let action: () -> Void

    private enum Phase { case idle, counting, ready }

    @State private var phase: Phase = .idle
    @State private var remaining = 3
    @State private var timerTask: Task<Void, Never>?

    var body: some View {
        Button {
            handleTap()
        } label: {
            Text(labelText)
                .font(BeansFont.appFont(12, .semibold))
                .foregroundStyle(labelColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(background, in: Capsule())
        }
        .buttonStyle(.plain)
        .onDisappear {
            timerTask?.cancel()
            timerTask = nil
        }
    }

    private var labelText: String {
        switch phase {
        case .idle: return title
        case .counting: return "等 \(remaining) 秒"
        case .ready: return confirmTitle
        }
    }

    private var labelColor: Color {
        switch phase {
        case .idle: return tint
        case .counting: return Color.beansComment
        case .ready: return .red
        }
    }

    private var background: Color {
        switch phase {
        case .idle: return tint.opacity(0.12)
        case .counting: return Color.beansComment.opacity(0.12)
        case .ready: return Color.red.opacity(0.14)
        }
    }

    private func handleTap() {
        switch phase {
        case .idle:
            BeansHaptics.tap()
            startCountdown()
        case .counting:
            BeansHaptics.tap()
            cancelCountdown()
        case .ready:
            BeansHaptics.medium()
            cancelCountdown()
            action()
        }
    }

    private func startCountdown() {
        timerTask?.cancel()
        remaining = max(1, seconds)
        phase = .counting
        timerTask = Task {
            while remaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                remaining -= 1
                if remaining <= 0 {
                    phase = .ready
                    return
                }
            }
        }
    }

    private func cancelCountdown() {
        timerTask?.cancel()
        timerTask = nil
        reset()
    }

    private func reset() {
        phase = .idle
        remaining = max(1, seconds)
    }
}