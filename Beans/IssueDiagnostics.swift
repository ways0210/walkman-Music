import Foundation
import SwiftUI
import UIKit
import QuartzCore

/// 崩溃诊断：只在真的出问题时才落日志（闪退 / 卡死 / 持续掉帧）。
/// 平时不写文件，日志最多留 3 天，超过 3MB 或 40 个文件自动清旧。
final class IssueDiagnostics {
    static let shared = IssueDiagnostics()

    enum Kind: String {
        case crash
        case hang
        case jank

        var title: String {
            switch self {
            case .crash: return "闪退"
            case .hang: return "卡死"
            case .jank: return "掉帧"
            }
        }

        var icon: String {
            switch self {
            case .crash: return "xmark.octagon.fill"
            case .hang: return "hourglass"
            case .jank: return "speedometer"
            }
        }
    }

    struct Report: Identifiable {
        let id: String
        let url: URL
        let kind: Kind
        let date: Date
        let summary: String
    }

    let directory: URL

    private var hangTimer: DispatchSourceTimer?
    private var displayLink: CADisplayLink?
    private var appActive = false
    private var hangCooldownUntil = Date.distantPast
    private var jankCooldownUntil = Date.distantPast
    private var windowStart = CACurrentMediaTime()
    private var windowFrames = 0
    private var windowSlowFrames = 0
    private var windowWorstMS: Double = 0
    private var lastFrameTime: CFTimeInterval = 0
    private var started = false

    private static let retentionDays: Double = 3
    private static let maxBytes: Int64 = 3 * 1024 * 1024
    private static let maxFiles = 40
    private static let breadcrumbKey = "beans.crash.recentEvents"

    private init() {
        directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BeansLogs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - 生命周期

    func start() {
        guard !started else { return }
        started = true

        purgeOldLogs()

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appActive = true
            self?.startFrameMonitor()
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appActive = false
            self?.stopFrameMonitor()
        }

        appActive = UIApplication.shared.applicationState == .active
        startHangWatch()
        if appActive { startFrameMonitor() }
    }

    // MARK: - 卡死检测（主线程超时）

