import Foundation

/// 把网盘里的音频当成一路音源用：
/// 官方、第三方都拿不到地址时，来这儿找同名同歌手的那首兜底。
enum NetdiskAudioMatcher {
    /// 在本机网盘索引里挑最像的一首
    @MainActor
    static func find(song: Song) -> NetdiskFile? {
        let songKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(song.name))
        guard songKey.count >= 2 else { return nil }
        let artistKey = BiliMVMatcher.normalize(BiliMVMatcher.primaryArtist(song.artists))

        var best: (score: Int, file: NetdiskFile)?
        for file in NetdiskSearchIndex.shared.all() where file.isAudio {
            let name = NetdiskNaming.displayName(file.name)
            let titleKey = BiliMVMatcher.normalize(BiliMVMatcher.stripBrackets(name))
            guard !titleKey.isEmpty else { continue }
            guard titleKey == songKey || titleKey.contains(songKey) || songKey.contains(titleKey) else { continue }
            var score = 60
            if titleKey == songKey { score += 20 }
            if !artistKey.isEmpty, titleKey.contains(artistKey) { score += 20 }
            if score > (best?.score ?? 0) { best = (score, file) }
        }
        guard let best else { return nil }
        BeansLogger.shared.log("网盘音源：\(song.name) 命中 \(best.file.name)（\(best.score) 分）", level: .info)
        return best.file
    }

    /// 取这条的播放地址 + 需要的 cookie
    @MainActor
    static func playableURL(for file: NetdiskFile) async -> (url: URL, cookie: String?)? {
        // 重启后内存里的归属表是空的，先从本地扫过的记录把这条补回去，
        // 不然索引里明明有歌，取地址却永远失败
        if !WeiyunClient.shared.has(file.id) {
            restoreRegistryEntry(for: file)
        }
        guard WeiyunClient.shared.has(file.id) else {
            BeansLogger.shared.log("网盘音源：\(file.name) 没有归属记录，先不试", level: .warn)
            return nil
        }
        do {
            let result = try await WeiyunClient.shared.playURL(for: file.id)
            NetdiskPlaybackCache.shared.store(result.0, cookie: result.1, for: file.id)
            return (result.0, result.1)
        } catch {
            BeansLogger.shared.log("网盘音源取址失败：\(error.localizedDescription)", level: .warn)
            return nil
        }
    }

    /// 从本地缓存的反向查找：这条文件属于哪条分享、在哪个文件夹下面
    @MainActor
    private static func restoreRegistryEntry(for file: NetdiskFile) {
        for share in WeiyunShareStore.shared.shares {
            guard let hit = WeiyunShareStore.shared.cachedFiles(share.key).first(where: { $0.id == file.id }) else { continue }
            guard !hit.pdirKey.isEmpty else { continue }
            WeiyunClient.shared.remember(fileID: hit.id, pdirKey: hit.pdirKey, shareKey: hit.shareKey ?? share.key)
            return
        }
    }
}
