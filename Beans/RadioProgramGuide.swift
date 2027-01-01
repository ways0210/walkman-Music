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
    /// 央广当天的节目单：按「台 + 日期」记，跨天自动失效
    private var loadedCentralKey: String?
    private var task: Task<Void, Never>?

    var isEmpty: Bool { slots.isEmpty }

    func load(for station: RadioStation) {
        if station.isCentral {
            loadCentral(station)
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

    /// 央广那 19 个台不走蜻蜓那套节目单，改用央广自己的当天编排接口。
    /// 以前这里直接 clear()，所以直播页看不到「正在播什么、接下来是什么」，
    /// 只有详情页的回听列表有数据。
    private func loadCentral(_ station: RadioStation) {
        let today = RadioProgramGuide.dayKey()
        let key = station.resId + "|" + today
        // 同一个台同一天、而且手里已经有数据了才跳过；
        // 上次拉空了不能记成「已加载」，否则一整天都不会再试
        if loadedCentralKey == key, !slots.isEmpty { return }
        loadedCentralKey = key
        publish([])
        task?.cancel()
        guard let contentId = CentralRadio.contentId(from: station.resId) else { return }
        task = Task { [weak self] in
            guard let self else { return }
            let items = await RadioMetaService.centralPrograms(contentId: contentId, date: today)
            guard !Task.isCancelled else { return }
            let slots = RadioProgramGuide.slots(from: items)
            if slots.isEmpty {
                // 刚启动网络没就绪、接口一时抽风，都会是空的；把标记放开，下次进来再拉
                if self.loadedCentralKey == key { self.loadedCentralKey = nil }
                self.publish([])
                return
            }
            self.publish(slots)
        }
    }

    /// 详情页已经把当天编排拉到手了，直接灌进来，省一次请求
    func adopt(_ items: [RadioProgramItem], resId: String) {
        let slots = RadioProgramGuide.slots(from: items)
        guard !slots.isEmpty else { return }
        loadedCentralKey = resId + "|" + RadioProgramGuide.dayKey()
        publish(slots)
    }

    /// 界面上的「重试」：不管缓存标记，重新拉一遍
    func forceLoad(for station: RadioStation) {
        if station.isCentral {
            loadedCentralKey = nil
            loadCentral(station)
            return
        }
        loadedResId = nil
        load(for: station)
    }

    static func slots(from items: [RadioProgramItem]) -> [RadioProgramSlot] {
        items.compactMap { item -> RadioProgramSlot? in
            guard let s = clock(item.start), let e = clock(item.end), e > s else { return nil }
            return RadioProgramSlot(title: item.title, start: s, end: e)
        }
        .sorted { $0.start < $1.start }
    }

    static func dayKey(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 央广接口给的是 HH:mm，跟蜻蜓那套 HH:mm:ss 不一样，这里两种都认
    static func clock(_ text: String) -> Int? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2: return parts[0] * 3600 + parts[1] * 60
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default: return nil
        }
    }

    func clear() {
        loadedResId = nil
        loadedCentralKey = nil
        task?.cancel()
        publish([])
    }

    /// 当前在播的那一档；落在空档里就返回紧接着的下一档
    func nowPlaying(at date: Date = Date()) -> RadioProgramSlot? {
        current(at: date) ?? next(after: date)
    }

    /// 不依赖 shared 实例的版本：列表页要算「19 个台各自在播什么」，
    /// 每台一份 slots，不能都塞进 shared 里
    static func current(in slots: [RadioProgramSlot], at date: Date = Date()) -> RadioProgramSlot? {
        let now = secondsSinceMidnight(date)
        return slots.first { $0.contains(now) }
    }

    static func next(in slots: [RadioProgramSlot], after date: Date = Date()) -> RadioProgramSlot? {
        let now = secondsSinceMidnight(date)
        return slots.first { $0.start > now }
    }

    /// 148 秒 → "00:02"；列表里显示成 15:00-16:00
    static func clockText(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%02d:%02d", (clamped / 3600) % 24, (clamped % 3600) / 60)
    }

    static func rangeText(_ slot: RadioProgramSlot) -> String {
        "\(clockText(slot.start))-\(clockText(slot.end))"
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
