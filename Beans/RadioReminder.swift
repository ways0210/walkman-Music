import Foundation
import UserNotifications

/// 一条节目预约：到点用本地通知提醒。
struct RadioReminder: Codable, Identifiable, Hashable {
    let id: String
    let stationResId: String
    let stationName: String
    let cover: String
    let channelId: String
    let programTitle: String
    /// yyyy-MM-dd
    let date: String
    /// 距零点秒数
    let start: Int
    let end: Int

    var startDate: Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let day = formatter.date(from: date) else { return nil }
        let midnight = Calendar.current.startOfDay(for: day)
        return Calendar.current.date(byAdding: .second, value: start, to: midnight)
    }
}

/// 节目预约的存取与本地通知。
///
/// 只在「今天的节目」里约还没开始的那一档，提前一分钟弹通知。
/// 通知由系统托管：即使 App 被杀掉，到点也会响。
final class RadioReminderCenter: ObservableObject {
    static let shared = RadioReminderCenter()

    @Published private(set) var items: [RadioReminder] = []

    private let key = "beans.radio.reminders.v1"

    private init() {
        load()
        pruneExpired()
    }

    func isOn(_ id: String) -> Bool {
        items.contains { $0.id == id }
    }

    func toggle(_ reminder: RadioReminder) {
        if isOn(reminder.id) {
            remove(reminder.id)
        } else {
            add(reminder)
        }
    }

    func add(_ reminder: RadioReminder) {
        guard !isOn(reminder.id), let start = reminder.startDate else { return }
        let fireDate = start.addingTimeInterval(-60)
        guard fireDate > Date() else { return }

        items.append(reminder)
        persist()

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "马上开始：\(reminder.programTitle)"
            content.body = "\(reminder.stationName)，一分钟后开始"
            content.sound = .default

            let comps = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: fireDate
            )
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let request = UNNotificationRequest(
                identifier: reminder.id,
                content: content,
                trigger: trigger
            )
            center.add(request)
        }
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }
        persist()
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [id])
    }

    /// 清掉已经播完的预约
    private func pruneExpired() {
        let now = Date()
        let keep = items.filter { reminder in
            guard let start = reminder.startDate else { return false }
            return start.addingTimeInterval(TimeInterval(reminder.end - reminder.start)) > now
        }
        if keep.count != items.count {
            items = keep
            persist()
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([RadioReminder].self, from: data)
        else { return }
        items = saved
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
