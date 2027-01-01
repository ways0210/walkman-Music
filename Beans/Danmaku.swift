import Foundation
import Compression
import SwiftUI
import UIKit

/// 一条 B 站弹幕（滚动型）。
struct DanmakuItem {
    let time: Double
    let text: String
    let colorValue: Int
}

/// 正在屏幕上飞的弹幕。
struct LiveDanmaku: Identifiable {
    let id: Int
    let text: String
    let color: Color
    let y: CGFloat
    let width: CGFloat
    let duration: Double
    let fontSize: CGFloat
    let bornAt: Double
}

enum BiliDanmakuAPI {
    /// 取弹幕 XML（服务端用 deflate 压过，需要自己解）。
    static func fetch(cid: Int) async -> [DanmakuItem] {
        guard cid > 0, let url = URL(string: "https://api.bilibili.com/x/v1/dm/list.so?oid=\(cid)") else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")

        guard let (data, _) = try? await URLSession.shared.data(for: request), !data.isEmpty else { return [] }

        var body = data
        if body.first != UInt8(ascii: "<") {
            if let inflated = inflateRaw(body) {
                body = inflated
            } else if let inflated = try? (body as NSData).decompressed(using: .zlib) {
                body = inflated as Data
            }
        }

        let parser = DanmakuXMLParser()
        let xml = XMLParser(data: body)
        xml.delegate = parser
        xml.parse()
        return parser.items
    }

    /// 原始 deflate 解压，输出不够就翻倍重试。
    private static func inflateRaw(_ data: Data) -> Data? {
        var capacity = max(data.count * 14, 1 << 20)
        for _ in 0..<4 {
            var output = Data(count: capacity)
            let written: Int = output.withUnsafeMutableBytes { destination -> Int in
                guard let destinationPointer = destination.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return data.withUnsafeBytes { source -> Int in
                    guard let sourcePointer = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(
                        destinationPointer,
                        capacity,
                        sourcePointer,
                        data.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if written > 0 {
                return output.prefix(written)
            }
            capacity *= 4
        }
        return nil
    }
}

private final class DanmakuXMLParser: NSObject, XMLParserDelegate {
    var items: [DanmakuItem] = []

    private var pending: String?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        guard elementName == "d" else { return }
        pending = attributes["p"]
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if pending != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard elementName == "d", let p = pending else { return }
        defer { pending = nil }
        let parts = p.split(separator: ",")
        guard parts.count >= 4,
              let time = Double(parts[0]),
              let mode = Int(parts[1]),
              mode == 1 || mode == 2 || mode == 3,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let color = Int(parts[3]) ?? 0xFFFFFF
        items.append(DanmakuItem(time: time, text: text, colorValue: color))
    }
}

/// 弹幕调度：按播放时间把弹幕分配轨道发出来。
final class DanmakuEngine: ObservableObject {
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { live = [] }
        }
    }
    /// 弹幕占画面高度比例：0.35 / 0.5 / 0.7
    @Published var area: Double {
        didSet {
            UserDefaults.standard.set(area, forKey: Self.areaKey)
            live = []
            laneBusyUntil = []
        }
    }
    /// 0 慢 / 1 标准 / 2 快
    @Published var speedLevel: Int {
        didSet { UserDefaults.standard.set(speedLevel, forKey: Self.speedKey) }
    }
    @Published private(set) var live: [LiveDanmaku] = []
    @Published private(set) var total: Int = 0

    private static let enabledKey = "beans.danmaku.enabled"
    private static let areaKey = "beans.danmaku.area"
    private static let speedKey = "beans.danmaku.speed"

