import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ThirdPartySourceManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = UnblockSourceStore.shared
    @ObservedObject private var updateCenter = SourceUpdateCenter.shared

    @State private var importMode: ThirdPartySourceImportMode = .paste
    @State private var importText = ""
    @State private var importURL = ""
    @State private var importStatus: String?
    @State private var showImportErrorAlert = false
    @State private var importErrorMessage = ""
    @State private var showFilePicker = false
    @State private var editingDraft: ThirdPartySourceDraft?
    @State private var testingSourceID: String?
    @State private var sourceCheckResults: [String: LXScriptSourceRunner.SourceCheckResult] = [:]
    /// 手动为音源补一个更新地址（那些当年是粘脚本 / 本地文件导入、没记来源的）
    @State private var showProbeSheet = false
    @State private var updateURLSourceID: String?
    @State private var updateURLText = ""

    var body: some View {
        NavigationView {
            ScrollView {
                LazyVStack(spacing: 14) {
                    headerCard
                    probeEntryCard
                    importCard
                    sourceListCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .beansAdaptiveContentWidth()
            }
            .background(GlassBackdrop())
            .navigationTitle(beansLocalized("自定义音源", "Custom Sources"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(beansLocalized("完成", "Done")) { dismiss() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showProbeSheet = true
                    } label: {
                        Image(systemName: "waveform.badge.magnifyingglass")
                    }
                    .accessibilityLabel("检测音源")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        editingDraft = ThirdPartySourceDraft()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(item: $editingDraft) { draft in
            SourceEditorSheet(draft: draft) { updated in
                store.upsert(updated.toSource())
            }
        }
        .fullScreenCover(isPresented: $showFilePicker) {
            SourceDocumentPicker(
                onPick: { url in
                    showFilePicker = false
                    Task { await importFile(url) }
                },
                onCancel: {
                    showFilePicker = false
                }
            )
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showProbeSheet) {
            SourceProbeSheet()
        }
        .alert(beansLocalized("更新地址", "Update URL"), isPresented: Binding(
            get: { updateURLSourceID != nil },
            set: { if !$0 { updateURLSourceID = nil } }
        )) {
            TextField("https://…", text: $updateURLText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(beansLocalized("保存", "Save")) {
                guard let id = updateURLSourceID else { return }
                let trimmed = updateURLText.trimmingCharacters(in: .whitespacesAndNewlines)
                store.setSourceURL(id: id, url: trimmed.isEmpty ? nil : trimmed)
                importStatus = beansLocalized("已保存更新地址", "Update URL saved")
                updateURLSourceID = nil
            }
            Button(beansLocalized("取消", "Cancel"), role: .cancel) { updateURLSourceID = nil }
        } message: {
            Text(beansLocalized("填这个音源的原始下载地址，之后就能一键检查更新。", "Enter the source's original download URL so it can be updated later."))
        }
        .alert(beansLocalized("导入失败", "Import Failed"), isPresented: $showImportErrorAlert) {
            Button(beansLocalized("知道了", "OK"), role: .cancel) {}
        } message: {
            Text(importErrorMessage)
        }
    }

    /// 一眼能看到的检测入口（之前藏在头部卡片的小图标里，太不显眼）
    private var probeEntryCard: some View {
        Button {
            showProbeSheet = true
            BeansHaptics.tap()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "waveform.badge.magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 34, height: 34)
                    .background(Color.beansAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("音源检测")
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("选音质和平台，查一下哪个还能用")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(14)
            .contentShape(Rectangle())
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.98))
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(beansLocalized("导入与管理", "Import & Manage"))
                        .font(BeansFont.appFont(18, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Text(beansLocalized("支持本地文件、远程 URL 和粘贴文本。", "Supports local files, remote URLs, and pasted text."))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                    Text(beansLocalized("支持 LX User API 的 JSON、JS、本地文件与在线 URL；在线导入后会保存本地副本。", "Supports LX User API JSON, JS, local files and online URLs; online imports are saved locally."))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Button {
                    showProbeSheet = true
                } label: {
                    Image(systemName: "waveform.badge.magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 34, height: 34)
                        .background { BeansSurface(shape: Circle()) }
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.95))
                .accessibilityLabel("检测音源")

                Button {
                    editingDraft = ThirdPartySourceDraft()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 34, height: 34)
                        .background(Color.black, in: Circle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.95))
            }

            if let importStatus {
                Text(importStatus)
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansAmber)
                    .lineLimit(2)
            }
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(beansLocalized("导入音源", "Import Sources"))
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Picker("", selection: $importMode) {
                    ForEach(ThirdPartySourceImportMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            Group {
                switch importMode {
                case .paste:
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $importText)
                            .frame(minHeight: 150)
                            .padding(8)
                            .background(Color.clear)
                            .modifier(ScrollContentBackgroundHidden())
                        if importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(beansLocalized("粘贴 JSON / 配置 / 脚本内容", "Paste JSON / config / script text"))
                                .font(BeansFont.appFont(13))
                                .foregroundStyle(Color.beansComment.opacity(0.8))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 16)
                        }
                    }
                case .url:
                    VStack(alignment: .leading, spacing: 10) {
                        TextField(beansLocalized("输入远程音源地址", "Enter remote source URL"), text: $importURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(BeansFont.appFont(14))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                        Button {
                            Task { await importRemoteURL() }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.down.circle.fill")
                                Text(beansLocalized("识别并导入", "Recognize & Import"))
                            }
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.black, in: Capsule())
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
                    }
                case .file:
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            showFilePicker = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.badge.plus")
                                Text(beansLocalized("选择本地文件", "Choose Local File"))
                            }
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.black, in: Capsule())
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.97))
                        Text(beansLocalized("支持 JSON、JS、TXT 等文本文件。", "Supports JSON, JS, TXT and other text files."))
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                }
            }

            if importMode != .url {
                Button {
                    Task { await importCurrentInput() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                        Text(beansLocalized("识别并导入", "Recognize & Import"))
                    }
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.black, in: Capsule())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.97))
            }

            Text(beansLocalized("支持 JSON 数组、LX User API 导出 JSON、JS 脚本、`SERVER_SCRIPT_CONFIG` 片段，以及 `@name` / `@template` 头部格式。", "Supports JSON arrays, LX User API export JSON, JS scripts, `SERVER_SCRIPT_CONFIG` fragments, and `@name` / `@template` header-style blocks."))
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    private var sourceListCard: some View {
        let visibleSources = store.managementVisibleSources
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(beansLocalized("音源列表", "Source List"))
                    .font(BeansFont.appFont(15, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                if updateCenter.updatableCount > 0 {
                    Button {
                        Task { await updateCenter.checkAll() }
                    } label: {
                        if updateCenter.isCheckingAll {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(beansLocalized("检查更新", "Check updates"))
                                .font(BeansFont.appFont(12, .medium))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.beansAmber)
                    .disabled(updateCenter.isCheckingAll)
                }
                Text("\(visibleSources.count)")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }

            if visibleSources.isEmpty {
                EmptyStateView(icon: "shippingbox.fill", text: beansLocalized("还没有音源，先导入一个吧。", "No sources yet. Import one first."))
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(visibleSources.enumerated()), id: \.element.id) { index, source in
                        SourceRow(
                            source: source,
                            onEdit: {
                                editingDraft = ThirdPartySourceDraft(source: source)
                            },
                            onRemove: {
                                if store.removeSource(id: source.id) {
                                    importStatus = beansLocalized("已删除音源：\(source.name)", "Deleted source: \(source.name)")
                                }
                            },
                            onToggle: { enabled in
                                store.updateEnabled(id: source.id, enabled: enabled)
                            },
                            onCheck: {
                                checkSource(source)
                            },
                            isChecking: testingSourceID == source.id,
                            checkResult: sourceCheckResults[source.id],
                            onUpdate: {
                                Task { await updateCenter.check(source) }
                            },
                            onSetUpdateURL: {
                                updateURLText = source.sourceURL ?? ""
                                updateURLSourceID = source.id
                            },
                            canUpdate: updateCenter.canUpdate(source),
                            isUpdating: updateCenter.updatingIDs.contains(source.id),
                            updateStatus: updateCenter.message(for: source.id)
                        )
                        .dropDestination(for: String.self) { items, _ in
                            guard let movedID = items.first else { return false }
                            store.moveSource(id: movedID, before: source.id)
                            BeansHaptics.tap()
                            return true
                        }
                    }
                }
            }
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    private func importCurrentInput() async {
        do {
            let sources = try ThirdPartySourceImportParser.parse(
                text: importText,
                fallbackName: beansLocalized("粘贴导入", "Pasted Import")
            )
            try await finishImport(sources)
        } catch {
            await showImportError(message: error.localizedDescription)
        }
    }

    private func importRemoteURL() async {
        let trimmed = importURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            await showImportError(message: ThirdPartySourceImportError.invalidURL.localizedDescription)
            return
        }
        do {
            let sources = try await ThirdPartySourceImportParser.fetch(url: url)
            try await finishImport(sources, originURL: url)
        } catch {
            await showImportError(message: error.localizedDescription)
        }
    }

    private func importFile(_ url: URL) async {
        do {
            let sources = try ThirdPartySourceImportParser.parse(fileURL: url)
            try await finishImport(sources)
        } catch {
            await showImportError(message: error.localizedDescription)
        }
    }

    private func finishImport(_ sources: [ThirdPartySource], originURL: URL? = nil) async throws {
        let normalized = sources.map { source -> ThirdPartySource in
            var updated = source
            // 从远程地址导入的，顺手把地址记下来，后面才能检查更新
            if updated.sourceURL == nil, let originURL {
                updated.sourceURL = originURL.absoluteString
            }
            // 同名或同地址的复制品视为同一条音源，直接原地覆盖，避免重复堆积。
            if let existing = store.sources.first(where: { existing in
                existing.name == source.name
                    || (source.sourceURL != nil && existing.sourceURL == source.sourceURL)
            }) {
                updated.id = existing.id
                updated.enabled = existing.enabled
                if updated.sourceURL == nil { updated.sourceURL = existing.sourceURL }
            } else {
                updated.id = UUID().uuidString
            }
            return updated
        }
        guard !normalized.isEmpty else {
            throw ThirdPartySourceImportError.noValidSource
        }
        await MainActor.run {
            store.addSources(normalized)
            importStatus = beansLocalized("已导入 \(normalized.count) 个音源", "Imported \(normalized.count) sources")
            importText = ""
            if importMode == .url { importURL = "" }
            BeansHaptics.success()
        }
    }

    private func checkSource(_ source: ThirdPartySource) {
        guard testingSourceID == nil else { return }
        testingSourceID = source.id
        Task {
            let result = await LXScriptSourceRunner.shared.inspect(source: source)
            await MainActor.run {
                sourceCheckResults[source.id] = result
                testingSourceID = nil
            }
        }
    }

    @MainActor
    private func showImportError(message: String) {
        importErrorMessage = message
        showImportErrorAlert = true
    }
}

