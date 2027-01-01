import Foundation
import CommonCrypto

// MARK: - 酷狗音乐云盘（自己上传的歌）
//
// 云盘不是文件树，是「我上传过的歌曲列表」，接口跟普通曲库完全两套：
// · 列表：POST mcloudservice.kugou.com/v1/get_list
//   body 是 AES 密文的原始字节（不是 base64 串），
//   query 里的 p 是 RSA(PKCS1) 加密的 {aes, uid, token}，
//   key 是 md5(appid + 盐 + clientver + clienttime)。
// · 取链：GET gateway /bsstrackercdngz/v2/query_musicclound_url，
//   key = md5("musicclound" + hash + pid + 盐)，还要列表里带回来的
//   album_audio_id / audio_id。
//
// 列表双族：标准族（1005 / 20489）和概念族（3116 / 11440）各试一次，
// 哪个成功记住哪个，下次先打那族，省一半请求。
//
// 这里只做「读」：列表 + 单首取链。写入（上传、删除）一律不碰。

struct KugouCloudSong: Identifiable, Hashable {
    /// 用 hash 当 id，稳定且不会跟曲库 id 撞
    var id: String { fileHash }
    let fileHash: String
    /// 云盘里的文件名，通常带扩展名（图南要的就是原样显示）
    let name: String
    let artists: String
    let album: String
    let coverURL: URL?
    let duration: TimeInterval
    let albumAudioId: Int
    let audioId: Int
    let size: Int64
    let isLossless: Bool

    /// 歌名：去掉结尾的 .mp3 / .flac 这类扩展名，但保留原文件名做搜索
    var title: String {
        let ext = (name as NSString).pathExtension.lowercased()
        let known = ["mp3", "flac", "m4a", "aac", "wav", "ogg", "ape", "wma"]
        guard known.contains(ext), name.count > ext.count + 1 else { return name }
        return String(name.dropLast(ext.count + 1))
    }

    var durationText: String {
        guard duration > 0 else { return "" }
        let total = Int(duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var sizeText: String {
        guard size > 0 else { return "" }
        let mb = Double(size) / 1_048_576
        return String(format: "%.1f MB", mb)
    }

    /// 播给播放器用：云盘歌借酷狗这条来源，另带云盘标记
    func asSong() -> Song {
        Song(
            id: albumAudioId != 0 ? albumAudioId : Self.numericID(from: fileHash),
            name: title,
            artists: artists,
            album: album,
            coverURL: coverURL,
            duration: duration,
            source: .kugou,
            kugouHash: fileHash,
            kugouAlbumAudioId: albumAudioId != 0 ? String(albumAudioId) : nil,
            kugouCloudAudioId: audioId != 0 ? String(audioId) : nil
        )
    }

    private static func numericID(from hash: String) -> Int {
        Int(hash.prefix(8), radix: 16) ?? 0
    }
}

enum KugouCloudDiskError: LocalizedError {
    case notLoggedIn
    case deviceNotRegistered
    case upstream(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "先登录酷狗账号才能看云盘"
        case .deviceNotRegistered: return "酷狗设备号没注册，回账号页重新扫一次码"
        case .upstream(let text): return text
        }
    }
}

enum KugouCloudDiskService {
    private static let listBase = "https://mcloudservice.kugou.com"
    private static let gatewayBase = "https://gateway.kugou.com"
    private static let listPageSize = 50
    static let maxPageSize = 50

    /// 云盘取链用的固定盐
    private static let cloudKeySalt = "ebd1ac3134c880bda6a2194537843caa0162e2e7"
    /// 概念族签名盐（和主号 lite 族一样）
    private static let liteSalt = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
    private static let ua = "Android15-1070-11083-46-0-DiscoveryDRADprotocol-wifi"
    private static let publicKeyBase64 = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDECi0Np2UR87scwrvTr72L6oO01rBbbBPriSDFPxr3Z5syug0O24QyQO8bg27+0+4kBzTBTBOZ/WWU0WryL1JSXRTXLgFVxtzIY41Pe7lPOgsfTCn5kZcvKhYKJesKnnJDNr5/abvTGf+rHG3YRwsCHcQ08/q6ifSioBszvb3QiwIDAQAB"

    /// 记住上次成功的那一族，避免每页先打错族白等一次
    private static let familyKey = "beans.kugou.cloud.family"

    struct Family {
        let appid: String
        let clientver: String
        let salt: String
        let name: String
    }

    private static let standardFamily = Family(appid: "1005", clientver: "20489",
                                               salt: "OIlwieks28dk2k092lksi2UIkp", name: "标准")
    private static let liteFamily = Family(appid: "3116", clientver: "11440",
                                           salt: liteSalt, name: "概念")

    // MARK: - 账号凭据

