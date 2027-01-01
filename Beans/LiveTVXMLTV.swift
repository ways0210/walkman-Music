import Foundation

/// 第三方 XMLTV 节目单（老张 EPG 那种整份文件）。
/// 央视有自己的接口更准，这份主要给卫视这些没 code 的台补节目单：
/// 整份九百多 KB，拉一次解析一次，之后 12 小时都吃内存里这份，不再麻烦源站。
enum LiveTVXMLTV {
    /// 远程配置里给了地址才启用
    static var source: String? {
        let value = (LiveTVStore.config.xmltv ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static let ttl: TimeInterval = 12 * 3600
    private static let lock = NSLock()
    private static var table: [String: [TVProgramSlot]] = [:]
    private static var fetchedAt: Date?
    private static var isLoading = false

    /// 某个台今天的节目单，按台名归一后的 key 取
    static func slots(name: String) async -> [TVProgramSlot] {
        let map = await load()
        return map[LiveTVStore.channelKey(name)] ?? []
    }

    /// 整份节目单，进页面时拉一次就够所有台用
    static func load() async -> [String: [TVProgramSlot]] {
        if let ready = valid() { return ready }
        if isLoading {
            // 已经有人在拉了，等它拉完直接用，别重复下一份九百 K
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if let ready = valid() { return ready }
                if !isLoading { break }
            }
            lock.lock()
            let old = table
            lock.unlock()
            return old
        }
        isLoading = true
        let result = await fetch()
        isLoading = false
        return result
    }

    private static func valid() -> [String: [TVProgramSlot]]? {
        lock.lock()
        defer { lock.unlock() }
        guard !table.isEmpty, let stamp = fetchedAt, Date().timeIntervalSince(stamp) < ttl else { return nil }
        return table
    }

    private static func fetch() async -> [String: [TVProgramSlot]] {
        lock.lock()
        let old = table
        lock.unlock()

        guard let address = source, let url = URL(string: address) else { return old }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        guard let (data, _) = try? await URLSession.shared.data(for: request), !data.isEmpty else {
            // 这次没拉到就先用旧的，别把已经显示的节目单甩掉
            return old
        }

        let parsed = await Task.detached(priority: .utility) { LiveTVXMLTV.parse(data) }.value
        guard !parsed.isEmpty else { return old }

        lock.lock()
        table = parsed
        fetchedAt = Date()
        lock.unlock()
        return parsed
    }

    // MARK: 解析

    /// XMLTV 是标准格式，用系统自带的流式解析，九百 K 在后台跑不会卡界面
    private static func parse(_ data: Data) -> [String: [TVProgramSlot]] {
        let delegate = XMLTVDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return [:] }

        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: LiveTVStore.config.timezone ?? "Asia/Shanghai")
            ?? TimeZone(identifier: "Asia/Shanghai")
        stamp.dateFormat = "yyyyMMddHHmmss"

        let clock = DateFormatter()
        clock.locale = Locale(identifier: "zh_CN")
        clock.timeZone = stamp.timeZone
        clock.dateFormat = "HH:mm"

        let now = Date()
        // 留一点余量：往前 3 小时（正在播的那条不能漏）、往后 30 小时
        let low = now.addingTimeInterval(-3 * 3600)
        let high = now.addingTimeInterval(30 * 3600)

        var out: [String: [TVProgramSlot]] = [:]
        for item in delegate.programmes {
            guard let name = delegate.channelNames[item.channel], !item.title.isEmpty else { continue }
            guard let start = stamp.date(from: String(item.start.prefix(14))),
                  let stop = stamp.date(from: String(item.stop.prefix(14))),
                  stop > low, start < high
            else { continue }
            let key = LiveTVStore.channelKey(name)
            out[key, default: []].append(TVProgramSlot(
                id: "\(key)-\(Int(start.timeIntervalSince1970))",
                title: item.title,
                startTime: start,
                endTime: stop,
                startText: clock.string(from: start),
                endText: clock.string(from: stop),
                isOnAir: now >= start && now < stop
            ))
        }
        for key in out.keys {
            guard var list = out[key] else { continue }
            list.sort { ($0.startTime ?? .distantPast) < ($1.startTime ?? .distantPast) }
            out[key] = list
        }
        return out
    }
}

/// 边读边扔，只留「台名」和「节目名 + 起止时间」，不把整棵树摊在内存里
private final class XMLTVDelegate: NSObject, XMLParserDelegate {
    struct Programme {
        var channel: String
        var start: String
        var stop: String
        var title: String
    }

    var channelNames: [String: String] = [:]
    var programmes: [Programme] = []

    private var channelId: String?
    private var inProgramme = false
    private var collectingChannel = false
    private var collectingTitle = false
    private var pending = Programme(channel: "", start: "", stop: "", title: "")
    private var buffer = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "channel":
            channelId = attributeDict["id"]
        case "programme":
            inProgramme = true
            pending = Programme(
                channel: attributeDict["channel"] ?? "",
                start: attributeDict["start"] ?? "",
                stop: attributeDict["stop"] ?? "",
                title: ""
            )
        case "display-name":
            if channelId != nil, !inProgramme {
                collectingChannel = true
                buffer = ""
            }
        case "title":
            if inProgramme {
                collectingTitle = true
                buffer = ""
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collectingChannel || collectingTitle { buffer += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "display-name":
            if collectingChannel, let channelId {
                channelNames[channelId] = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            collectingChannel = false
            buffer = ""
        case "title":
            if collectingTitle {
                pending.title = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            collectingTitle = false
            buffer = ""
        case "programme":
            if !pending.title.isEmpty, !pending.channel.isEmpty {
                programmes.append(pending)
            }
            inProgramme = false
        case "channel":
            channelId = nil
        default:
            break
        }
    }
}
