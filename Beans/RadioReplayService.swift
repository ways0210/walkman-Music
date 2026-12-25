import Foundation

/// 地方台的回听（回播）。
///
/// 蜻蜓的节目录音放在 lcache 上，地址规律是：
/// `https://lcache.qtfm.cn/cache/{yyyyMMdd}/{channelId}/{channelId}_{yyyyMMdd}_{起}_{止}_{码率}_0.aac`
///
/// 几个实测确认过的点：
/// - 起止时间必须跟节目单里的 `start_time` / `end_time` 逐秒一致，差一分钟就是 403；
/// - 码率有 24 和 64 两档，64 音质明显好，文件也大（一小时约 28MB）；
/// - 只能取已经录完的档：今天还没结束的那一档还没生成；
/// - 大约保留一周（实测 6 天前的还能播，8 天前就 403 了）；
/// - 服务器支持 Range，所以能直接拖进度条。
enum RadioReplayService {

    static let host = "https://lcache.qtfm.cn/cache"

    /// 一天的回听记录
    struct Day: Identifiable, Hashable {
        let date: Date
        /// yyyyMMdd，拼地址用
        let dateKey: String
        /// 1 = 周日 … 7 = 周六，正好是蜻蜓节目单接口的 day 参数
        let weekday: Int

        var id: String { dateKey }

        var label: String {
            let calendar = Calendar.current
            if calendar.isDateInToday(date) { return "今天" }
            if calendar.isDateInYesterday(date) { return "昨天" }
            let start = calendar.startOfDay(for: Date())
            if let before = calendar.date(byAdding: .day, value: -2, to: start),
               calendar.isDate(date, inSameDayAs: before) { return "前天" }
            let formatter = DateFormatter()
            formatter.dateFormat = "M月d日"
            return formatter.string(from: date)
        }

        var isToday: Bool { Calendar.current.isDateInToday(date) }
    }

    /// 最近多少天能回听
    static let maxDays = 7

    /// 最近 count 天，今天排在最前
    static func recentDays(_ count: Int = maxDays) -> [Day] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let keyFormatter = DateFormatter()
        keyFormatter.dateFormat = "yyyyMMdd"
        return (0..<count).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return Day(
                date: date,
                dateKey: keyFormatter.string(from: date),
                weekday: calendar.component(.weekday, from: date)
            )
        }
    }

    /// 某一档节目的录音地址
    static func url(channelId: String, dateKey: String, start: String, end: String, bitrate: Int = 64) -> URL? {
        let s = start.replacingOccurrences(of: ":", with: "")
        let e = end.replacingOccurrences(of: ":", with: "")
        guard s.count == 6, e.count == 6 else { return nil }
        let path = "\(host)/\(dateKey)/\(channelId)/\(channelId)_\(dateKey)_\(s)_\(e)_\(bitrate)_0.aac"
        return URL(string: path)
    }

    /// 这段录音到底存不存在：先试 64k，没有再退回 24k。
    static func resolve(channelId: String, dateKey: String, start: String, end: String) async -> URL? {
        if let high = url(channelId: channelId, dateKey: dateKey, start: start, end: end, bitrate: 64),
           await exists(high) {
            return high
        }
        if let low = url(channelId: channelId, dateKey: dateKey, start: start, end: end, bitrate: 24),
           await exists(low) {
            return low
        }
        return nil
    }

    static func exists(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse
        else { return false }
        return http.statusCode == 200
    }
}