private enum ThirdPartySourceImportMode: String, CaseIterable, Identifiable {
    case paste
    case url
    case file

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paste: return beansLocalized("文本", "Text")
        case .url: return beansLocalized("链接", "URL")
        case .file: return beansLocalized("文件", "File")
        }
    }
}

private struct SourceRow: View {
    let source: ThirdPartySource
    let onEdit: () -> Void
    let onRemove: () -> Void
    let onToggle: (Bool) -> Void
    let onCheck: () -> Void
    let isChecking: Bool
    let checkResult: LXScriptSourceRunner.SourceCheckResult?
    let onUpdate: () -> Void
    let onSetUpdateURL: () -> Void
    let canUpdate: Bool
    let isUpdating: Bool
    let updateStatus: String?

    private var subtitle: String {
        let platform = source.headers["source"].map { ThirdPartySourcePlatform(code: $0).title } ?? ""
        let kind = source.script?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? beansLocalized("脚本", "Script")
            : source.kind.uppercased()
        let path = source.script?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? "" : source.urlPath
        let parts = [
            kind,
            source.quality,
            platform,
            path
        ].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(source.name)
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                    }
                    Text(subtitle)
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    if !source.sourceDescription.isEmpty {
                        Text(source.sourceDescription)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment.opacity(0.86))
                            .lineLimit(2)
                    }
                    if let updateStatus {
                        Label(updateStatus, systemImage: updateStatus.hasPrefix("已更新到") || updateStatus.hasPrefix("已是最新") ? "arrow.triangle.2.circlepath.circle.fill" : "exclamationmark.circle")
                            .font(BeansFont.appFont(11, .medium))
                            .foregroundStyle(updateStatus.hasPrefix("已更新到") || updateStatus.hasPrefix("已是最新") ? Color.green : Color.beansComment)
                            .lineLimit(2)
                    }
                    if let checkResult {
                        Label(checkResult.message, systemImage: checkResult.isAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(BeansFont.appFont(11, .medium))
                            .foregroundStyle(checkResult.isAvailable ? Color.green : Color.red)
                            .lineLimit(2)
                        Text(checkResult.detail)
                            .font(BeansFont.appFont(10))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(3)
                    }
                }
                Spacer()
                Toggle("", isOn: Binding(get: { source.enabled }, set: onToggle))
                    .labelsHidden()
                    .tint(Color.beansAmber)
            }

            HStack(spacing: 8) {
                Button {
                    onEdit()
                } label: {
                    Label(beansLocalized("编辑", "Edit"), systemImage: "slider.horizontal.3")
                        .foregroundStyle(Color.beansAmber)
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.96))

                if canUpdate {
                    Button(action: onUpdate) {
                        if isUpdating {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 28, height: 28)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .foregroundStyle(Color.beansAmber)
                                .frame(width: 28, height: 28)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isUpdating)
                    .accessibilityLabel(beansLocalized("检查音源更新", "Check source update"))
                }

                if !canUpdate {
                    Button(action: onSetUpdateURL) {
                        Image(systemName: "link.badge.plus")
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(beansLocalized("设置更新地址", "Set update URL"))
                }

                Button(action: onCheck) {
                    if isChecking {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 28, height: 28)
                    } else {
                        Image(systemName: "checkmark.shield")
                            .foregroundStyle(Color.beansAmber)
                            .frame(width: 28, height: 28)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isChecking)
                .accessibilityLabel(beansLocalized("检测音源状态", "Check source status"))

                Spacer()

                Button {
                    onRemove()
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(Color.red.opacity(0.9))
                }
                .buttonStyle(.plain)

                // 排序把手：只有按在这三条横线上才能拖，
                // 整行不再跟手指走，也不会再误触编辑/删除。
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.75))
                    .frame(width: 40, height: 34)
                    .contentShape(Rectangle())
                    .onDrag {
                        BeansHaptics.tap()
                        return NSItemProvider(object: source.id as NSString)
                    } preview: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.beansAmber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name)
                                    .font(BeansFont.appFont(14, .semibold))
                                    .foregroundStyle(Color.beansLabel)
                                    .lineLimit(1)
                                Text(subtitle)
                                    .font(BeansFont.appFont(10))
                                    .foregroundStyle(Color.beansComment)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.beansComment.opacity(0.7))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(width: 280)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                        )
                    }
                    .accessibilityLabel(beansLocalized("拖动排序", "Drag to reorder"))
            }
        }
        .padding(14)
        .background {
            BeansSurface(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .contextMenu {
            if let url = source.sourceURL, !url.isEmpty {
                Button {
                    UIPasteboard.general.string = url
                    BeansHaptics.success()
                    ToastCenter.shared.show("已复制订阅地址")
                } label: {
                    Label(beansLocalized("复制订阅地址", "Copy subscription URL"), systemImage: "link")
                }
            } else {
                Button {} label: {
                    Label(beansLocalized("这条没有订阅地址", "No subscription URL"), systemImage: "link.badge.plus")
                }
                .disabled(true)
            }
            Button {
                onEdit()
            } label: {
                Label(beansLocalized("编辑音源", "Edit source"), systemImage: "slider.horizontal.3")
            }
            Button {
                onCheck()
            } label: {
                Label(beansLocalized("检测音源", "Check source"), systemImage: "checkmark.shield")
            }
        }
    }
}

