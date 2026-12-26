import SwiftUI

/// 电台自己的设置页（只对电台生效，不影响音乐那边）。
/// 两块内容默认都是收起的：播放设置、直播源配置。
struct RadioSettingsView: View {
    @AppStorage(RadioManager.autoResumeKey) private var autoResume = false

    @State private var playExpanded = false
    @State private var sourceExpanded = false

    /// 输入框里正在编辑的地址；空着就用默认地址
    @State private var urlText = RadioSources.customURLString
    @State private var mode = RadioSources.refreshMode
    /// 只是用来让「上次拉取」那行跟着刷新
    @State private var refreshTick = 0

    @State private var checking = false
    @State private var checkOK: Bool?
    @State private var checkMessage = ""
    /// 防抖：停止输入 0.8 秒后再验
    @State private var validateTask: Task<Void, Never>?

    private var lastFetchText: String {
        guard let date = RadioSources.lastFetchDate else { return "还没成功拉取过" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    var body: some View {
        List {
            playSection
            sourceSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("电台设置")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            validateTask?.cancel()
            commitURL()
        }
    }

    // MARK: - 播放设置

    private var playSection: some View {
        Section {
            if playExpanded {
                Toggle(isOn: $autoResume) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("打开电台自动播放")
                        Text("开着就直接续播上次那个台，不用再点一下播放")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(.accentColor)
            }
        } header: {
            foldHeader(title: "播放设置", isOpen: playExpanded) {
                withAnimation(.easeInOut(duration: 0.18)) { playExpanded.toggle() }
            }
        }
    }

    // MARK: - 直播源配置

    private var sourceSection: some View {
        Section {
            if sourceExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    Text("配置地址")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    TextField("留空就用默认地址", text: $urlText, axis: .vertical)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .lineLimit(1...3)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(.tertiarySystemFill))
                        )
                        .onChange(of: urlText) { _, _ in scheduleValidate() }

                    if checking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("正在验证…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let ok = checkOK {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            Text(checkMessage)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.caption)
                        .foregroundStyle(ok ? Color.green : Color.red)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("现在用的是")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(RadioSources.activeURLString)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text("只认 http:// 或 https:// 开头的地址，内容要是电台线路配置那种 JSON。留空或者删干净就自动回到默认地址。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if RadioSources.isUsingCustomURL {
                        Button {
                            BeansHaptics.tap()
                            urlText = ""
                        } label: {
                            Text("恢复默认地址")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)

                Picker(selection: $mode) {
                    Text("每次打开电台").tag("launch")
                    Text("每 3 小时").tag("3h")
                    Text("每 6 小时").tag("6h")
                    Text("每 12 小时").tag("12h")
                    Text("每 24 小时").tag("24h")
                } label: {
                    Text("自动拉取")
                }
                .onChange(of: mode) { _, newValue in
                    RadioSources.refreshMode = newValue
                }

                HStack {
                    Text("上次拉取")
                    Spacer()
                    Text(lastFetchText)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .id(refreshTick)

                Button {
                    BeansHaptics.tap()
                    Task {
                        await RadioSources.refresh()
                        await MainActor.run { refreshTick += 1 }
                    }
                } label: {
                    Text("现在拉取一次")
                        .font(.footnote)
                }
            }
        } header: {
            foldHeader(title: "直播源配置", isOpen: sourceExpanded) {
                withAnimation(.easeInOut(duration: 0.18)) { sourceExpanded.toggle() }
            }
        } footer: {
            if sourceExpanded {
                Text("只在电台里生效，听歌那边不会用到这个配置。")
            }
        }
    }

    private func foldHeader(title: String, isOpen: Bool, action: @escaping () -> Void) -> some View {
        Button {
            BeansHaptics.tap()
            action()
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .font(.footnote)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
    }

    // MARK: - 地址保存与验证

    private func scheduleValidate() {
        validateTask?.cancel()
        let snapshot = urlText
        validateTask = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                checking = true
                checkOK = nil
            }
            let result = await RadioSources.validate(snapshot)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                checking = false
                checkOK = result.ok
                checkMessage = result.message
                commitURL()
            }
        }
    }

    /// 把输入框的内容落盘：空的就是恢复默认
    private func commitURL() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        RadioSources.customURLString = trimmed
    }
}