    /// 一份能拿去请求云盘的登录态。主号和概念版属于同一套酷狗账号，
    /// 谁能过风控就用谁，不硬绑某一个。
    struct Credential {
        let label: String
        let userid: String
        let token: String
        let dfid: String
        let mid: String
        let cookie: String
        let families: [Family]
    }

    private static func credentials() -> [Credential] {
        var list: [Credential] = []
        // 概念版优先：它的 dfid 是扫码回包直接给的，比主号那套靠设备注册拿到的更靠谱
        let concept = KugouConceptAuth.shared
        if concept.isLoggedIn, !concept.token.isEmpty {
            // 概念版没存 mid 时借主号的，别让空 mid 直接被上游挡掉
            let mid = concept.mid.isEmpty ? KugouMusicAuth.shared.mid : concept.mid
            list.append(Credential(label: "概念版", userid: concept.userId, token: concept.token,
                                   dfid: concept.dfid, mid: mid, cookie: concept.cookieHeader,
                                   families: [liteFamily, standardFamily]))
        }
        let main = KugouMusicAuth.shared
        if main.isLoggedIn, !main.token.isEmpty {
            list.append(Credential(label: "主号", userid: main.userId, token: main.token,
                                   dfid: main.dfid, mid: main.mid, cookie: main.cookieHeader,
                                   families: [standardFamily, liteFamily]))
        }
        return list
    }

    /// dfid 是设备号，缺了酷狗会回 20017。真缺的时候退一步用 mid 顶，
    /// 有些账号能过；两个都试完才算失败。
    private static func dfidCandidates(for cred: Credential) -> [String] {
        let clean = cred.dfid.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean == "-" {
            return [clean.isEmpty ? "-" : clean, cred.mid]
        }
        return [clean]
    }

    // MARK: - 列表

    /// 拉一页云盘（每页最多 50，酷狗上限）。失败如实抛，不返回空数组装没歌。
    /// 账号 × 族 × dfid 依次试，把每种的 http/status/错误码都记下来，最后一次报出来。
    static func page(_ page: Int, pageSize: Int = listPageSize) async throws -> [KugouCloudSong] {
        let creds = credentials()
        guard !creds.isEmpty else { throw KugouCloudDiskError.notLoggedIn }

        var failures: [String] = []
        for cred in creds {
            for family in cred.families {
                for dfid in dfidCandidates(for: cred) {
                    do {
                        let rows = try await fetchPage(page, pageSize: pageSize, cred: cred, dfid: dfid, family: family)
                        UserDefaults.standard.set(family.name, forKey: familyKey)
                        return rows
                    } catch let error as KugouCloudDiskError {
                        failures.append("\(cred.label)/\(family.name)族/dfid\(dfid == "-" ? "缺" : "有")：\(error.errorDescription ?? "失败")")
                    } catch {
                        failures.append("\(cred.label)/\(family.name)族：\(error.localizedDescription)")
                    }
                }
            }
        }
        throw KugouCloudDiskError.upstream("云盘没读出来\n" + failures.prefix(4).joined(separator: "\n"))
    }