private struct ThirdPartySourceDraft: Identifiable {
    var id: String = UUID().uuidString
    var name: String = ""
    var kind: String = "keyword"
    var template: String = ""
    var urlPath: String = "url"
    var headersText: String = ""
    var quality: String = "320k"
    var scriptText: String = ""
    var sourceDescription: String = ""
    var version: String = ""
    var author: String = ""
    var homepage: String = ""
    var sourceURL: String?
    var enabled: Bool = true
    var platform: ThirdPartySourcePlatform = .all

    init() {}

    init(source: ThirdPartySource) {
        id = source.id
        name = source.name
        kind = source.kind
        template = source.template
        urlPath = source.urlPath
        quality = source.quality.isEmpty ? "320k" : source.quality
        scriptText = source.script ?? ""
        sourceDescription = source.sourceDescription
        version = source.version
        author = source.author
        homepage = source.homepage
        sourceURL = source.sourceURL
        enabled = source.enabled
        if let code = source.headers["source"] {
            platform = ThirdPartySourcePlatform(code: code)
        }
        headersText = source.headers
            .filter { $0.key != "source" && $0.key != "quality" && $0.key != "br" }
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
    }

    func toSource() -> ThirdPartySource {
        var headers = Self.parseHeaders(headersText)
        if let code = platform.code {
            headers["source"] = code
        }
        headers["quality"] = quality.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "320k" : quality
        return ThirdPartySource(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? beansLocalized("未命名音源", "Untitled source") : name,
            kind: kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "keyword" : kind,
            template: template.trimmingCharacters(in: .whitespacesAndNewlines),
            urlPath: urlPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "url" : urlPath,
            headers: headers,
            quality: quality.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "320k" : quality,
            script: scriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : scriptText,
            sourceDescription: sourceDescription.trimmingCharacters(in: .whitespacesAndNewlines),
            version: version.trimmingCharacters(in: .whitespacesAndNewlines),
            author: author.trimmingCharacters(in: .whitespacesAndNewlines),
            homepage: homepage.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceURL: sourceURL,
            enabled: enabled
        )
    }

