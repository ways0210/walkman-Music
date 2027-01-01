import SwiftUI

/// 音源检测面板：先选音质和平台（都支持一键全选），再出报告。
/// 报告里绿格子=能拿到地址和文件大小，红格子=这一档现在用不了。
struct SourceProbeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = SourceProbeCenter.shared
    @ObservedObject private var sourceStore = UnblockSourceStore.shared

    @State private var selectedQualities: Set<ThirdPartyAudioQuality> = [.kb320]
    @State private var selectedPlatforms: Set<SongSource> = Set(SourceProbeCenter.platforms)
    @State private var selectedSources: Set<String> = []
    @State private var showReport = false

    private var allQualitiesSelected: Bool {
        selectedQualities.count == ThirdPartyAudioQuality.allCases.count
    }

    private var allPlatformsSelected: Bool {
        selectedPlatforms.count == SourceProbeCenter.platforms.count
    }

    private var enabledSources: [ThirdPartySource] {
        sourceStore.sources.filter(\.enabled)
    }

    private var allSourcesSelected: Bool {
        !enabledSources.isEmpty && enabledSources.allSatisfy { selectedSources.contains($0.id) }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if showReport {
                        reportSection
                    } else {
                        configSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .beansAdaptiveContentWidth()
            }
            .background(GlassBackdrop())
            .navigationTitle(showReport ? "检测报告" : "检测音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if showReport {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("重新选择") {
                            if center.isRunning { center.cancel() }
                            showReport = false
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onDisappear {
            // 面板关掉就停，别让后台一直"检测中"。
            if center.isRunning { center.cancel() }
        }
        .onAppear {
            center.loadLastReport()
            showReport = center.finishedAt != nil && !center.results.isEmpty
        }
    }

    // MARK: - 配置

    private var configSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            card(title: "检测音质") {
                headerRow(
                    subtitle: "默认只检测 320K，勾选后可一起测。",
                    allSelected: allQualitiesSelected
                ) {
                    if allQualitiesSelected {
                        selectedQualities = [.kb320]
                    } else {
                        selectedQualities = Set(ThirdPartyAudioQuality.allCases)
                    }
                }

                ForEach(ThirdPartyAudioQuality.allCases) { quality in
                    checkRow(
                        title: SourceProbeCenter.qualityTitle(quality),
                        subtitle: SourceProbeCenter.qualityDetail(quality),
                        isOn: selectedQualities.contains(quality)
                    ) {
                        if selectedQualities.contains(quality) {
                            selectedQualities.remove(quality)
                        } else {
                            selectedQualities.insert(quality)
                        }
                        BeansHaptics.tap()
                    }
                }
            }

            card(title: "检测平台") {
                headerRow(
                    subtitle: "选完音质后，再勾要测的平台。",
                    allSelected: allPlatformsSelected
                ) {
                    if allPlatformsSelected {
                        selectedPlatforms = []
                    } else {
                        selectedPlatforms = Set(SourceProbeCenter.platforms)
                    }
                }

                ForEach(SourceProbeCenter.platforms, id: \.self) { platform in
                    checkRow(
                        title: SourceProbeCenter.platformTitle(platform),
                        subtitle: "使用固定测试曲目检测该平台",
                        isOn: selectedPlatforms.contains(platform)
                    ) {
                        if selectedPlatforms.contains(platform) {
                            selectedPlatforms.remove(platform)
                        } else {
                            selectedPlatforms.insert(platform)
                        }
                        BeansHaptics.tap()
                    }
                }
            }

            card(title: "检测音源") {
                headerRow(
                    subtitle: "不勾选=测全部已启用音源；只勾一个会快很多。",
                    allSelected: allSourcesSelected
                ) {
                    if allSourcesSelected {
                        selectedSources = []
                    } else {
                        selectedSources = Set(enabledSources.map(\.id))
                    }
                }

                if enabledSources.isEmpty {
                    Text("还没有启用任何自定义音源")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(enabledSources) { source in
                        checkRow(
                            title: source.name,
                            subtitle: nil,
                            isOn: selectedSources.contains(source.id)
                        ) {
                            if selectedSources.contains(source.id) {
                                selectedSources.remove(source.id)
                            } else {
                                selectedSources.insert(source.id)
                            }
                            BeansHaptics.tap()
                        }
                    }
                }
            }

            Button {
                BeansHaptics.tap()
                if center.isRunning {
                    center.cancel()
                } else {
                    center.start(
                        qualities: Array(selectedQualities),
                        platforms: Array(selectedPlatforms),
                        sourceIDs: selectedSources
                    )
                    showReport = true
                }
            } label: {
                HStack(spacing: 8) {
                    Spacer()
                    if center.isRunning {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 13, weight: .bold))
                    }
                    Text(center.isRunning ? "停止检测" : "开始检测")
                        .font(BeansFont.appFont(15, .semibold))
                    Spacer()
                }
                .padding(.vertical, 12)
                .background(
                    center.isRunning ? Color.beansComment.opacity(0.25) : Color.beansAmber,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .foregroundStyle(center.isRunning ? Color.beansLabel : .white)
            }
            .buttonStyle(.plain)
            .disabled(!center.isRunning && (selectedQualities.isEmpty || selectedPlatforms.isEmpty))

            Text("检测只解析地址、读文件大小，不会把歌下载下来。音源失效时，这一档就会显示红格子。")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
        }
    }

    // MARK: - 报告

    private var reportSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("音源检测报告")
                        .font(BeansFont.appFont(20, .bold))
                        .foregroundStyle(Color.beansLabel)
                    if let finishedAt = center.finishedAt, !center.isRunning {
                        Text("检测时间 \(finishedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    if center.isRunning {
                        Text(center.progressText)
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansAmber)
                    }
                }
                Spacer()
                if center.isRunning {
                    Button {
                        center.cancel()
                    } label: {
                        Text("停止检测")
                            .font(BeansFont.appFont(12, .semibold))
                            .foregroundStyle(Color.beansComment)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.beansComment.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let suggestion = center.deleteSuggestion {
                deleteSuggestionCard(suggestion)
            }

            ForEach(center.results) { result in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // 一份结果对应「某个音源 × 某个平台」，音源名必须露出来，
                        // 不然多音源一起测的时候根本分不清是谁给的地址。
                        if !result.sourceName.isEmpty {
                            Text(result.sourceName)
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(Color.beansAmber)
                                .lineLimit(1)
                            Text("·")
                                .font(BeansFont.appFont(13))
                                .foregroundStyle(Color.beansComment)
                        }
                        Text(SourceProbeCenter.platformTitle(result.source))
                            .font(BeansFont.appFont(16, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        if !result.cells.isEmpty {
                            Text("\(result.successCount)/\(result.cells.count) 成功")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                        }
                    }
                    if !result.songTitle.isEmpty {
                        Text("\(result.songTitle) · \(result.songArtists)")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    if let errorText = result.errorText {
                        Text(errorText)
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(.red)
                    }

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(result.cells) { cell in
                            cellView(cell)
                        }
                        if result.cells.isEmpty && center.isRunning {
                            Text("等待检测…")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(14)
                .background {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.beansComment.opacity(0.06))
                }
            }
        }
    }

    private func cellView(_ cell: SourceProbeCenter.QualityCell) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(SourceProbeCenter.qualityTitle(cell.quality))
                    .font(BeansFont.appFont(13, .semibold))
                Spacer(minLength: 2)
                Image(systemName: cell.isOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
            }
            if let bytes = cell.bytes {
                Text(SourceProbeCenter.sizeText(bytes))
                    .font(BeansFont.appFont(17, .bold, .monospaced))
                    .foregroundStyle(Color.beansLabel)
            } else {
                Text(cell.reason ?? "不可用")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(cell.isOK ? Color.green : Color.red)
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill((cell.isOK ? Color.green : Color.red).opacity(0.10))
        }
    }

    // MARK: - 小组件

    private func card<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(BeansFont.appFont(16, .semibold))
                .foregroundStyle(Color.beansLabel)
            content()
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.beansComment.opacity(0.06))
        }
    }

    private func headerRow(subtitle: String, allSelected: Bool, onToggleAll: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(subtitle)
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(action: onToggleAll) {
                Text(allSelected ? "取消全选" : "全选")
                    .font(BeansFont.appFont(12, .medium))
                    .foregroundStyle(Color.beansAmber)
            }
            .buttonStyle(.plain)
        }
    }

    /// 某个音源大部分档位都拿不到地址时，问一句要不要删。
    private func deleteSuggestionCard(_ suggestion: SourceProbeCenter.DeleteSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.beansAmber)
                Text("「\(suggestion.sourceName)」大部分档位不可用")
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansLabel)
            }
            Text("测了 \(suggestion.totalCount) 档，只有 \(suggestion.okCount) 档能拿到地址。这种音源留着意义不大，删掉能让搜索和播放少等一些。")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    BeansHaptics.tap()
                    _ = UnblockSourceStore.shared.removeSource(id: suggestion.sourceID)
                    center.deleteSuggestion = nil
                } label: {
                    Text("删掉这个音源")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.red.opacity(0.82), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    center.deleteSuggestion = nil
                } label: {
                    Text("先留着")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.beansComment.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func checkRow(title: String, subtitle: String? = nil, isOn: Bool, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 20))
                    .foregroundStyle(isOn ? Color.beansAmber : Color.beansComment)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(BeansFont.appFont(14, .medium))
                        .foregroundStyle(Color.beansLabel)
                    if let subtitle {
                        Text(subtitle)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}