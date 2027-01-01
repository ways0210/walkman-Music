import Foundation
import Combine

/// 本机听歌计时：给「账号信息」页显示「累计收听」和「平台同步」用。
///
/// 只记真实播放经过的时间（暂停、拖动都不算），主号和概念版各记一份待同步量——
/// 同一段播放对两个账号都是真实发生的，各自上报各自的增量，不虚报。
final class ListeningMeter: ObservableObject {
    static let shared = ListeningMeter()

    @Published private(set) var todaySeconds: Double = 0
    @Published private(set) var syncedMain: Int = 0
    @Published private(set) var syncedConcept: Int = 0

    private let defaults = UserDefaults.standard
    private let key = "beans.listening.meter.v1"
    private var pendingMain: Double = 0
    private var pendingConcept: Double = 0
    private var day = ""
    private var lastPersist: TimeInterval = 0

    private init() { load() }

    var pendingMainSeconds: Int { Int(pendingMain.rounded()) }
    var pendingConceptSeconds: Int { Int(pendingConcept.rounded()) }

    func add(_ seconds: Double) {
        guard seconds > 0 else { return }
        rollDayIfNeeded()
        todaySeconds += seconds
        // 没登录的账号不攒待同步，免得以后登录了一次性灌进去
        if KugouMusicAuth.shared.isLoggedIn { pendingMain += seconds }
        if KugouConceptAuth.shared.isLoggedIn { pendingConcept += seconds }
        let now = Date().timeIntervalSince1970
        if now - lastPersist >= 15 {
            lastPersist = now
            save()
            objectWillChange.send()
        }
    }

    func markSynced(_ seconds: Int, concept: Bool) {
        guard seconds > 0 else { return }
        if concept {
            pendingConcept = max(0, pendingConcept - Double(seconds))
            syncedConcept += seconds
        } else {
            pendingMain = max(0, pendingMain - Double(seconds))
            syncedMain += seconds
        }
        save()
        objectWillChange.send()
    }

    private func rollDayIfNeeded() {
        let today = Self.dayKey()
        guard day != today else { return }
        day = today
        todaySeconds = 0
        pendingMain = 0
        pendingConcept = 0
        syncedMain = 0
        syncedConcept = 0
        save()
    }

    private func load() {
        day = Self.dayKey()
        guard let saved = defaults.dictionary(forKey: key),
              (saved["day"] as? String) == day else {
            save()
            return
        }
        todaySeconds = (saved["today"] as? Double) ?? 0
        pendingMain = (saved["pendingMain"] as? Double) ?? 0
        pendingConcept = (saved["pendingConcept"] as? Double) ?? 0
        syncedMain = (saved["syncedMain"] as? Int) ?? 0
        syncedConcept = (saved["syncedConcept"] as? Int) ?? 0
    }

    private func save() {
        defaults.set([
            "day": day,
            "today": todaySeconds,
            "pendingMain": pendingMain,
            "pendingConcept": pendingConcept,
            "syncedMain": syncedMain,
            "syncedConcept": syncedConcept,
        ], forKey: key)
    }

    private static func dayKey() -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}