    private static func fetchPage(_ page: Int, pageSize: Int,
                                  cred: Credential, dfid: String, family: Family) async throws -> [KugouCloudSong] {
        let clienttime = Int(Date().timeIntervalSince1970)
        let payload: [String: Any] = [
            "page": max(1, page),
            "pagesize": min(max(pageSize, 1), maxPageSize),
            "getkmr": 1,
        ]
        guard let plain = try? JSONSerialization.data(withJSONObject: payload),
              let aesKey = KugouMusicAPI.randomLower(6),
              let cipher = KugouMusicAPI.aesCBCEncrypt(plain, password: aesKey),
              let pPlain = try? JSONSerialization.data(withJSONObject: [
                  "aes": aesKey,
                  "uid": Int(cred.userid) ?? 0,
                  "token": cred.token,
              ]),
              let rsa = KugouMusicAPI.rsaEncryptPKCS1(pPlain, publicKeyBase64: publicKeyBase64) else {
            throw KugouCloudDiskError.upstream("请求加密失败")
        }
        let p = rsa.map { String(format: "%02X", $0) }.joined()

        let params: [String: String] = [
            "appid": family.appid,
            "clientver": family.clientver,
            "clienttime": String(clienttime),
            "mid": cred.mid,
            "p": p,
            "key": (family.appid + family.salt + family.clientver + String(clienttime)).kgMD5Hex,
        ]
        var components = URLComponents(string: listBase + "/v1/get_list")
        components?.queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        guard let url = components?.url else { throw KugouCloudDiskError.upstream("地址拼装失败") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.httpBody = cipher
        applyHeaders(&request, cred: cred, dfid: dfid, clienttime: String(clienttime))

        let (data, response) = try await URLSession.shared.data(for: request)
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = decodeResponse(data, aesKey: aesKey)
        let status = json.flatMap { Self.int($0, "status") } ?? 0
        let code = json.flatMap { Self.int($0, "error_code", fallbackKeys: ["errcode"]) } ?? 0
        BeansLogger.shared.log(
            "酷狗云盘第 \(page) 页 \(cred.label)/\(family.name)族 http=\(http) status=\(status) err=\(code)",
            level: .debug
        )
        guard status == 1, let body = json else {
            throw KugouCloudDiskError.upstream("http=\(http) status=\(status) err=\(code)")
        }
        return parseSongs(from: body)
    }

    /// 一次拉到底（给「全部」和兜底索引用的），最多 maxPages 页，避免死循环
    static func allSongs(maxPages: Int = 40) async throws -> [KugouCloudSong] {
        var result: [KugouCloudSong] = []
        var seen = Set<String>()
        for pageIndex in 1...max(1, maxPages) {
            let rows = try await page(pageIndex)
            var added = 0
            for row in rows where !seen.contains(row.fileHash) {
                seen.insert(row.fileHash)
                result.append(row)
                added += 1
            }
            if rows.count < listPageSize || added == 0 { break }
        }
        return result
    }

    // MARK: - 取链

    static func streamURL(for song: KugouCloudSong) async -> URL? {
        await streamURL(hash: song.fileHash,
                        name: song.name,
                        albumAudioId: song.albumAudioId,
                        audioId: song.audioId)
    }

    static func streamURL(hash: String, name: String, albumAudioId: Int, audioId: Int) async -> URL? {
        guard !hash.isEmpty else { return nil }
        let creds = credentials()
        guard !creds.isEmpty else { return nil }
        for cred in creds {
            for dfid in dfidCandidates(for: cred) {
                if let url = await fetchStreamURL(hash: hash, name: name,
                                                  albumAudioId: albumAudioId, audioId: audioId,
                                                  cred: cred, dfid: dfid) {
                    return url
                }
            }
        }
        return nil
    }

    private static func fetchStreamURL(hash: String, name: String, albumAudioId: Int, audioId: Int,
                                       cred: Credential, dfid: String) async -> URL? {
        let lowerHash = hash.lowercased()
        let clienttime = String(Int(Date().timeIntervalSince1970))
        var params: [String: String] = [
            "dfid": dfid,
            "mid": cred.mid,
            "uuid": "-",
            "appid": liteFamily.appid,
            "clientver": liteFamily.clientver,
            "clienttime": clienttime,
            "token": cred.token,
            "userid": cred.userid,
            "hash": lowerHash,
            "ssa_flag": "is_fromtrack",
            "version": "20102",
            "ssl": "0",
            "album_audio_id": String(albumAudioId),
            "pid": "20026",
            "audio_id": String(audioId),
            "kv_id": "2",
            "key": ("musicclound" + lowerHash + "20026" + cloudKeySalt).kgMD5Hex,
            "bucket": "musicclound",
            "name": name,
            "with_res_tag": "0",
        ]
        // 云盘接口和普通网关同一套签名（lite 盐 + 排序串，GET 没有 body）
        let sorted = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        params["signature"] = (liteSalt + sorted + liteSalt).kgMD5Hex

        var components = URLComponents(string: gatewayBase + "/bsstrackercdngz/v2/query_musicclound_url")
        components?.queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        applyHeaders(&request, cred: cred, dfid: dfid, clienttime: clienttime)

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            BeansLogger.shared.log("酷狗云盘取链失败：请求没通 \(cred.label) \(songLabel(name))", level: .debug)
            return nil
        }
        let status = Self.int(json, "status") ?? 0
        let code = Self.int(json, "error_code", fallbackKeys: ["errcode"]) ?? 0
        let payload = (json["data"] as? [String: Any]) ?? json
        let raw = Self.string(payload, keys: ["url", "play_url", "playurl", "src"])
        BeansLogger.shared.log(
            "酷狗云盘取链 \(cred.label) \(songLabel(name)) status=\(status) err=\(code) 地址=\(raw.isEmpty ? "无" : "有")",
            level: .debug
        )
        guard !raw.isEmpty else { return nil }
        let cleaned = raw.replacingOccurrences(of: "\\/", with: "/")
        return URL(string: cleaned)
    }

    // MARK: - 请求头 / 解析

    private static func applyHeaders(_ request: inout URLRequest, cred: Credential, dfid: String, clienttime: String) {
        let headers: [String: String] = [
            "dfid": dfid,
            "clienttime": clienttime,
            "mid": cred.mid,
            "kg-rc": "1",
            "kg-thash": "5d816a0",
            "kg-rec": "1",
            "kg-rf": "B9EDA08A64250DEFFBCADDEE00F8F25F",
            "User-Agent": ua,
        ]
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        if !cred.cookie.isEmpty {
            request.setValue(cred.cookie, forHTTPHeaderField: "Cookie")
        }
    }

