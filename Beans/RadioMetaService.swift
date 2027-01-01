import Foundation
import CryptoKit

/// 电台的资料与节目单。
///
/// - 地方台：蜻蜓的频道详情 + 7 天节目单（只有节目名和时间，蜻蜓不提供地方台录音）
/// - 央广：官方接口能拿到过去的节目录音，可以回听、可以下载
struct RadioChannelDetail {
    let id: String
    let title: String
    let cover: String
    let summary: String
    let audience: Int
    let rankTitle: String
    let rank: Int
}

struct RadioProgramItem: Identifiable, Hashable {
    let id: String
    let title: String
    let start: String
    let end: String
    let audioURL: String

    var timeRange: String {
        let s = start.count >= 5 ? String(start.prefix(5)) : start
        let e = end.count >= 5 ? String(end.prefix(5)) : end
        return "\(s) - \(e)"
    }
}

struct RadioDayPrograms: Identifiable {
    var id: Int { dayIndex }
    /// 1 = 今天，2 = 明天 …
    let dayIndex: Int
    let programs: [RadioProgramItem]

    var label: String {
        switch dayIndex {
        case 1: return "今天"
        case 2: return "明天"
        case 3: return "后天"
        default: return "第 \(dayIndex) 天"
        }
    }
}

enum RadioMetaService {

    // MARK: - 蜻蜓

    /// 蜻蜓的频道 id 和 res_id 不是一个东西。
    /// res_id 拉下来的 m3u8 里，切片路径中间那段就是频道 id，从那儿取。
    static func channelId(forResId resId: String) async -> String? {
        guard let url = URL(string: "https://ls.qingting.fm/live/\(resId).m3u8") else { return nil }
        guard let text = await text(from: url) else { return nil }
        guard let anchor = text.range(of: "/live/") else { return nil }
        let digits = text[anchor.upperBound...].prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }

    static func detail(channelId: String) async -> RadioChannelDetail? {
        guard let url = URL(string: "https://rapi.qingting.fm/channels/\(channelId)") else { return nil }
        guard let data = await data(from: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["Data"] as? [String: Any]
        else { return nil }

        return RadioChannelDetail(
            id: string(raw["id"]) ?? channelId,
            title: string(raw["title"]) ?? "",
            cover: string(raw["cover"]) ?? "",
            summary: string(raw["description"]) ?? "",
            audience: Int(string(raw["audience_count"]) ?? "0") ?? 0,
            rankTitle: string(raw["top_category_title"]) ?? "",
            rank: Int(string(raw["top_category_play_w_rank"]) ?? "0") ?? 0
        )
    }

    /// 整周的节目编排。
    ///
    /// 蜻蜓的节目单是按星期排的：`day` 参数就是星期几（1 = 周日 … 7 = 周六），
    /// 一次把 1-7 全要回来，本地再按日期挑星期几那一份。
    /// 所以想回听哪天，就拿那天是星期几去查这张表。
    static func weeklyPlaybills(channelId: String) async -> [Int: [RadioProgramItem]] {
        let days = (1...7).map(String.init).joined(separator: ",")
        guard let url = URL(string: "https://rapi.qtfm.cn/v2/channels/\(channelId)/playbills?day=\(days)") else { return [:] }
        guard let data = await data(from: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return [:] }

        var result: [Int: [RadioProgramItem]] = [:]
        for key in payload.keys {
            guard let index = Int(key), let rows = payload[key] as? [[String: Any]] else { continue }
            let items: [RadioProgramItem] = rows.compactMap { row in
                guard let title = string(row["title"]), !title.isEmpty else { return nil }
                return RadioProgramItem(
                    id: string(row["id"]) ?? UUID().uuidString,
                    title: title,
                    start: string(row["start_time"]) ?? "",
                    end: string(row["end_time"]) ?? "",
                    audioURL: ""
                )
            }
            result[index] = items.sorted { $0.start < $1.start }
        }
        return result
    }

    static func playbills(channelId: String) async -> [RadioDayPrograms] {
        guard let url = URL(string: "https://rapi.qingting.fm/channels/\(channelId)/playbills") else { return [] }
        guard let data = await data(from: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let days = root["Data"] as? [String: Any]
        else { return [] }

        var result: [RadioDayPrograms] = []
        for index in 1...7 {
            guard let rows = days["\(index)"] as? [[String: Any]] else { continue }
            let items: [RadioProgramItem] = rows.compactMap { row in
                guard let title = string(row["title"]), !title.isEmpty else { return nil }
                return RadioProgramItem(
                    id: string(row["id"]) ?? UUID().uuidString,
                    title: title,
                    start: string(row["start_time"]) ?? "",
                    end: string(row["end_time"]) ?? "",
                    audioURL: ""
                )
            }
            if !items.isEmpty {
                result.append(RadioDayPrograms(dayIndex: index, programs: items))
            }
        }
        return result
    }

    // MARK: - 央广回听

    private static var centralKey: String { RadioSources.current.centralKey }
    private static let centralHost = "https://ytmsout.radio.cn"

    /// 某天的节目（含录音地址，录音永久有效）
    static func centralPrograms(contentId: String, date: String) async -> [RadioProgramItem] {
        let params = ["date": date, "broadcastId": contentId]
        guard let rows = await centralRequest(path: "/web/appProgram/listByDate", params: params) else { return [] }
        return rows.compactMap { row in
            guard let name = string(row["programName"]), !name.isEmpty else { return nil }
            let start = timestampText(row["startTime"])
            let end = timestampText(row["endTime"])
            // 还没播到的节目，官方接口是不给录音地址的（下载地址和低码率地址都是空）。
            // 以前这里遇到空地址就把整行丢掉，结果「节目单」只剩今天已经播完的那几档，
            // 直播页的「正在播 / 接下来」永远是空的。节目单只要标题和时间，先把行留下，
            // 需要能点开回听的地方自己按 audioURL 是否为空筛一遍。
            let audio = string(row["downloadUrl"]) ?? string(row["playUrlLow"]) ?? ""
            return RadioProgramItem(
                id: string(row["programId"]) ?? (name + start),
                title: name,
                start: start,
                end: end,
                audioURL: audio
            )
        }
    }

    private static func centralRequest(path: String, params: [String: String]) async -> [[String: Any]]? {
        var query = params
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let body = query.keys.sorted().map { "\($0)=\(query[$0]!)" }.joined(separator: "&")
        let raw = body + "&timestamp=" + timestamp + "&key=" + centralKey
        let sign = Insecure.MD5.hash(data: Data(raw.utf8)).map { String(format: "%02X", $0) }.joined()

        var comps = URLComponents(string: centralHost + path)
        comps?.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
        guard let url = comps?.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("0000", forHTTPHeaderField: "equipmentId")
        request.setValue("WEB", forHTTPHeaderField: "platformCode")
        request.setValue(timestamp, forHTTPHeaderField: "timestamp")
        request.setValue(sign, forHTTPHeaderField: "sign")
        request.setValue("okhttp/3.12.0", forHTTPHeaderField: "User-Agent")

        guard let data = await data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data),
              let root = json as? [String: Any]
        else { return nil }
        return root["data"] as? [[String: Any]]
    }

    // MARK: - 小工具

    private static func text(from url: URL) async -> String? {
        guard let data = await data(from: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func data(from url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        return await data(for: request)
    }

    private static func data(for request: URLRequest) async -> Data? {
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return data
    }

    private static func string(_ any: Any?) -> String? {
        if let text = any as? String { return text }
        if let number = any as? Int { return String(number) }
        if let number = any as? Double { return String(Int(number)) }
        return nil
    }

    /// 央广的时间是毫秒时间戳，转成 HH:mm
    private static func timestampText(_ any: Any?) -> String {
        guard let text = string(any), let ms = Double(text) else { return "" }
        let date = Date(timeIntervalSince1970: ms / 1000)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
