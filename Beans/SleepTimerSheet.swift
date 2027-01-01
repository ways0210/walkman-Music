import SwiftUI

struct SleepTimerSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    private let options = [5, 15, 30, 45, 60, 90, 120]
    /// 自定义时长弹窗是否显示
    @State private var showCustomPicker = false

    var body: some View {
        let _ = theme.accent
        ZStack {
            BeansLiquidSheetBackground()

            BeansNavigationStack {
                List {
                    if player.sleepTimerRemaining > 0 {
                        Section("当前定时") {
                            Label {
                                Text(String(format: NSLocalizedString("剩余 %@", comment: ""), player.sleepTimerFormatted ?? "0:00"))
                            } icon: {
                                Image(systemName: "moon.zzz.fill")
                                    .foregroundStyle(Color.beansAmber)
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                    Section("定时关闭播放") {
                        ForEach(options, id: \.self) { minutes in
                            Button {
                                player.startSleepTimer(minutes: minutes)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(String(format: NSLocalizedString("%d 分钟后关闭", comment: ""), minutes))
                                        .foregroundStyle(Color.beansLabel)
                                    Spacer()
                                    if isActive(minutes) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.beansAmber)
                                    }
                                }
                            }
                            .listRowBackground(Color.clear)
                        }
                        Button(role: .destructive) {
                            player.stopSleepTimer()
                            dismiss()
                        } label: {
                            Label("关闭定时", systemImage: "xmark.circle")
                        }
                        .listRowBackground(Color.clear)
                    }
                    Section("播放结束") {
                        Button {
                            player.stopAfterCurrentSong.toggle()
                        } label: {
                            HStack {
                                Label("当前歌曲播放结束后停止", systemImage: "stop.circle")
                                    .foregroundStyle(Color.beansLabel)
                                Spacer()
                                if player.stopAfterCurrentSong {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.beansAmber)
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                    Section("自定义时长") {
                        Button {
                            showCustomPicker = true
                        } label: {
                            HStack {
                                Label("按小时 / 分钟自定义", systemImage: "timer")
                                    .foregroundStyle(Color.beansLabel)
                                Spacer()
                                Text("最长 23 小时 59 分")
                                    .font(BeansFont.appFont(12))
                                    .foregroundStyle(Color.beansComment)
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.insetGrouped)
                .beansScrollContentBackgroundHidden()
                .background(Color.clear)
                .navigationTitle("睡眠定时")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
        .background(BeansSheetPresentationSurfaceClearer())
        .sheet(isPresented: $showCustomPicker) {
            SleepDurationPickerSheet(
                initialMinutes: currentPickerMinutes,
                onConfirm: { minutes in
                    player.startSleepTimer(minutes: minutes)
                    dismiss()
                }
            )
        }
    }

    /// 打开自定义时长时，默认带着当前的定时（没有就 30 分钟）和上次选的值
    private var currentPickerMinutes: Int {
        if let end = player.sleepTimerEndsAt {
            let remain = Int(end.timeIntervalSinceNow / 60)
            if remain > 0 { return remain }
        }
        return lastCustomMinutes
    }

    @AppStorage("beams.sleepTimer.lastCustomMinutes") private var lastCustomMinutes: Int = 30

    private func isActive(_ minutes: Int) -> Bool {
        guard let end = player.sleepTimerEndsAt else { return false }
        let remaining = end.timeIntervalSinceNow
        return remaining > 0 && remaining < TimeInterval(minutes * 60) + 5
    }
}

struct SleepTimerSheetHost: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore

    var body: some View {
        let content = SleepTimerSheet()
            .environmentObject(player)
            .environmentObject(theme)

        if #available(iOS 16.4, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.clear)
                .presentationCornerRadius(28)
        } else if #available(iOS 16, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}

// MARK: - 自定义时长（小时 / 分钟滚轮，跟系统计时器一个手感）

private struct SleepDurationPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var time: Date
    @AppStorage("beams.sleepTimer.lastCustomMinutes") private var lastCustomMinutes: Int = 30

    let onConfirm: (Int) -> Void

    init(initialMinutes: Int, onConfirm: @escaping (Int) -> Void) {
        let clamped = min(max(initialMinutes, 1), 23 * 60 + 59)
        let base = Calendar.current.date(
            from: DateComponents(year: 2000, month: 1, day: 1, hour: clamped / 60, minute: clamped % 60)
        ) ?? Date()
        _time = State(initialValue: base)
        self.onConfirm = onConfirm
    }

    private var pickedMinutes: Int {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: time)
        let minutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        return min(max(minutes, 1), 23 * 60 + 59)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("自定义时间")
                .font(BeansFont.appFont(16, .semibold))
                .foregroundStyle(Color.beansLabel)
                .padding(.top, 20)

            DatePicker("", selection: $time, displayedComponents: .hourAndMinute)
                .datePickerStyle(.wheel)
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)

            Divider()

            HStack {
                Button("取消") { dismiss() }
                    .foregroundStyle(Color.beansComment)
                Spacer()
                Button("确定") {
                    let minutes = pickedMinutes
                    lastCustomMinutes = minutes
                    onConfirm(minutes)
                    dismiss()
                }
                .fontWeight(.semibold)
                .foregroundStyle(Color.beansAmber)
            }
            .font(BeansFont.appFont(15))
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .background(BeansLiquidSheetBackground())
        .presentationDetents([.height(340)])
        .presentationDragIndicator(.visible)
    }
}
