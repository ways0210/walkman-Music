import SwiftUI

/// 电台自己的设置页（只对电台生效，不影响音乐那边）。
/// 两块内容默认都是收起的：播放设置、直播源配置。
struct RadioSettingsView: View {
    @AppStorage(RadioManager.autoResumeKey) private var autoResume = false
    /// 播放界面常亮（只对电台／播客生效）
    @AppStorage(RadioDisplaySettings.keepScreenOnKey) private var keepScreenOn = true
    /// 电台／播客自己的外观
    @AppStorage(RadioDisplaySettings.themeModeKey) private var themeModeRaw = BeansThemeMode.system.rawValue

    @State private var playExpanded = false
    @State private var sourceExpanded = false
    @State private var recordExpanded = false

    /// 录音方式（直连 / 麦克风），跟 RadioRecorder 用的是同一个键
    @AppStorage("beans.radio.recordMode") private var recordModeRaw = RadioRecordMode.direct.rawValue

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
            recordSection
            sourceSection
            displaySection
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

    // MARK: - 录音

    private var recordSection: some View {
        Section {
            if recordExpanded {
                ForEach(RadioRecordMode.allCases) { option in
                    Button {
                        BeansHaptics.tap()
                        recordModeRaw = option.rawValue
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: recordModeRaw == option.rawValue
                                  ? "largecircle.fill.circle"
                                  : "circle")
                                .font(.system(size: 16))
                                .foregroundStyle(recordModeRaw == option.rawValue
                                                 ? Color.accentColor
                                                 : Color.secondary)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(option.title)
                                    .foregroundStyle(.primary)
                                Text(option.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            foldHeader(title: "录音", isOpen: recordExpanded) {
                withAnimation(.easeInOut(duration: 0.18)) { recordExpanded.toggle() }
            }
        } footer: {
            if recordExpanded {
                Text("录一段直播时用哪种方式。直连录的是原始流，音质最好；麦克风是收外放的声音，点了立刻开始，但戴耳机就录不到。")
            }
        }
    }

    // MARK: - 显示（常亮 / 外观）

    private var displaySection: some View {
        Section {
            Toggle(isOn: $keepScreenOn) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("播放界面常亮")
                    Text("停在播放界面又在放节目的时候不自动黑屏；暂停、定时结束或者退出电台就恢复正常")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.accentColor)

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("深浅色")
                    Text("只影响电台和播客这一块，跟音乐那边分开算")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("深浅色", selection: $themeModeRaw) {
                    ForEach(BeansThemeMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 2)
        } header: {
            Text("显示")
        } footer: {
            Text("常亮默认开着；深浅色默认跟随系统，也可以自己定成浅色或深色。")
                .font(.caption2)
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
                        // 直播源和台表是两个文件，点一次两个都拉，别让人再杀一次 App
                        await RadioSources.refresh()
                        await RadioCatalogStore.refreshNow()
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
                Text("只在电台里生效，听歌那边不会用到这个配置。点「现在拉取一次」会把台表和直播源一起更新。")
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