    private static func parseHeaders(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let separators: [Character] = [":", "="]
            if let separator = separators.first(where: { line.contains($0) }) {
                let pieces = line.split(separator: separator, maxSplits: 1, omittingEmptySubsequences: false)
                if pieces.count == 2 {
                    let key = pieces[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = pieces[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !key.isEmpty, !value.isEmpty {
                        result[key] = value
                    }
                }
            }
        }
        return result
    }
}

private enum ThirdPartySourcePlatform: String, CaseIterable, Identifiable {
    case all
    case netease
    case qq
    case kugou
    case kuwo
    case migu
    case qishui
    case bilibili

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return beansLocalized("全部平台", "All Platforms")
        case .netease: return beansLocalized("网易云音乐", "NetEase Cloud Music")
        case .qq: return beansLocalized("QQ音乐", "QQ Music")
        case .kugou: return beansLocalized("酷狗音乐", "Kugou Music")
        case .kuwo: return beansLocalized("酷我音乐", "Kuwo Music")
        case .migu: return beansLocalized("咪咕音乐", "Migu Music")
        case .qishui: return beansLocalized("汽水音乐", "Qishui Music")
        case .bilibili: return "哔哩哔哩"
        }
    }

    var code: String? {
        switch self {
        case .all: return nil
        case .netease: return "wy"
        case .qq: return "tx"
        case .kugou: return "kg"
        case .kuwo: return "kw"
        case .migu: return "mg"
        case .qishui: return "qs"
        case .bilibili: return "bili"
        }
    }

    init(code: String) {
        switch code.lowercased() {
        case "wy", "netease", "cloud":
            self = .netease
        case "tx", "qq", "qqmusic":
            self = .qq
        case "kg", "kugou":
            self = .kugou
        case "kw", "kuwo":
            self = .kuwo
        case "mg", "migu":
            self = .migu
        case "qs", "qishui":
            self = .qishui
        case "bili", "bilibili":
            self = .bilibili
        default:
            self = .all
        }
    }
}

