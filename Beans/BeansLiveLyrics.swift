import Foundation

/// 把「正在唱的这句」送到锁屏实时活动。
///
/// 只在整句切换时更新一次：ActivityKit 的更新是有预算的，
/// 跟着播放进度每 0.2 秒刷一次，系统很快就不再买账，歌词反而卡住。
final class BeansLiveLyrics {
    static let shared = BeansLiveLyrics()

    private var song: Song?
    private var lines: [LyricLine] = []
    /// 已经推上去的那一句的行号；-2 = 还没算过，-1 = 还没到第一句
    private var pushedIndex: Int = -2
    private var lastPushUptime: TimeInterval = 0
    private var loadTask: Task<Void, Never>?

    /// 最后推上去的那两句。别的入口（例如播放/暂停时刷新系统播放信息）
    /// 要重新下发实时活动时带在这里，否则会把歌词冲成空串。
    private(set) var currentLyric: String = ""
    private(set) var currentNextLyric: String = ""

    private init() {}

    /// 播放进度每前进一次就调用一次（主线程）。
    func sync(song: Song?, isPlaying: Bool, progress: Double) {
        // 启动时会把上次的队列和进度恢复出来，人可以没点播放。
        // 这种状态下别去建实时活动，否则一开机锁屏就多出一张卡。
        guard isPlaying || pushedIndex != -2 else { return }

        guard let song else {
            guard pushedIndex != -2 else { return }
            pushedIndex = -2
            lines = []
            self.song = nil
            _ = push(lyric: "", next: "", isPlaying: false, force: true)
            return
        }

        // 切歌：先把旧歌词清掉，再按新歌重新取
        if song.identityKey != self.song?.identityKey {
            self.song = song
            lines = []
            pushedIndex = -2
            currentLyric = ""
            currentNextLyric = ""
            loadTask?.cancel()
            let key = song.identityKey
            loadTask = Task { @MainActor [weak self] in
                let parsed = await Self.load(song: song)
                guard !Task.isCancelled else { return }
                guard let self, self.song?.identityKey == key else { return }
                self.lines = parsed
                self.pushedIndex = -2
                self.evaluate(progress: progress, isPlaying: isPlaying)
            }
            return
        }

        evaluate(progress: progress, isPlaying: isPlaying)
    }

    // MARK: - 内部

    private func evaluate(progress: Double, isPlaying: Bool) {
        guard !lines.isEmpty else {
            guard pushedIndex != -1 else { return }
            if push(lyric: "", next: "", isPlaying: isPlaying, force: false) {
                pushedIndex = -1
            }
            return
        }

        let offset = LyricOffsetStore.offset(for: song)
        let target = LyricTiming.effectiveProgress(progress, userOffset: offset)
        let index = lineIndex(at: target)
        guard index != pushedIndex else { return }

        let lyric = index >= 0 ? lines[index].text : ""
        let next = lines.indices.contains(index + 1) ? lines[index + 1].text : ""
        // 前奏那段（还没到第一句）要立刻刷，否则会一直停在上一首的最后一句
        if push(lyric: lyric, next: next, isPlaying: isPlaying, force: index < 0) {
            pushedIndex = index
        }
    }

    private func lineIndex(at time: Double) -> Int {
        var low = 0
        var high = lines.count - 1
        var answer = -1
        while low <= high {
            let middle = (low + high) / 2
            if lines[middle].time <= time {
                answer = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return answer
    }

    /// 推一次实时活动；被节流挡下就返回 false，让调用方下次再试，别把这一句算成已推送。
    @discardableResult
    private func push(lyric: String, next: String, isPlaying: Bool, force: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastPushUptime >= 0.4 else { return false }
        lastPushUptime = now
        currentLyric = lyric
        currentNextLyric = next
        let song = self.song
        Task { @MainActor in
            BeansNowPlayingLiveActivity.shared.update(
                song: song,
                isPlaying: isPlaying,
                lyric: lyric,
                nextLyric: next
            )
        }
        return true
    }

    /// 和迷你播放条用的是同一套取词路径：本地缓存 → 各平台歌词接口。
    private static func load(song: Song) async -> [LyricLine] {
        if song.localFilePath != nil,
           let cached = LocalSongMetaStore.shared.cachedLyric(for: song),
           !cached.isEmpty {
            return cached
        }
        var raw: String?
        if song.source == .kugou, let hash = song.kugouHash {
            raw = await KugouMusicAPI.shared.lyric(hash: hash, duration: song.duration)
        } else if song.source == .qq, let mid = song.qqMid {
            raw = try? await QQMusicAPI.shared.lyric(songmid: mid)
        } else if song.source == .netease {
            raw = try? await NetEaseAPI.shared.lyric(id: song.id)
        }
        guard let raw, !raw.isEmpty else { return [] }
        return LyricParser.parse(raw)
    }
}