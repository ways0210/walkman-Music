import Foundation

/// 直播里当前这一档节目的时间窗（用来显示「已经播了多少 / 总共多少」）。
struct RadioProgramSlot: Equatable {
    let title: String
    /// 距零点的秒数
    let start: Int
    let end: Int

    var duration: Int { max(0, end - start) }
}

/// 直播节目的时间信息。
///
/// 直播流本身没有进度可言，但节目单里有起止时间，
/// 拿它算「45/60 分钟」就够用了。地方台走蜻蜓的周节目单，
/// 央广那几个台拿不到干净的时段，就不显示。
final class RadioProgramGuide: ObservableObject {
    static let shared = RadioProgramGuide()

    @Published fileprivate(set) var slot: RadioProgramSlot?

    private var channelIds: [String: String] = [:]
    private var loadedResId: String?
    private var task: Task<Void, Never>?

    func load(for station: RadioStation) {
        guard !station.isCentral else {
            clear()
            return
        }
        guard loadedResId != station.resId else { return }
        loadedResId = station.resId
        publish(nil)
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
            let now = RadioProgramGuide.secondsSinceMidnight()
            let items = week[weekday] ?? []
            guard let hit = items.first(where: { item in
                guard let s = RadioProgramGuide.seconds(item.start),
                      let e = RadioProgramGuide.seconds(item.end) else { return false }
                return now >= s && now < e
            }),
                let s = RadioProgramGuide.seconds(hit.start),
                let e = RadioProgramGuide.seconds(hit.end)
            else { return }
            self.publish(RadioProgramSlot(title: hit.title, start: s, end: e))
        }
    }

    func clear() {
        loadedResId = nil
        task?.cancel()
        publish(nil)
    }

    private func publish(_ value: RadioProgramSlot?) {
        DispatchQueue.main.async { [weak self] in
            self?.slot = value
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