    private func startHangWatch() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "beans.hangwatch", qos: .utility))
        timer.schedule(deadline: .now() + 6, repeating: 4)
        timer.setEventHandler { [weak self] in
            guard let self, self.appActive, Date() > self.hangCooldownUntil else { return }

            let probe = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { probe.signal() }
            let result = probe.wait(timeout: .now() + .milliseconds(2400))
            guard result == .timedOut else { return }

            self.hangCooldownUntil = Date().addingTimeInterval(30)
            self.write(
                kind: .hang,
                title: "主线程卡死超过 2.4 秒",
                body: self.contextText()
            )
        }
        timer.resume()
        hangTimer = timer
    }

    // MARK: - 掉帧检测

    private func startFrameMonitor() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: FrameProxy.shared, selector: #selector(FrameProxy.step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        FrameProxy.shared.handler = { [weak self] in self?.handleFrame($0) }
        resetJankWindow()
    }

    private func stopFrameMonitor() {
        displayLink?.invalidate()
        displayLink = nil
        FrameProxy.shared.handler = nil
    }

    private func resetJankWindow() {
        windowStart = CACurrentMediaTime()
        windowFrames = 0
        windowSlowFrames = 0
        windowWorstMS = 0
        lastFrameTime = 0
    }

    private func handleFrame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        defer { lastFrameTime = now }

        guard lastFrameTime > 0 else { return }
        let delta = now - lastFrameTime
        let expected = link.targetTimestamp - link.timestamp
        guard expected > 0 else { return }

        windowFrames += 1
        if delta > expected * 2.5 {
            windowSlowFrames += 1
            windowWorstMS = max(windowWorstMS, delta * 1000)
        }

        let elapsed = now - windowStart
        guard elapsed >= 5 else { return }

        let effectiveFPS = Double(windowFrames) / elapsed
        let slowRatio = Double(windowSlowFrames) / Double(max(windowFrames, 1))
        let shouldReport = windowSlowFrames >= 10 && slowRatio >= 0.35 && Date() > jankCooldownUntil

        if shouldReport {
            jankCooldownUntil = Date().addingTimeInterval(180)
            write(
                kind: .jank,
                title: String(format: "5 秒内平均 %.1f 帧，慢帧 %d 次（最差 %.0f ms）", effectiveFPS, windowSlowFrames, windowWorstMS),
                body: contextText()
            )
        }
        resetJankWindow()
    }

    // MARK: - 写入与清理

    private func contextText() -> String {
        var lines: [String] = []
        lines.append("界面：\(BeansDiagnostics.shared.lastRoute)")
        let crumbs = UserDefaults.standard.stringArray(forKey: Self.breadcrumbKey) ?? []
        if crumbs.isEmpty {
            lines.append("最近操作：无")
        } else {
            lines.append("最近操作：")
            lines.append(contentsOf: crumbs.suffix(20).map { "  \($0)" })
        }
        return lines.joined(separator: "\n")
    }

    private func write(kind: Kind, title: String, body: String) {
        let now = Date()
        let stamp = Self.fileFormatter.string(from: now)
        let fileName = "\(kind.rawValue)-\(stamp).log"
        let url = directory.appendingPathComponent(fileName)

        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"

        let text = """
        [\(kind.title)] \(title)
        时间：\(Self.displayFormatter.string(from: now))
        版本：\(version) (\(build))
        设备：\(UIDevice.current.model) · \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)
        \(body)
        """

        try? text.write(to: url, atomically: true, encoding: .utf8)
        purgeOldLogs()
    }

    func reports() -> [Report] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        )) ?? []

        return files.compactMap { url -> Report? in
            let name = url.lastPathComponent
            guard name.hasSuffix(".log"),
                  let raw = name.split(separator: "-").first,
                  let kind = Kind(rawValue: String(raw)) else { return nil }
            let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            let date = attrs?.contentModificationDate ?? Date.distantPast
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let firstLine = text.split(separator: "\n").first.map(String.init) ?? name
            return Report(id: name, url: url, kind: kind, date: date, summary: firstLine)
        }
        .sorted { $0.date > $1.date }
    }

    func text(at url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? "日志已不存在"
    }

    func deleteAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "log" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 超过 3 天、超过 40 个文件或超过 3MB 的旧日志自动删除。
    func purgeOldLogs() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        let logs = files.filter { $0.pathExtension == "log" }
        guard !logs.isEmpty else { return }

        let now = Date()
        var survivors: [(url: URL, date: Date, size: Int64)] = []

        for url in logs {
            let values = try? url.resourceValues(forKeys: keys)
            let date = values?.contentModificationDate ?? Date.distantPast
            let size = Int64(values?.fileSize ?? 0)

            if now.timeIntervalSince(date) > Self.retentionDays * 86400 {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            survivors.append((url, date, size))
        }

        survivors.sort { $0.date > $1.date }

        var total: Int64 = 0
        for (index, item) in survivors.enumerated() {
            total += item.size
            if index >= Self.maxFiles || total > Self.maxBytes {
                try? FileManager.default.removeItem(at: item.url)
            }
        }
    }

    private static let fileFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()

    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

/// CADisplayLink 需要一个 NSObject 当 target。
private final class FrameProxy: NSObject {
    static let shared = FrameProxy()
    var handler: ((CADisplayLink) -> Void)?

    @objc func step(_ link: CADisplayLink) {
        handler?(link)
    }
}

/// 崩溃诊断面板：列出闪退 / 卡死 / 掉帧记录。
struct CrashDiagnosticsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var reports: [IssueDiagnostics.Report] = []

    var body: some View {
        NavigationStack {
            Group {
                if reports.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(Color.beansComment)
                        Text("没有发现异常记录")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        Text("只有真的闪退、卡死或持续掉帧才会记下来，正常使用不写日志。")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(reports) { report in
                                NavigationLink {
                                    CrashDiagnosticsDetail(report: report)
                                } label: {
                                    row(report)
                                }
                            }
                        } footer: {
                            Text("日志最多保留 3 天，超过 3MB 或 40 个文件会自动清旧。")
                                .font(BeansFont.appFont(10))
                        }
                    }
                }
            }
            .navigationTitle("崩溃诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !reports.isEmpty {
                        Button("清空") {
                            IssueDiagnostics.shared.deleteAll()
                            reload()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                IssueDiagnostics.shared.purgeOldLogs()
                reload()
            }
        }
    }

    private func row(_ report: IssueDiagnostics.Report) -> some View {
        HStack(spacing: 10) {
            Image(systemName: report.kind.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(report.kind == .crash ? Color.red : Color.beansAmber)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(report.summary)
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(2)
                Text(Self.dateFormatter.string(from: report.date))
                    .font(BeansFont.appFont(10))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .padding(.vertical, 2)
    }

    private func reload() {
        reports = IssueDiagnostics.shared.reports()
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()
}

struct CrashDiagnosticsDetail: View {
    let report: IssueDiagnostics.Report
    @State private var text: String = ""

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.beansLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(16)
        }
        .navigationTitle(report.kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: text) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .task {
            text = IssueDiagnostics.shared.text(at: report.url)
        }
    }
}