    private var items: [DanmakuItem] = []
    private var cursor = 0
    private var lastTime: Double = -1
    private var laneBusyUntil: [Double] = []
    private var nextID = 1
    private let fontSize: CGFloat = 15

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.enabledKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: Self.enabledKey)
        }
        let savedArea = defaults.double(forKey: Self.areaKey)
        area = savedArea > 0 ? savedArea : 0.5
        speedLevel = defaults.object(forKey: Self.speedKey) as? Int ?? 1
    }

    var travelSeconds: Double {
        switch speedLevel {
        case 0: return 12
        case 2: return 7
        default: return 9
        }
    }

    func load(cid: Int) async {
        let list = await BiliDanmakuAPI.fetch(cid: cid)
        await MainActor.run {
            self.items = list.sorted { $0.time < $1.time }
            self.total = list.count
            self.reset(at: 0)
        }
    }

    func reset(at time: Double) {
        live = []
        lastTime = time - 0.3
        cursor = items.firstIndex { $0.time >= time } ?? items.count
        laneBusyUntil = []
    }

    func clear() {
        live = []
        items = []
        total = 0
        cursor = 0
        lastTime = -1
    }

    /// 播放进度每跳一次就推进一次。
    func tick(time: Double, size: CGSize, playing: Bool) {
        guard isEnabled, playing, !items.isEmpty, size.width > 40, size.height > 40 else { return }

        // 手动拖动进度条后重新对齐
        if time < lastTime - 1.0 || time > lastTime + 3.0 {
            reset(at: time)
        }
        lastTime = time

        let now = Date().timeIntervalSince1970
        let before = live.count
        var next = live
        next.removeAll { now - $0.bornAt > $0.duration + 0.6 }

        let laneHeight = fontSize + 9
        let laneCount = max(3, min(14, Int(size.height * area / laneHeight)))
        if laneBusyUntil.count != laneCount {
            laneBusyUntil = Array(repeating: -1, count: laneCount)
        }

        while cursor < items.count && items[cursor].time <= time {
            let item = items[cursor]
            cursor += 1
            emit(item, size: size, laneCount: laneCount, laneHeight: laneHeight, now: now, into: &next)
        }

        // 没有增减就不刷新，避免每 0.25 秒整层重排
        if next.count != before { live = next }
    }

    private func emit(_ item: DanmakuItem, size: CGSize, laneCount: Int, laneHeight: CGFloat, now: Double, into next: inout [LiveDanmaku]) {
        guard let lane = (0..<laneCount).first(where: { laneBusyUntil[$0] <= now }) else { return }

        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let width = (item.text as NSString).size(withAttributes: [.font: font]).width + 12

        // 长弹幕占轨道更久，避免撞车
        let busy = 0.6 + Double(width / max(size.width, 1)) * travelSeconds * 1.6
        laneBusyUntil[lane] = now + min(2.4, busy)

        let liveItem = LiveDanmaku(
            id: nextID,
            text: item.text,
            color: Self.color(from: item.colorValue),
            y: 8 + CGFloat(lane) * laneHeight,
            width: width,
            duration: travelSeconds,
            fontSize: fontSize,
            bornAt: now
        )
        nextID += 1
        next.append(liveItem)
    }

    private static func color(from value: Int) -> Color {
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        return Color(red: red, green: green, blue: blue)
    }
}

/// 屏幕上飞的弹幕层。
struct DanmakuOverlay: View {
    let live: [LiveDanmaku]
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(live) { item in
                DanmakuRow(item: item, screenWidth: size.width)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }
}

private struct DanmakuRow: View {
    let item: LiveDanmaku
    let screenWidth: CGFloat

    @State private var offsetX: CGFloat = 0

    var body: some View {
        Text(item.text)
            .font(.system(size: item.fontSize, weight: .semibold))
            .foregroundStyle(item.color)
            .shadow(color: .black.opacity(0.55), radius: 1)
            .lineLimit(1)
            .fixedSize()
            .offset(x: offsetX, y: item.y)
            .onAppear {
                offsetX = screenWidth
                withAnimation(.linear(duration: item.duration)) {
                    offsetX = -item.width
                }
            }
    }
}

/// 弹幕设置：开关、显示区域、速度。
struct DanmakuSettingsSheet: View {
    @ObservedObject var engine: DanmakuEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("弹幕")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Toggle("", isOn: $engine.isEnabled)
                    .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("显示区域")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("显示区域", selection: $engine.area) {
                    Text("1/3").tag(0.35)
                    Text("1/2").tag(0.5)
                    Text("2/3").tag(0.7)
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("速度")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("速度", selection: $engine.speedLevel) {
                    Text("慢").tag(0)
                    Text("标准").tag(1)
                    Text("快").tag(2)
                }
                .pickerStyle(.segmented)
            }

            Button {
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.beansAmber, in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)
        }
        .padding(20)
    }
}
