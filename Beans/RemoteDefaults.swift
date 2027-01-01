import Foundation

// MARK: - 远程默认值
//
// 音乐侧一堆开关（封面转不转、光效开不开、歌词效果……）现在都是代码里写死的默认值。
// 这里把它们改成"远程给默认值、本地可覆盖"：
//
// · 用户从没动过某个开关 → 用远程下发的值
// · 用户自己调过 → 永远以本地为准，远程不会把它冲掉
//
// 用的是 UserDefaults.register(defaults:)：注册值只在 key 不存在时生效，
// 所以天然就是"只是默认值"，不会覆盖用户设置。
//
// 以后想调默认行为，只改 music.json 里的 defaults，不用发版、也不用改代码。

/// 远程值可以是布尔、整数、小数、字符串，解析时按这个顺序试
enum RemoteValue: Codable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        // 先试 Bool：JSON 里 true/false 只有布尔能解出来
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Int.self) {
            self = .int(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .double(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "不支持的默认值类型")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }

    var anyValue: Any {
        switch self {
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .string(let value): return value
        }
    }
}

enum RemoteDefaults {
    /// 已经注册过的键值，合并后再整体注册，后到的配置覆盖同名的旧值
    private static var registered: [String: Any] = [:]

    /// 把远程给的默认值铺进 UserDefaults，重复调用安全
    static func apply(_ raw: [String: RemoteValue]?) {
        guard let raw, !raw.isEmpty else { return }
        var map: [String: Any] = [:]
        for (key, value) in raw where key.hasPrefix("beans.") {
            map[key] = value.anyValue
        }
        guard !map.isEmpty else { return }
        registered.merge(map) { _, new in new }
        UserDefaults.standard.register(defaults: registered)
    }

    /// 冷启动先用上次缓存的配置铺一遍，不等网络请求
    static func applyCached() {
        apply(RadioCatalogStore.music?.defaults)
    }
}
