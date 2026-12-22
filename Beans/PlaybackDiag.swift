import Foundation
import SwiftUI
import UIKit

/// 轻量播放诊断日志：记录最近若干次"点歌→解析"的过程，方便定位播不出来的原因。
final class PlaybackDiag: ObservableObject {
    static let shared = PlaybackDiag()

    struct Entry: Identifiable {
        let id = UUID()
        let at: Date
        let text: String
    }

    @Published private(set) var entries: [Entry] = []

    private init() {}

    func log(_ text: String) {
        let stamp = Self.formatter.string(from: Date())
        print("[Beans播放] \(text)")
        if Thread.isMainThread {
            append("[\(stamp)] \(text)")
        } else {
            DispatchQueue.main.async { [weak self] in self?.append("[\(stamp)] \(text)") }
        }
    }

    private func append(_ text: String) {
        entries.append(Entry(at: Date(), text: text))
        if entries.count > 160 { entries.removeFirst(entries.count - 160) }
    }

    func clear() {
        entries = []
    }

    var allText: String {
        entries.map(\.text).joined(separator: "\n")
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

/// 播放诊断面板：给用户看（也能截图反馈）的解析明细。
struct PlaybackDiagSheet: View {
    @ObservedObject private var diag = PlaybackDiag.shared
    @Environment(\.dismiss) private var dismiss

    /// 选择模式：手动挑几行复制，不用整段贴给别人
    @State private var selectionMode = false
    @State private var selected = Set<UUID>()
    @State private var copiedHint: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if diag.entries.isEmpty {
                        Text("还没有记录。去点一首歌，再回来这里看。")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    } else {
                        ForEach(diag.entries.reversed()) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                if selectionMode {
                                    Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(selected.contains(entry.id) ? Color.beansAmber : Color.beansComment.opacity(0.45))
                                        .padding(.top, 1)
                                }
                                Text(entry.text)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color.beansLabel)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard selectionMode else { return }
                                if selected.contains(entry.id) {
                                    selected.remove(entry.id)
                                } else {
                                    selected.insert(entry.id)
                                }
                                BeansHaptics.tap()
                            }
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle(selectionMode ? "选择要复制的日志" : "播放诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selectionMode {
                        Button("取消") {
                            selectionMode = false
                            selected = []
                        }
                    } else {
                        Menu {
                            Button {
                                copyAll()
                            } label: {
                                Label("复制全部日志", systemImage: "doc.on.doc")
                            }
                            Button {
                                selected = []
                                selectionMode = true
                            } label: {
                                Label("选择片段复制", systemImage: "checklist")
                            }
                            Divider()
                            Button(role: .destructive) {
                                diag.clear()
                            } label: {
                                Label("清空日志", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if selectionMode {
                        Button(selected.isEmpty ? "复制" : "复制(\(selected.count))") {
                            copySelected()
                        }
                        .disabled(selected.isEmpty)
                    } else {
                        Button("关闭") { dismiss() }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let copiedHint {
                    Text(copiedHint)
                        .font(BeansFont.appFont(12, .medium))
                        .foregroundStyle(Color.beansLabel)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.beansComment.opacity(0.12), in: Capsule())
                        .padding(.bottom, 10)
                        .transition(.opacity)
                }
            }
        }
    }

    private func copyAll() {
        guard !diag.entries.isEmpty else {
            showHint("还没有日志可复制")
            return
        }
        UIPasteboard.general.string = diag.allText
        showHint("已复制全部日志（\(diag.entries.count) 条）")
    }

    private func copySelected() {
        // 按时间正序拼，读起来跟日志本身一致
        let text = diag.entries
            .filter { selected.contains($0.id) }
            .map(\.text)
            .joined(separator: "\n")
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        selectionMode = false
        showHint("已复制 \(selected.count) 条日志")
        selected = []
    }

    private func showHint(_ text: String) {
        BeansHaptics.success()
        withAnimation(.easeInOut(duration: 0.18)) { copiedHint = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            withAnimation(.easeInOut(duration: 0.18)) {
                if copiedHint == text { copiedHint = nil }
            }
        }
    }
}