private struct SourceEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ThirdPartySourceDraft
    let onSave: (ThirdPartySourceDraft) -> Void

    init(draft: ThirdPartySourceDraft, onSave: @escaping (ThirdPartySourceDraft) -> Void) {
        _draft = State(initialValue: draft)
        self.onSave = onSave
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    editorCard
                }
                .padding(16)
                .beansAdaptiveContentWidth()
            }
            .background(GlassBackdrop())
            .navigationTitle(beansLocalized("编辑音源", "Edit Source"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(beansLocalized("保存", "Save")) {
                        onSave(draft)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(beansLocalized("取消", "Cancel")) { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(beansLocalized("音源名称", "Source Name"), text: $draft.name)
                .font(BeansFont.appFont(14))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            TextField(beansLocalized("作者（可选）", "Author (optional)"), text: $draft.author)
                .font(BeansFont.appFont(14))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            TextField(beansLocalized("版本（可选）", "Version (optional)"), text: $draft.version)
                .font(BeansFont.appFont(14))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            TextField(beansLocalized("描述（可选）", "Description (optional)"), text: $draft.sourceDescription)
                .font(BeansFont.appFont(14))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            TextField(beansLocalized("主页（可选）", "Homepage (optional)"), text: $draft.homepage)
                .font(BeansFont.appFont(14))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            TextField(beansLocalized("类型", "Type"), text: $draft.kind)
                .font(BeansFont.appFont(14))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }

            Picker(beansLocalized("适用平台", "Platform"), selection: $draft.platform) {
                ForEach(ThirdPartySourcePlatform.allCases) { platform in
                    Text(platform.title).tag(platform)
                }
            }
            .pickerStyle(.segmented)

            Picker(beansLocalized("音质", "Quality"), selection: $draft.quality) {
                Text("128k").tag("128k")
                Text("192k").tag("192k")
                Text("320k").tag("320k")
                Text("FLAC").tag("flac")
                Text("FLAC 24-bit").tag("flac24bit")
                Text("Hi-Res").tag("hires")
                Text("Master").tag("master")
            }
            .pickerStyle(.menu)
            .tint(Color.beansAmber)

            if !draft.kind.lowercased().contains("script") {
                TextField(beansLocalized("URL 模板", "URL Template"), text: $draft.template)
                    .font(BeansFont.appFont(14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
            }

            if draft.kind.lowercased().contains("script") || !draft.scriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(beansLocalized("脚本内容", "Script Content"))
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    ZStack(alignment: .topLeading) {
                        ScriptTextEditor(text: $draft.scriptText)
                            .frame(minHeight: 180)
                            .padding(8)
                        if draft.scriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(beansLocalized("粘贴 LX / Baka 风格 JS 音源脚本", "Paste LX / Baka style JS source script"))
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment.opacity(0.85))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 16)
                        }
                    }
                    .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                }
            }

            if !draft.kind.lowercased().contains("script") {
                TextField(beansLocalized("字段路径", "Value Path"), text: $draft.urlPath)
                    .font(BeansFont.appFont(14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(beansLocalized("请求头", "Headers"))
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $draft.headersText)
                        .frame(minHeight: 140)
                        .padding(8)
                        .background(Color.clear)
                        .modifier(ScrollContentBackgroundHidden())
                    if draft.headersText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(beansLocalized("每行一个 key: value", "One key: value per line"))
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment.opacity(0.85))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 16)
                    }
                }
                .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
            }

            Toggle(isOn: $draft.enabled) {
                Text(beansLocalized("启用", "Enabled"))
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(Color.beansLabel)
            }
            .tint(Color.beansAmber)

        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }
}

