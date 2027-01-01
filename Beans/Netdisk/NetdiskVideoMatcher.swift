import Foundation

/// 网盘来源：在你自己网盘的视频里找同一首。
/// 本机就有索引，不用联网，命中就直接给结果。
enum NetdiskVideoMatcher {
    @MainActor
    static func find(song: Song) -> BiliMV? {
        let songKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(song.name))
        guard songKey.count >= 2 else { return nil }
        let artistKey = BiliMVMatcher.normalize(BiliMVMatcher.primaryArtist(song.artists))

        var best: (score: Int, file: NetdiskFile)?

        for file in NetdiskSearchIndex.shared.all() where file.isVideo {
            let name = NetdiskNaming.displayName(file.name)
            let titleKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(name))
            guard !titleKey.isEmpty else { continue }
            guard titleKey == songKey || titleKey.contains(songKey) || songKey.contains(titleKey) else { continue }
            // 网盘里自己存的多半就是本人唱的，名字里带歌手再加分，不带也不排除
            var score = 90
            if !artistKey.isEmpty, titleKey.contains(artistKey) { score += 10 }
            if titleKey == songKey { score += 5 }
            if score > (best?.score ?? 0) { best = (score, file) }
        }

        guard let best else { return nil }
        return BiliMV(
            bvid: "",
            title: NetdiskNaming.displayName(best.file.name),
            author: song.artists,
            cover: nil,
            durationSeconds: 0,
            playCount: 0,
            score: best.score,
            platform: "netdisk",
            netdiskFileId: best.file.id
        )
    }

    /// MV 搜索用：按关键词在网盘视频里找，纯本地、不用联网
    @MainActor
    static func search(keyword: String, limit: Int = 200) -> [BiliMV] {
        let key = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(keyword))
        guard !key.isEmpty else { return [] }
        var hits: [BiliMV] = []
        for file in NetdiskSearchIndex.shared.all() where file.isVideo {
            let name = NetdiskNaming.displayName(file.name)
            let norm = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(name))
            guard !norm.isEmpty, norm.contains(key) else { continue }
            hits.append(
                BiliMV(
                    bvid: "",
                    title: name,
                    author: "我的网盘",
                    cover: nil,
                    durationSeconds: 0,
                    playCount: 0,
                    score: 100,
                    platform: "netdisk",
                    netdiskFileId: file.id
                )
            )
            if hits.count >= limit { break }
        }
        return hits
    }
}