    private static func decodeResponse(_ data: Data, aesKey: String) -> [String: Any]? {
        if let decrypted = KugouMusicAPI.aesCBCDecrypt(data, password: aesKey),
           let json = try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any] {
            return json
        }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// 酷狗列表的字段名各接口不统一，这里按常见几个名字挨个试
    private static func parseSongs(from json: [String: Any]) -> [KugouCloudSong] {
        guard let rows = biggestSongArray(in: json) else { return [] }
        return rows.compactMap { row -> KugouCloudSong? in
            let hash = string(row, keys: ["hash", "file_hash", "filehash", "FileHash"])
            guard !hash.isEmpty else { return nil }
            let fileName = string(row, keys: ["filename", "file_name", "name", "songname", "song_name"])
            let title = string(row, keys: ["songname", "song_name", "title", "ori_song_name"])
            let displayName = !fileName.isEmpty ? fileName : title
            guard !displayName.isEmpty || !hash.isEmpty else { return nil }

            let singer = string(row, keys: ["singername", "singer_name", "author_name", "singer", "artist"])
            let album = string(row, keys: ["album_name", "albumname", "remark", "album"])
            let durationMs = double(row, keys: ["timelen", "duration", "time_length", "timelength"])
            let seconds = durationMs > 1000 ? durationMs / 1000 : durationMs
            let albumAudioId = int(row, "album_audio_id", fallbackKeys: ["albumAudioId"])
                ?? nestedInt(row, "audio_info", key: "album_audio_id")
            let audioId = int(row, "audio_id", fallbackKeys: ["audioId", "audioID"])
                ?? nestedInt(row, "audio_info", key: "audio_id")
            let size = Int64(double(row, keys: ["filesize", "file_size", "size", "fileSize"]))
            let cover = string(row, keys: ["cover", "album_scover", "img", "sizable_cover", "cover_url"])
            let ext = (displayName as NSString).pathExtension.lowercased()
            let lossless = double(row, keys: ["bitrate"]) >= 900 || ["flac", "ape", "wav"].contains(ext)

            return KugouCloudSong(
                fileHash: hash,
                name: displayName,
                artists: singer.isEmpty ? "未知歌手" : singer,
                album: album,
                coverURL: cover.isEmpty ? nil : URL(string: cover.replacingOccurrences(of: "\\/", with: "/")),
                duration: seconds,
                albumAudioId: albumAudioId ?? 0,
                audioId: audioId ?? 0,
                size: size,
                isLossless: lossless
            )
        }
    }

    /// 递归找"最像歌曲列表"的数组：元素是字典且带 hash 字段
    private static func biggestSongArray(in json: [String: Any]) -> [[String: Any]]? {
        var best: [[String: Any]] = []
        func walk(_ value: Any) {
            if let array = value as? [[String: Any]] {
                let hits = array.prefix(3).filter { row in
                    ["hash", "file_hash", "filehash"].contains { key in
                        if let text = row[key] as? String, !text.isEmpty { return true }
                        return row[key] != nil
                    }
                }.count
                if hits > 0, array.count > best.count { best = array }
                array.forEach { walk($0) }
            } else if let dict = value as? [String: Any] {
                dict.values.forEach { walk($0) }
            } else if let array = value as? [Any] {
                array.forEach { walk($0) }
            }
        }
        walk(json)
        return best.isEmpty ? nil : best
    }

    private static func songLabel(_ name: String) -> String {
        name.isEmpty ? "（无文件名）" : name
    }

    private static func string(_ json: [String: Any], keys: [String]) -> String {
        for key in keys {
            if let text = json[key] as? String, !text.isEmpty { return text }
            if let number = json[key] as? NSNumber { return number.stringValue }
        }
        return ""
    }

    private static func double(_ json: [String: Any], keys: [String]) -> Double {
        for key in keys {
            if let value = json[key] as? Double { return value }
            if let value = json[key] as? Int { return Double(value) }
            if let value = json[key] as? NSNumber { return value.doubleValue }
            if let text = json[key] as? String, let value = Double(text) { return value }
        }
        return 0
    }

    private static func int(_ json: [String: Any], _ key: String, fallbackKeys: [String] = []) -> Int? {
        for name in [key] + fallbackKeys {
            if let value = json[name] as? Int { return value }
            if let value = json[name] as? NSNumber { return value.intValue }
            if let text = json[name] as? String, let value = Int(text) { return value }
        }
        return nil
    }

    private static func nestedInt(_ row: [String: Any], _ key: String, key nestedKey: String) -> Int? {
        guard let nested = row[key] as? [String: Any] else { return nil }
        return int(nested, nestedKey)
    }
}
