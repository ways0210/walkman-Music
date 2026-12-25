import Foundation

/// 直播里某一档节目的时间窗（用来显示「已经播了多少 / 总共多少」）。
struct RadioProgramSlot: Equatable, Identifiable {
    let title: String
    /// 距零点的秒数
    let start: Int
    let end: Int

    var id: String { "\(start)-\(end)" }
    var duration: Int { max(0, end - start) }

    func contains(_ secondsOfDay: Int) -> Bool {
        secondsOfDay >= start && secondsOfDay < end
    }
}

/// 直播节目的时间信息。
///
/// 直播流本身没有进度可言，但节目单里有起止时间，
/// 拿它算「45/60 分钟」就够用了。地方台走蜻蜓的周节目单。
///
/// 有的台节目单中间有空档（比如 06:00—07:00 没排节目），
/// 这时候就把下一档拿出来倒计时，免得播放页空一块。
final class RadioProgramGuide: ObservableObject {
    static let shared = RadioProgramGuide()

    @Published fileprivate(set) var slots: [RadioProgramSlot] = []

    private var channelIds: [String: String] = [:]
    private var loadedResId: String?
    private var task: Task<Void, Never>?

    var isEmpty: Bool { slots.isEmpty }

    func load(for station: RadioStation) {
        guard !station.isCentral else {
            clear()
            return
        }
        guard loadedResId != station.resId else { return }
        loadedResId = station.resId
        publish([])
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            var cid = self.channelIds[station.resId]
            if cid == nil {
                cid = await RadioMetaService.channelId(forResId: station.resId)
                if let cid { self.channelIds[station.resId] = cid }
            }
            guard let cid, !Task.isCancelled else { return }
            let week = await RadioMetaService.weeklyPlaybills(channelId: cid)
            guard !Task.isCancelled else { return }
            let weekday = Calendar.current.component(.weekday, from: Date())
            let items = week[weekday] ?? []
            let slots: [RadioProgramSlot] = items.compactMap { item in
                guard let s = RadioProgramGuide.seconds(item.start),
                      let e = RadioProgramGuide.seconds(item.end),
                      e > s else { return nil }
                return RadioProgramSlot(title: item.title, start: s, end: e)
            }
            .sorted { $0.start < $1.start }
            self.publish(slots)
        }
    }

    func clear() {
        loadedResId = nil
        task?.cancel()
        publish([])
    }

    /// 当前在播的那一档；落在空档里就返回紧接着的下一档
    func nowPlaying(at date: Date = Date()) -> RadioProgramSlot? {
        current(at: date) ?? next(after: date)
    }

    func current(at date: Date = Date()) -> RadioProgramSlot? {
        let now = RadioProgramGuide.secondsSinceMidnight(date)
        return slots.first { $0.contains(now) }
    }

    func next(after date: Date = Date()) -> RadioProgramSlot? {
        let now = RadioProgramGuide.secondsSinceMidnight(date)
        return slots.first { $0.start > now }
    }

    func remainingSeconds(of slot: RadioProgramSlot, at date: Date = Date()) -> Int {
        max(0, slot.end - RadioProgramGuide.secondsSinceMidnight(date))
    }

    private func publish(_ value: [RadioProgramSlot]) {
        DispatchQueue.main.async { [weak self] in
            self?.slots = value
        }
    }

    static func secondsSinceMidnight(_ date: Date = Date()) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
    }

    static func seconds(_ text: String) -> Int? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }
}
