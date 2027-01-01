import Foundation
import CryptoKit

/// 电台线路解析。
///
/// 一个台尽量给出多条线路，第一条不通就换下一条：
/// - 地方台走蜻蜓 FM，两个独立域名各算一条；
/// - 央广走官方云听接口，官方每次返回的 key 都会变，所以播放前实时取，
///   并且把低码率、高码率、mp3 几档都收进来当备用线路。
enum RadioStreamResolver {

    // MARK: - 蜻蜓（地方台）

    /// 线路模板来自远程配置，{resId} 会被替换成电台编号。
    /// 某个域名哪天挂了，改仓库里的 radio-config/sources.json 就行，不用发新版。
    static func qingtingSources(resId: String) -> [URL] {
        RadioSources.current.qingting
            .map { $0.replacingOccurrences(of: "{resId}", with: resId) }
            .compactMap { URL(string: $0) }
    }

    // MARK: - 央广（官方云听）

    private static let cacheSeconds: TimeInterval = 300

    private static var cache: [String: [URL]] = [:]
    private static var cacheTime: Date?
    private static let cacheLock = NSLock()

    static func officialSources(contentId: String) async -> [URL] {
        cacheLock.lock()
        let fresh = cacheTime.map { Date().timeIntervalSince($0) < cacheSeconds } ?? false
        if fresh, let hit = cache[contentId] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        let list = await fetchCentralList()

        cacheLock.lock()
        if !list.isEmpty {
            cache = list
            cacheTime = Date()
        }
        cacheLock.unlock()

        return list[contentId] ?? []
    }

    private static func fetchCentralList() async -> [String: [URL]] {
        let config = RadioSources.current
        let params = ["categoryId": "0", "provinceCode": "0"]
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let sign = signature(params: params, timestamp: timestamp, key: config.centralKey)

        var comps = URLComponents(string: config.centralEndpoint)
        comps?.queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        guard let url = comps?.url else { return [:] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("0000", forHTTPHeaderField: "equipmentId")
        request.setValue("WEB", forHTTPHeaderField: "platformCode")
        request.setValue(timestamp, forHTTPHeaderField: "timestamp")
        request.setValue(sign, forHTTPHeaderField: "sign")
        request.setValue("okhttp/3.12.0", forHTTPHeaderField: "User-Agent")

        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data),
              let root = json as? [String: Any],
              let rows = root["data"] as? [[String: Any]]
        else { return [:] }

        var result: [String: [URL]] = [:]
        for row in rows {
            guard let contentId = stringValue(row["contentId"]) else { continue }
            var urls: [URL] = []
            // 低码率先给（稳），高码率和 mp3 依次兜底
            for field in ["playUrlLow", "playUrlHigh", "mp3PlayUrlLow", "mp3PlayUrlHigh", "playUrlMulti"] {
                guard let raw = stringValue(row[field]), let url = URL(string: raw) else { continue }
                if !urls.contains(url) { urls.append(url) }
            }
            if !urls.isEmpty { result[contentId] = urls }
        }
        return result
    }

    private static func stringValue(_ any: Any?) -> String? {
        if let text = any as? String, !text.isEmpty { return text }
        if let number = any as? Int { return String(number) }
        if let number = any as? Double { return String(Int(number)) }
        return nil
    }

    private static func signature(params: [String: String], timestamp: String, key: String) -> String {
        let body = params.keys.sorted().map { "\($0)=\(params[$0]!)" }.joined(separator: "&")
        let raw = body + "&timestamp=" + timestamp + "&key=" + key
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    // MARK: - 统一入口

    static func sources(for station: RadioStation) async -> [URL] {
        // 网络电台：配置里给的就是最终地址，不解析，也没有备用线路
        if let direct = station.directURL, !direct.isEmpty, let url = URL(string: direct) {
            return [url]
        }
        if let contentId = CentralRadio.contentId(from: station.resId) {
            return await officialSources(contentId: contentId)
        }
        return qingtingSources(resId: station.resId)
    }
}