/// 脚本编辑框（UIKit 包装版）
///
/// SwiftUI 的 TextEditor 遇到 LX 那种被压成一行、动辄几十万字符的脚本，
/// 打开时要按可用宽度给整行做断行排版，TextKit 这一步会卡住主线程，
/// 表现就是"点编辑直接卡死"。这里改用 UITextView：
/// 关掉自动换行（超长行改为横向滚动）、关键大文本延后一拍再塞进去，
/// 先把编辑页显示出来，避免一进来就假死。
struct ScriptTextEditor: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.backgroundColor = .clear
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.spellCheckingType = .no
        tv.keyboardDismissMode = .interactive
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = false
        tv.textContainer.size = CGSize(width: CGFloat.greatestFiniteMagnitude,
                                       height: CGFloat.greatestFiniteMagnitude)
        tv.alwaysBounceHorizontal = true
        context.coordinator.load(text, into: tv)
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        guard !context.coordinator.hasPendingLoad else { return }
        if tv.text != text && !context.coordinator.isEditingNow {
            context.coordinator.load(text, into: tv)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UITextViewDelegate {
        private let text: Binding<String>
        private(set) var hasPendingLoad = false
        var isEditingNow = false

        init(text: Binding<String>) {
            self.text = text
        }

        /// 小文本直接放；大文本先留空，等界面出来下一拍再灌，避免打开即卡
        func load(_ value: String, into tv: UITextView) {
            if value.utf16.count < 20_000 {
                tv.text = value
                return
            }
            tv.text = ""
            hasPendingLoad = true
            DispatchQueue.main.async { [weak self, weak tv] in
                guard let self, let tv else { return }
                if tv.text.isEmpty {
                    tv.text = value
                }
                self.hasPendingLoad = false
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            isEditingNow = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            isEditingNow = false
        }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
        }
    }
}

private struct ScrollContentBackgroundHidden: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}

private struct SourceDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.json, .plainText, .item],
            asCopy: true
        )
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: SourceDocumentPicker
        init(_ parent: SourceDocumentPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            parent.onPick(url)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}
