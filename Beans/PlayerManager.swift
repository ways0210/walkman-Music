import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import UIKit

enum PlayMode: String, CaseIterable, Identifiable {
    case sequential
    case repeatAll
    case repeatOne
    case shuffle

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .sequential: return "arrow.right"
        case .repeatAll: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    var title: String {
        switch self {
        case .sequential: return "顺序播放"
        case .repeatAll: return "列表循环"
        case .repeatOne: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }
}

/// 播放器编辑页显示时暂停底层播放器的高频渲染，音频引擎和实时预览继续运行。
final class PlaybackRenderGate {
    static let shared = PlaybackRenderGate()

    private var suppressionDepth = 0

    private init() {}

    var isSuppressed: Bool {
        suppressionDepth > 0
    }

    func beginSuppression() {
        suppressionDepth += 1
    }

    func endSuppression() {
        suppressionDepth = max(0, suppressionDepth - 1)
    }
}

final class PlaybackClock: ObservableObject {
    @Published private(set) var progress: Double = 0
    @Published private(set) var duration: Double = 0

    func update(progress: Double? = nil, duration: Double? = nil) {
        let apply = {
            if let progress, abs(progress - self.progress) > 0.01 {
                self.progress = progress
            }
            if let duration, abs(duration - self.duration) > 0.01 {
                self.duration = duration
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }
}

final class PlayerManager: NSObject, ObservableObject {
    @Published var queue: [Song] = []
    @Published var currentIndex = 0
    @Published var isPlaying = false
    @Published var isBuffering = false
    @Published var loadFailed = false
    /// 切歌代次：防止旧歌的 URL 解析任务覆盖新歌（快速切歌时）
    private var loadGeneration = 0
    private var webDAVLoadTask: Task<Void, Never>?
    private var webDAVAudioLease: WebDAVAudioLease?
    let clock = PlaybackClock()
    var progress: Double = 0 {
        didSet {
            clock.update(progress: progress)
            // 锁屏实时活动的歌词只在整句切换时才真的发出去，这里每 0.2 秒调一次只是算行号
            if Thread.isMainThread {
                BeansLiveLyrics.shared.sync(song: currentSong, isPlaying: isPlaying, progress: progress)
            }
        }
    }
    var duration: Double = 0 {
        didSet { clock.update(duration: duration) }
    }
    @Published var playMode: PlayMode = .sequential {
        didSet {
            guard oldValue != playMode else { return }
            defaults.set(playMode.rawValue, forKey: playModeKey)
        }
    }
    @Published var rate: Double = 1.0
    /// Beans 自身的播放音量，不改变系统音量，方便和其他音频应用混合播放。
    @Published var softwareVolume: Double = 1.0 {
        didSet {
            let clamped = min(max(softwareVolume, 0), 1)
            if softwareVolume != clamped {
                softwareVolume = clamped
                return
            }
            defaults.set(clamped, forKey: softwareVolumeKey)
            cancelFade()
            player?.volume = Float(clamped)
        }
    }
    /// 淡入淡出：切歌 / 播放 / 暂停时音量渐变，避免突然一声很响
    @Published var fadeEnabled: Bool = false {
        didSet {
            defaults.set(fadeEnabled, forKey: fadeEnabledKey)
            if !fadeEnabled {
                cancelFade()
                player?.volume = Float(softwareVolume)
            }
        }
    }
    /// 渐变时长（毫秒）：300 / 500 / 1000 / 2000
    @Published var fadeDurationMs: Int = 1000 {
        didSet {
            let clamped = min(max(fadeDurationMs, 100), 4000)
            if fadeDurationMs != clamped {
                fadeDurationMs = clamped
                return
            }
            defaults.set(clamped, forKey: fadeDurationKey)
        }
    }
    @Published var sleepTimerEndsAt: Date?
    @Published var sleepTimerRemaining: Int = 0
    /// 播放当前歌曲自然结束后停止，不受当前播放模式影响。
    @Published var stopAfterCurrentSong = false
    @Published var history: [Song] = []
    @Published var playCounts: [String: Int] = [:]
    /// 仅在 AVPlayer 实际输出音频时累积，不包含暂停、缓冲和拖动进度的跳变。
    @Published private(set) var listeningDuration: TimeInterval = 0
    /// 每次用户主动拖动进度或点击歌词都会递增，歌词视图据此立即重新定位。
    @Published private(set) var seekRevision = 0
    /// 歌词统一使用的播放游标，和播放器时间观察器使用同一个时间源。
    /// 高频游标不再触发整个播放器模型发布，由 PlaybackClock 驱动进度条与歌词局部刷新。
    private(set) var lyricProgress: Double = 0

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var timeControlStatusObserver: NSKeyValueObservation?
    private var equalizerSettingsObserver: NSObjectProtocol?
    private var backendBlockObserver: NSObjectProtocol?
    private var customCoverObserver: NSObjectProtocol?
    private var listeningStatsObserver: NSObjectProtocol?
    private var playbackConfirmed = false
    /// 「拿到的是几十秒试听片段」的重试计数，每首歌重置
    private var previewRetryKey = ""
    private var previewRetryCount = 0
    /// 连着几首播不了就停手，别一路自动跳到队列末尾
    private var consecutivePlaybackFailures = 0
    private let maxConsecutivePlaybackFailures = 3
    private var pendingThirdPartyVIPNotice: ThirdPartyVIPNotice?
    /// 网盘音源的 cookie（微云直链必须带），只给紧接着的那次 setupPlayer 用
    private var pendingNetdiskCookie: String?
    private var sessionConfigured = false
    private var systemPlaybackPrepared = false
    private var routeObserverInstalled = false
    private var interruptionObserverInstalled = false
    private var secondaryAudioHintObserverInstalled = false
    private var mediaServicesObserverInstalled = false
    private var applicationAudioObserverInstalled = false
    private var applicationIsInBackground = false
    private var remoteCommandsInstalled = false
    private var playOrder: [Int] = []
    private var orderPosition = 0
    private var sleepTimer: Timer?
    private var lastCountedSongID: String?
    private var wasPlayingBeforeInterruption = false
    private var interruptionInProgress = false
    private var interruptionResumeWorkItem: DispatchWorkItem?
    private var audioRecoveryWorkItem: DispatchWorkItem?
    private var audioSessionWatchdogTimer: Timer?
    private var shouldResumeAfterAudioLoss = false
    private var audioLossInProgress = false
    private var lastNowPlayingRefreshUptime = 0.0
    private var lastPublishedProgress: Double = -1
    private var lastPersistedProgress: Double = -1
    private var lastListeningProgress: Double?
    private var lastListeningSongKey: String?
    private var pendingListeningDuration: TimeInterval = 0
    /// 听歌排行：这一轮连续播放攒了多少秒，攒够 60 秒记一次
    private var playRankSegmentSeconds: TimeInterval = 0
    private var playRankSegmentKey: String?
    private var playRankCountedThisRound = false
    /// 听歌排行：歌名+歌手归一化后 -> 次数（不分平台，本地和网络合并算一首）
    @Published private(set) var playRank: [String: PlayRankEntry] = [:]
    /// 单调时钟记录当前实际播放片段，不依赖歌曲进度，避免拖动/切歌放大统计。
    private var listeningSegmentStartedUptime: TimeInterval?
    private var lastListeningPublishUptime = 0.0
    /// Encode and persist playback snapshots away from the main thread.
    private let playbackPersistenceQueue = DispatchQueue(
        label: "Beans.PlayerManager.playback-persistence",
        qos: .utility
    )
    private var lastNowPlayingArtworkKey: String?
    private var nowPlayingSongKey: String?
    private var nowPlayingInfo: [String: Any] = [:]
    private lazy var lockScreenArtwork: BeansLockScreenArtwork = {
        let artwork = BeansLockScreenArtwork()
        artwork.onReady = { [weak self] in self?.updateNowPlaying() }
        return artwork
    }()
    /// 酷狗高音质地址在部分账号/系统上会返回但无法由 AVPlayer 打开；每首歌只自动降级一次。
    private var kugouStandardFallbackSongKey: String?
    /// 第三方地址偶发过期或节点不可用时，按失败域名重试，避免同一节点反复进入播放器。
    private var thirdPartyRetryExcludedHostsBySong: [String: Set<String>] = [:]
    /// 当前这趟播放用的地址域名，判断「匹配到错版本」时用来排除它
    private var currentPlaybackHost: String?
    /// 当前这趟播放用的第三方音源 id，给错版本时记它一笔
    private var activeSourceID: String?
    /// 每次装载只做一次时长比对，避免反复换源
    private var didCheckWrongMatch = false
    /// 播放器真正读到的音频时长（列表里的时长只是元数据，不能拿来比）
    private var actualItemDuration: Double = 0
    /// 记录已经交给 AVPlayer 的第三方音质，失败后选择下一个更低档位。
    private var attemptedThirdPartyQualitiesBySong: [String: Set<String>] = [:]
    @Published private(set) var activeThirdPartyQuality: ThirdPartyAudioQuality?
    /// 用户主动点歌（任意列表）时自增，根视图收到后打开播放页；
    /// 自动恢复、自动下一首不走这里，所以不会莫名弹出播放界面。
    @Published private(set) var playerPresentationRequest = 0

    func requestPlayerPresentation() {
        playerPresentationRequest &+= 1
    }

    /// 播放页胶囊显示的音质文案；官方直连时显示"标准"。
    var currentQualityLabel: String {
        // 本地歌曲是按文件实际码率显示的：这里要是跟着「下载设置」写 320k，
        // 实际只有 128k 的文件就会显示成 320k，看着像音质被偷偷降了。
        if let path = currentSong?.localFilePath, !path.isEmpty,
           let item = LocalSongStore.shared.item(forFilePath: path) {
            return LocalSongStore.shared.quality(of: item).displayName
        }
        if let actual = activeThirdPartyQuality { return actual.displayName }
        // 官方地址在播、或者还没解析完的时候，不能一律写「标准」，
        // 否则用户选了无损也一直显示标准，看着像设置没生效。
        if PlaybackSourcePreference.effective == .official {
            return NetworkAudioQuality.officialPreferred.displayName
        }
        return NetworkAudioQuality.thirdPartyPreferred.displayName
    }
    /// 记录 QQ 官方 vkey 已经尝试过的 BR，官方地址实际打不开时继续换档位。
    private var attemptedQQOfficialBRsBySong: [String: Set<String>] = [:]
    private var activeQQOfficialBR: String?
    /// KVO 与 AVPlayerItemFailedToPlayToEndTime 可能同时报告同一次失败。
    private var playbackRecoveryInFlightSongKey: String?
    /// 同一首歌的多个 AVFoundation 失败回调只允许弹一次提示并自动切歌一次。
    private var finalizedFailureSongKey: String?
    /// 播放失败后安排到下一个主线程周期切歌，避免 AVFoundation 回调中同步重入。
    private var failureAutoSkipWorkItem: DispatchWorkItem?
    /// QQ 官方地址返回成功但实际不可播放时，只切换到第三方一次，避免官方/第三方之间循环。
    private var qqThirdPartyFallbackSongKey: String?
    /// 官方地址卡住不出声时，同一首歌只自动换第三方一次。
    private var officialThirdPartyFallbackSongKey: String?
    private var playbackConfirmationWorkItem: DispatchWorkItem?
    private var playbackStallWorkItem: DispatchWorkItem?
    /// 提前解析下一首第三方地址，切歌时直接命中 UnblockService 的短缓存。
    private var thirdPartyPrefetchTask: Task<Void, Never>?
    private static let nowPlayingArtworkCache = NSCache<NSURL, UIImage>()

    private let historyKey = "beans.history"
    private let countsKey = "beans.playcounts"
    private let playbackStateKey = "beans.player.playbackState.v1"
    private let audioMixKey = "beans.audio.mixothers.v1"
    private let nowPlayingEnabledKey = "beans.nowPlaying.enabled.v1"
    private let playModeKey = "beans.player.playMode"
    private let softwareVolumeKey = "beans.player.softwareVolume.v1"
    private let fadeEnabledKey = "beans.player.fadeEnabled"
    private let fadeDurationKey = "beans.player.fadeDurationMs"
    private let autoSkipOnFailureKey = "beans.playback.autoSkipOnFailure"
    static let autoCrossPlatformFallbackKey = "beans.playback.autoCrossPlatformFallback"
    static let playbackSourcePreferenceKey = PlaybackSourcePreference.storageKey
    /// 「严格第三方」：不听官方拉下来的本地缓存，每次都重新去第三方找源（会更慢）
    static let strictThirdPartyCacheKey = "beans.playback.strictThirdPartyCache"
    /// 播放第三方地址时统一带的请求头（和下载器保持一致，避免被 CDN 拦）
    static let streamingRequestHeaders: [String: String] = [
        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
        "Accept": "*/*",
        "Accept-Language": "zh-CN,zh;q=0.9"
    ]
    /// 下载完成、播放缓存刚补好的通知（object 是歌曲 identityKey）
    static let playbackCacheImportedNote = Notification.Name("beans.playbackCacheImported")
    static let listeningDurationKey = "beans.playback.listeningDuration.v1"
    private static let listeningPlayCountOffsetKey = "beans.playback.listeningPlayCountOffset.v1"
    private let autoResumeLastPlaybackKey = "beans.playback.autoResumeLast"
    private let thirdPartyVIPNoticeKey = "beans.showThirdPartyVIPNotice"
    private let defaults = UserDefaults.standard
    private var didAttemptAutoResume = false
    /// 当前故障恢复链已尝试的平台，避免不同平台间反复切换同一首歌曲。
    private var crossPlatformFallbackOriginKey: String?
    private var crossPlatformFallbackTriedSources = Set<String>()
    private var crossPlatformFallbackInFlightSongKey: String?

    static var storedListeningDuration: TimeInterval {
        max(0, UserDefaults.standard.double(forKey: listeningDurationKey))
    }

    static var storedPlayCount: Int {
        storedLocalPlayCount + max(0, UserDefaults.standard.integer(forKey: listeningPlayCountOffsetKey))
    }

    private static var storedLocalPlayCount: Int {
        guard let data = UserDefaults.standard.data(forKey: "beans.playcounts"),
              let counts = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return 0
        }
        return counts.values.reduce(0, +)
    }

    static func mergeServerListeningStats(seconds: Int?, playCount: Int?) {
        let defaults = UserDefaults.standard
        if let seconds, seconds > Int(storedListeningDuration.rounded(.down)) {
            defaults.set(Double(seconds), forKey: listeningDurationKey)
        }
        if let playCount, playCount > storedPlayCount {
            let increase = playCount - storedPlayCount
            let offset = max(0, defaults.integer(forKey: listeningPlayCountOffsetKey))
            defaults.set(offset + increase, forKey: listeningPlayCountOffsetKey)
        }
    }

    var totalPlayCount: Int {
        playCounts.values.reduce(0, +)
            + max(0, defaults.integer(forKey: Self.listeningPlayCountOffsetKey))
    }

    var formattedListeningDuration: String {
        Self.formatListeningDuration(listeningDuration)
    }

    static func formatListeningDuration(_ duration: TimeInterval) -> String {
        let totalMinutes = max(0, Int(duration / 60))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "\(days) 天 \(hours) 小时 \(minutes) 分钟" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分钟" }
        return "\(minutes) 分钟"
    }

    /// 只要存在启用的自定义音源，就允许官方地址失败后进行兜底解析。
    private var externalSourcesEnabled: Bool {
        UnblockSourceStore.shared.sources.contains(where: \.enabled)
    }

    /// 一次官方解析的结果
    private struct OfficialResolution {
        var url: String?
        var third: UnblockService.Resolved?
        var br: String?
        var attemptedBRs: [String] = []
    }

    private final class OfficialResolutionBox: @unchecked Sendable {
        var value: OfficialResolution?
        var finished = false
    }

    /// 官方地址解析（不含第三方选择逻辑）
    private func resolveOfficial(
        song: Song,
        quality: BeansAudioQuality,
        thirdPartyQuality: ThirdPartyAudioQuality,
        enableUnblock: Bool,
        strict: Bool
    ) async -> OfficialResolution {
        var result = OfficialResolution()
        if song.source == .kugou {
            result.url = try? await KugouMusicAPI.shared.songURL(song: song, quality: quality)
            if result.url == nil {
                result.third = await kugouFallback(
                    song: song,
                    thirdPartyQuality: thirdPartyQuality,
                    enableUnblock: enableUnblock
                )
            }
        } else if song.source == .qq, let mid = song.qqMid {
            let officialResult = try? await QQMusicAPI.shared.songURLResult(
                songmid: mid,
                mediaMid: song.qqMediaMid,
                quality: quality
            )
            result.url = officialResult?.url
            result.br = officialResult?.br
            result.attemptedBRs = officialResult?.attemptedBRs ?? []
            if result.url == nil {
                let pair = await qqFallback(
                    song: song,
                    quality: quality,
                    thirdPartyQuality: thirdPartyQuality,
                    enableUnblock: enableUnblock,
                    strict: strict
                )
                result.url = pair.0
                result.third = pair.1
            }
        } else if song.source == .netease {
            let pair = await neteaseResolve(
                song: song,
                quality: quality,
                thirdPartyQuality: thirdPartyQuality,
                enableUnblock: enableUnblock,
                strict: strict
            )
            result.url = pair.0
            result.third = pair.1
        } else if song.source == .kuwo {
            // 酷我官方直链：拿到就不走第三方了，声音也是完整的（不再带试听口播）
            result.url = await KuwoMusicAPI.shared.songURL(
                rid: song.id,
                quality: quality,
                expectedDuration: song.duration
            )
            if result.url == nil {
                result.third = await resolveThirdParty(
                    song: song,
                    quality: thirdPartyQuality,
                    strict: strict
                )
            }
        } else if song.source == .qishui {
            if enableUnblock {
                result.third = await resolveThirdParty(
                    song: song,
                    quality: thirdPartyQuality,
                    strict: strict
                )
            }
        } else {
            result.third = await resolveThirdParty(
                song: song,
                quality: thirdPartyQuality,
                strict: strict
            )
        }
        return result
    }

    /// 自动模式给官方地址一个限时：超时没结果就当官方不可用，交给第三方
    private func resolveOfficialWithTimeout(
        song: Song,
        quality: BeansAudioQuality,
        thirdPartyQuality: ThirdPartyAudioQuality,
        enableUnblock: Bool,
        strict: Bool,
        timeout: Double?
    ) async -> OfficialResolution? {
        guard let timeout else {
            return await resolveOfficial(
                song: song,
                quality: quality,
                thirdPartyQuality: thirdPartyQuality,
                enableUnblock: enableUnblock,
                strict: strict
            )
        }
        let box = OfficialResolutionBox()
        Task { [weak self] in
            guard let self else { return }
            let value = await self.resolveOfficial(
                song: song,
                quality: quality,
                thirdPartyQuality: thirdPartyQuality,
                enableUnblock: enableUnblock,
                strict: strict
            )
            box.value = value
            box.finished = true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if box.finished { return box.value }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        if box.finished { return box.value }
        return nil
    }

    /// 自动模式：官方和第三方同时开工，谁先拿到能播的地址就用谁，避免点了歌一直转圈。
    private func raceOfficialAndThirdParty(
        song: Song,
        quality: BeansAudioQuality,
        thirdPartyQuality: ThirdPartyAudioQuality,
        strict: Bool
    ) async -> OfficialResolution {
        final class RaceBox: @unchecked Sendable {
            var official: OfficialResolution?
            var third: UnblockService.Resolved?
        }
        let box = RaceBox()
        Task { [weak self] in
            guard let self else { return }
            // 官方这一路：只问这首歌自己的平台，绝不拿别的平台的同名歌顶替
            let value = await self.resolveOfficial(
                song: song,
                quality: quality,
                thirdPartyQuality: thirdPartyQuality,
                enableUnblock: false,
                strict: strict
            )
            box.official = value
        }
        Task { [weak self] in
            guard let self else { return }
            let value = await self.resolveThirdParty(song: song, quality: thirdPartyQuality, strict: strict)
            box.third = value
        }

        // 12 秒太长了：实测「点歌十几秒才出声」基本都卡在这里干等。
        // 5 秒还没拿到能播的地址，就先按失败收口，交给上层降级/换源。
        var deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let official = box.official {
                if let url = official.url, !url.isEmpty { return official }
                if let third = box.third {
                    var result = official
                    result.third = third
                    return result
                }
                // 官方这条线明确没戏了（会员/无版权），第三方再等 2.5 秒就收口
                deadline = min(deadline, Date().addingTimeInterval(2.5))
            } else if let third = box.third {
                var result = OfficialResolution()
                result.third = third
                return result
            }
            if box.official != nil, box.third != nil { break }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        var result = box.official ?? OfficialResolution()
        if let third = box.third { result.third = third }
        return result
    }

    private struct ThirdPartyVIPNotice {
        let songKey: String
        let message: String
    }

    private enum PlaybackFailureCategory {
        case membership
        case network
        case sourceUnavailable
        case unsupportedFormat
        case thirdPartyUnavailable
        case unknown
    }

    private var nowPlayingFlagCancellables = Set<AnyCancellable>()

    private struct PersistedPlaybackState: Codable {
        let queue: [Song]
        let currentIndex: Int
        let progress: Double
        let duration: Double
        let savedAt: Date
    }

    var currentSong: Song? {
        queue.indices.contains(currentIndex) ? queue[currentIndex] : nil
    }

    /// 当前正在播放的第三方音源名称（官方音源为 nil）。
    @Published private(set) var activeSourceName: String?
    /// 正在为当前歌曲找音源（播放页据此显示"正在换音源"）。
    @Published private(set) var isResolvingSource = false
    /// 用户手动锁定的音源 id，nil 表示自动。
    @Published private(set) var lockedSourceID: String?

    /// 手动选定音源（传 nil 恢复自动）。
    func selectAudioSource(id: String?, name: String?) {
        lockedSourceID = id
        UnblockService.forcedSourceID = id
        activeSourceName = name
        guard let song = currentSong else { return }
        let resume = progress
        loadCurrent(resumeAt: resume)
    }

    /// 当前实际播放顺序中、当前歌曲之后尚未播放的项目。
    /// 随机模式使用内部随机顺序，而不是原始队列顺序。
    var upcomingQueue: [(index: Int, song: Song)] {
        guard !queue.isEmpty else { return [] }
        let indices: [Int]
        if playMode == .shuffle, !playOrder.isEmpty {
            let nextPosition = min(orderPosition + 1, playOrder.count)
            indices = Array(playOrder.dropFirst(nextPosition))
        } else {
            indices = Array(queue.indices.dropFirst(min(currentIndex + 1, queue.count)))
        }
        return indices.compactMap { index in
            guard queue.indices.contains(index) else { return nil }
            return (index, queue[index])
        }
    }

    /// 不订阅播放状态、只想点歌的地方（歌手主页、下载面板等）从这里拿实例，
    /// 用 @EnvironmentObject 会被播放进度每 0.18 秒带着整页重画。
    private(set) static weak var shared: PlayerManager?

    override init() {
        super.init()
        PlayerManager.shared = self
        softwareVolume = min(max(defaults.object(forKey: softwareVolumeKey) as? Double ?? 1.0, 0), 1)
        fadeEnabled = defaults.bool(forKey: fadeEnabledKey)
        fadeDurationMs = defaults.object(forKey: fadeDurationKey) as? Int ?? 1000
        // Ensure a stale auxiliary-audio category cannot carry a previous mix
        // preference into the first playback after relaunch.
        sessionConfigured = Self.applyAudioMixPreference(mixesWithOthers, activate: false)
        if let raw = defaults.string(forKey: playModeKey),
           let saved = PlayMode(rawValue: raw) {
            playMode = saved
        }
        loadHistory()
        loadPlayCounts()
        loadPlayRank()
        listeningDuration = Self.storedListeningDuration
        lastListeningPublishUptime = ProcessInfo.processInfo.systemUptime
        restorePersistedPlaybackState()
        bindNowPlayingFlag()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePlaybackCacheImported(_:)),
            name: PlayerManager.playbackCacheImportedNote,
            object: nil
        )
        equalizerSettingsObserver = NotificationCenter.default.addObserver(
            forName: BeansEqualizer.settingsDidChange,
            object: BeansEqualizer.shared,
            queue: .main
        ) { [weak self] _ in
            self?.applyEqualizerToCurrentItem()
        }
        backendBlockObserver = NotificationCenter.default.addObserver(
            forName: .beansBackendBlockStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stopPlaybackIfBackendBlocked()
        }
        customCoverObserver = NotificationCenter.default.addObserver(
            forName: .beansCustomSongCoverDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateNowPlaying()
        }
        listeningStatsObserver = NotificationCenter.default.addObserver(
            forName: .beansListeningStatsDidSync,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.listeningDuration = max(self.listeningDuration, Self.storedListeningDuration)
            self.objectWillChange.send()
        }
    }

    deinit {
        webDAVLoadTask?.cancel()
        flushListeningDuration()
        interruptionResumeWorkItem?.cancel()
        audioRecoveryWorkItem?.cancel()
        audioSessionWatchdogTimer?.invalidate()
        if let equalizerSettingsObserver {
            NotificationCenter.default.removeObserver(equalizerSettingsObserver)
        }
        if let backendBlockObserver {
            NotificationCenter.default.removeObserver(backendBlockObserver)
        }
        if let customCoverObserver {
            NotificationCenter.default.removeObserver(customCoverObserver)
        }
        if let listeningStatsObserver {
            NotificationCenter.default.removeObserver(listeningStatsObserver)
        }
    }

    /// 在首帧之后恢复轻量播放偏好，避免安装后启动阶段触碰系统媒体服务。
    func restorePersistedPlayMode() {
        guard let raw = defaults.string(forKey: playModeKey),
              let saved = PlayMode(rawValue: raw) else { return }
        guard playMode != saved else { return }
        playMode = saved
        if !queue.isEmpty {
            buildPlayOrder()
        }
    }

    // MARK: - 播放控制

    func play(songs: [Song], startAt index: Int = 0, presentPlayer: Bool = true) {
        guard !songs.isEmpty else { return }
        guard ensurePlaybackAllowed() else { return }
        let safeIndex = min(max(index, 0), songs.count - 1)
        let target = songs[safeIndex]
        // 点的是正在放的这一首：只把队列换成新列表，音乐继续放，别从 0 秒重来。
        // 各入口（本地歌曲/搜索/歌单/排行榜/收藏）都走这里，判定统一。
        if player != nil, isSameTrack(currentSong, target) {
            queue = songs
            currentIndex = safeIndex
            buildPlayOrder()
            if playMode == .shuffle {
                orderPosition = playOrder.firstIndex(of: safeIndex) ?? 0
            } else {
                orderPosition = safeIndex
            }
            savePersistedPlaybackState()
            if presentPlayer { requestPlayerPresentation() }
            return
        }
        queue = songs
        buildPlayOrder()
        jumpToOrderPosition(safeIndex)
        if presentPlayer { requestPlayerPresentation() }
    }

    /// 是不是同一首歌。除了 id 完全一致，还兜一层「同平台同名同歌手同时长」，
    /// 因为不同列表每次刷新拿到的 id 偶尔会变，那样会被当成新歌从头播。
    private func isSameTrack(_ current: Song?, _ target: Song) -> Bool {
        guard let current else { return false }
        if current.identityKey == target.identityKey { return true }
        if let a = current.localFilePath, !a.isEmpty,
           let b = target.localFilePath, !b.isEmpty, a == b { return true }
        guard current.source == target.source else { return false }
        let nameA = DownloadedLibraryIndex.normalize(current.name)
        let nameB = DownloadedLibraryIndex.normalize(target.name)
        guard !nameA.isEmpty, nameA == nameB else { return false }
        let artistA = DownloadedLibraryIndex.normalize(DownloadedLibraryIndex.primaryArtist(current.artists))
        let artistB = DownloadedLibraryIndex.normalize(DownloadedLibraryIndex.primaryArtist(target.artists))
        guard !artistA.isEmpty, artistA == artistB else { return false }
        if current.duration > 1, target.duration > 1, abs(current.duration - target.duration) > 5 {
            return false
        }
        return true
    }

    /// 追加后台继续加载的私人漫游歌曲，不打断当前歌曲或重置播放位置。
    func append(songs newSongs: [Song]) {
        guard !newSongs.isEmpty else { return }
        let existing = Set(queue.map(\.identityKey))
        let additions = newSongs.filter { !existing.contains($0.identityKey) }
        guard !additions.isEmpty else { return }
        queue.append(contentsOf: additions)
        buildPlayOrder()
        savePersistedPlaybackState()
    }

    func playSong(_ song: Song, in context: [Song]) {
        play(songs: context, startAt: context.firstIndex(of: song) ?? 0)
    }

    /// 插队播放：把歌曲放到当前歌曲之后，不打断当前播放
    func playNext(_ song: Song) {
        guard !queue.isEmpty else {
            play(songs: [song], startAt: 0)
            return
        }
        let insertAt = currentIndex + 1
        queue.insert(song, at: min(insertAt, queue.count))
        switch playMode {
        case .shuffle:
            playOrder = playOrder.map { $0 >= insertAt ? $0 + 1 : $0 }
            let nextOrderPosition = min(orderPosition + 1, playOrder.count)
            playOrder.insert(min(insertAt, queue.count - 1), at: nextOrderPosition)
        default:
            buildPlayOrder()
        }
        savePersistedPlaybackState()
        Task { @MainActor in
            ToastCenter.shared.show("已加入下一首播放")
        }
    }

    /// 可选地恢复上次退出时的歌曲并立即播放，只在每次应用启动时执行一次。
    func resumePersistedPlaybackIfEnabled() {
        guard !didAttemptAutoResume else { return }
        didAttemptAutoResume = true
        guard defaults.object(forKey: autoResumeLastPlaybackKey) as? Bool ?? false,
              currentSong != nil else { return }
        loadCurrent(resumeAt: progress)
    }

    func togglePlayPause() {
        guard ensurePlaybackAllowed() else { return }
        guard let player else {
            guard currentSong != nil else { return }
            loadCurrent(resumeAt: progress)
            return
        }
        if player.timeControlStatus == .playing {
            clearAudioRecoveryIntent()
            isPlaying = false
            // 暂停必须立刻生效：之前先做 1 秒淡出再暂停，听感上就是「点了半天没停」。
            // 淡出只留给切歌/换源这类会真的换音频流的场景。
            // AVPlayer 的音频管线里还压着几百毫秒已解码的缓冲，光调 pause 偶尔还能听见尾巴，
            // 所以暂停瞬间同时把这一路静音，过一会儿再解除（播放前也会强制解除）。
            cancelFade()
            player.pause()
            player.volume = Float(softwareVolume)
            player.isMuted = true
            schedulePauseMuteRelease()
            stopListeningSegment()
            resetListeningProgress()
            stopAudioSessionWatchdog()
        } else {
            clearAudioRecoveryIntent()
            releasePauseMute()
            player.playImmediately(atRate: Float(rate))
            isPlaying = true
            startFadeIn()
            startListeningSegment()
            startAudioSessionWatchdogIfNeeded()
        }
        savePersistedPlaybackState()
        updateNowPlaying()
    }

    func next(manual: Bool = true) {
        guard ensurePlaybackAllowed() else { return }
        guard !queue.isEmpty else { return }
        // 单曲循环只影响自然播放结束；用户手动点击下一首时始终切换歌曲。
        advance()
        loadCurrent()
    }

    func previous() {
        guard ensurePlaybackAllowed() else { return }
        guard !queue.isEmpty else { return }
        // 直接切换到上一首（不再做“播放超过 3 秒先重头播放”的判断）
        if playMode == .shuffle {
            orderPosition = (orderPosition - 1 + playOrder.count) % playOrder.count
            currentIndex = playOrder[orderPosition]
        } else {
            currentIndex = (currentIndex - 1 + queue.count) % queue.count
        }
        resetCrossPlatformFallbackState()
        loadCurrent()
    }

    func seek(to seconds: Double) {
        // 与播放器的歌词游标保持同一套逻辑：以用户指定的时间立即更新，
        // 不等待 AVPlayer 回调，也不使用回调中的旧 currentTime 覆盖目标位置。
        let clamped = max(0, min(seconds, max(duration, currentSong?.duration ?? seconds)))
        progress = clamped
        lyricProgress = clamped
        resetListeningProgress()
        seekRevision &+= 1
        player?.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        updateNowPlaying()
        savePersistedPlaybackState()
    }

    /// 歌词点击专用的精确跳转。
    /// 保持 AVPlayer 的当前播放意图，避免连续点歌词时上一笔跳转留下暂停状态。
    func seekPrecisely(to seconds: Double) {
        let knownDuration = max(duration, currentSong?.duration ?? seconds)
        let target = knownDuration > 0
            ? max(0, min(seconds, knownDuration))
            : max(0, seconds)
        let shouldKeepPlaying = isPlaying || player?.timeControlStatus == .playing
        let seekSongKey = currentSong?.identityKey
        seekRevision &+= 1
        let revision = seekRevision
        progress = target
        lyricProgress = target
        resetListeningProgress()
        player?.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            guard finished else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.currentSong?.identityKey == seekSongKey,
                      self.seekRevision == revision else { return }
                self.progress = target
                self.lyricProgress = target
                self.lastPublishedProgress = target
                if shouldKeepPlaying {
                    self.player?.playImmediately(atRate: Float(self.rate))
                    self.isPlaying = true
                    self.startListeningSegment()
                }
                self.updateNowPlaying()
                self.savePersistedPlaybackState()
                self.seekRevision &+= 1
            }
        }
        updateNowPlaying()
    }

    func seekBy(_ delta: Double) {
        seek(to: progress + delta)
    }

    /// 从 MV / 视频页回到音乐：视频那边的播放器把音频输出占走了，
    /// 光把音乐"标成在播"是没有声音的，必须重新抢回音频会话、再把声音挂上去。
    func resumeAfterVideoPlayback() {
        _ = Self.applyAudioMixPreference(mixesWithOthers)
        guard ensurePlaybackAllowed() else { return }
        guard let player else {
            guard currentSong != nil else { return }
            loadCurrent(resumeAt: progress)
            return
        }
        clearAudioRecoveryIntent()
        // 先真按一下暂停再起，等于用户手动"暂停→播放"那两下，
        // 只是替他做了
        player.pause()
        player.playImmediately(atRate: Float(rate))
        isPlaying = true
        startListeningSegment()
        startAudioSessionWatchdogIfNeeded()
        updateNowPlaying()
    }

    /// 视频退出后确认真的有声音：界面显示在播、但底层其实被视频占着音轨的情况，
    /// 再顶一次（视频播放器释放音频会话偶尔要更久一点）
    func ensureAudibleAfterVideo() {
        guard isPlaying, let player, currentSong != nil else { return }
        guard player.timeControlStatus != .playing || player.rate == 0 else { return }
        resumeAfterVideoPlayback()
    }

    /// 从某一句歌词开始播：先跳过去，没在播就直接播起来。
    /// 之前只 seek 不 play，暂停状态下点那句话的播放键看着像"没反应"。
    func seekAndPlay(to seconds: Double) {
        seekPrecisely(to: seconds)
        guard ensurePlaybackAllowed() else { return }
        guard let player else {
            guard currentSong != nil else { return }
            loadCurrent(resumeAt: seconds)
            return
        }
        clearAudioRecoveryIntent()
        player.playImmediately(atRate: Float(rate))
        isPlaying = true
        startListeningSegment()
        startAudioSessionWatchdogIfNeeded()
        updateNowPlaying()
    }

    func togglePlayMode() {
        switch playMode {
        case .sequential: playMode = .repeatAll
        case .repeatAll: playMode = .repeatOne
        case .repeatOne: playMode = .shuffle
        case .shuffle: playMode = .sequential
        }
        buildPlayOrder()
    }

    func setPlayMode(_ mode: PlayMode) {
        playMode = mode
        buildPlayOrder()
    }

    /// 播放页改了音质之后，按新音质重新要一遍地址（进度不丢）。
    func applyPreferredQualityChange() {
        guard currentSong != nil else { return }
        let resume = progress
        loadCurrent(resumeAt: resume)
    }

    func setRate(_ newRate: Double) {
        rate = newRate
        if isPlaying {
            player?.playImmediately(atRate: Float(newRate))
        }
        updateNowPlaying()
    }

    func playQueueIndex(_ index: Int) {
        guard ensurePlaybackAllowed() else { return }
        guard queue.indices.contains(index) else { return }
        jumpToOrderPosition(index)
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index), queue.count > 1 else { return }
        let removedID = queue[index].id
        queue.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        } else if index == currentIndex {
            currentIndex = min(currentIndex, queue.count - 1)
            loadCurrent()
        }
        buildPlayOrder(avoiding: removedID)
        savePersistedPlaybackState()
    }

    /// Move one queue item while keeping the current song and shuffle order
    /// pointing at the same songs.
    func moveQueueItem(from source: Int, to destination: Int, persist: Bool = true) {
        guard queue.indices.contains(source), queue.indices.contains(destination), source != destination else { return }
        let oldQueue = queue
        let currentSongID = currentSong?.identityKey
        let shuffleSongIDs = playOrder.compactMap { oldQueue.indices.contains($0) ? oldQueue[$0].identityKey : nil }

        var reordered = oldQueue
        let moved = reordered.remove(at: source)
        let insertionIndex = min(max(destination, 0), reordered.count)
        reordered.insert(moved, at: insertionIndex)
        queue = reordered

        if let currentSongID, let newCurrentIndex = queue.firstIndex(where: { $0.identityKey == currentSongID }) {
            currentIndex = newCurrentIndex
        } else {
            currentIndex = min(currentIndex, max(0, queue.count - 1))
        }

        if playMode == .shuffle {
            playOrder = shuffleSongIDs.compactMap { id in
                queue.firstIndex(where: { $0.identityKey == id })
            }
            orderPosition = playOrder.firstIndex(of: currentIndex) ?? 0
        } else {
            playOrder = Array(queue.indices)
            orderPosition = currentIndex
        }
        if persist { savePersistedPlaybackState() }
    }

    /// 按播放列表当前显示顺序移动“接下来播放”的歌曲。
    /// 顺序播放直接调整队列；随机播放只调整当前歌曲之后的随机顺序，
    /// 不重新洗牌，也不会改变当前歌曲和已经播放过的歌曲。
    func moveUpcomingQueueItem(from sourcePosition: Int, to destinationPosition: Int, persist: Bool = true) {
        let upcoming = upcomingQueue
        guard upcoming.indices.contains(sourcePosition), !upcoming.isEmpty else { return }
        let destination = min(max(destinationPosition, 0), upcoming.count - 1)
        guard sourcePosition != destination else { return }

        if playMode == .shuffle {
            let nextStart = min(orderPosition + 1, playOrder.count)
            var future = Array(playOrder.dropFirst(nextStart))
            guard future.indices.contains(sourcePosition), future.indices.contains(destination) else { return }
            let moved = future.remove(at: sourcePosition)
            future.insert(moved, at: destination)
            objectWillChange.send()
            playOrder = Array(playOrder.prefix(nextStart)) + future
            orderPosition = playOrder.firstIndex(of: currentIndex) ?? max(0, nextStart - 1)
            if persist { savePersistedPlaybackState() }
        } else {
            moveQueueItem(from: upcoming[sourcePosition].index, to: upcoming[destination].index, persist: persist)
        }
    }

    func finishUpcomingQueueReorder() {
        savePersistedPlaybackState()
    }

    func retryCurrent() {
        guard ensurePlaybackAllowed() else { return }
        loadFailed = false
        resetCrossPlatformFallbackState()
        loadCurrent()
    }

    /// 等这首歌真正出声（或超时）之后再干别的，避免写真/翻译这些附加请求
    /// 跟找源抢网络，让"点歌先转圈"的感觉更重。
    @MainActor
    func waitUntilPlaybackStarts(maxSeconds: Double = 8) async {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while Date() < deadline {
            if isPlaying { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    @objc private func handlePlaybackCacheImported(_ note: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handlePlaybackCacheImported(note) }
            return
        }
        guard let key = note.object as? String, currentSong?.identityKey == key else { return }
        guard !isPlaying else { return }
        reloadCurrentForSettingsChange()
    }

    /// 用户改了「播放来源 / 音质」设置后，立刻按新设置重新解析当前歌曲，
    /// 并且接着原来的进度放，不用手动切歌才发现设置生效了。
    func reloadCurrentForSettingsChange() {
        guard ensurePlaybackAllowed(), currentSong != nil else { return }
        let keepProgress = progress
        loadFailed = false
        resetCrossPlatformFallbackState()
        loadCurrent(resumeAt: keepProgress)
    }

    /// 删除单条播放历史（含持久化）
    func removeHistory(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            guard history.indices.contains(index) else { continue }
            history.remove(at: index)
        }
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: historyKey)
        }
    }

    /// 清空播放历史（含持久化）
    func clearHistory() {
        history.removeAll()
        defaults.removeObject(forKey: historyKey)
    }

    /// 清空队列，仅保留当前歌曲
    func clearQueue() {
        guard !queue.isEmpty else { return }
        if let current = currentSong {
            queue = [current]
            currentIndex = 0
        } else {
            queue = []
            currentIndex = 0
        }
        buildPlayOrder()
        savePersistedPlaybackState()
    }

    // MARK: - 睡眠定时

    func startSleepTimer(minutes: Int) {
        stopSleepTimer()
        sleepTimerEndsAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerRemaining = minutes * 60
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let end = self.sleepTimerEndsAt else { return }
            let remain = Int(end.timeIntervalSinceNow)
            self.sleepTimerRemaining = max(0, remain)
            if remain <= 0 {
                self.stopSleepTimer()
                self.pausePlayback()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sleepTimer = timer
    }

    func stopSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerEndsAt = nil
        sleepTimerRemaining = 0
    }

    var sleepTimerFormatted: String? {
        guard sleepTimerRemaining > 0 else { return nil }
        let total = sleepTimerRemaining
        // 超过一小时就带上小时，别显示成 742:03 这种数不清的分钟
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - 淡入淡出

    private var fadeGeneration = 0
    private var fadeTask: Task<Void, Never>?

    private func cancelFade() {
        fadeGeneration += 1
        fadeTask?.cancel()
        fadeTask = nil
    }

    // MARK: - 暂停静音兜底
    // AVPlayer 暂停时，音频管线里已经解码的缓冲还会继续往扬声器送几百毫秒，
    // 表现就是「点了暂停还在响一下」。暂停瞬间把这一路静音，0.4 秒后再解除，
    // 播放动作（点继续、切歌）会先强制解除，保证不会出现「点了播放没声」。

    private var pauseMuteWorkItem: DispatchWorkItem?

    private func schedulePauseMuteRelease() {
        pauseMuteWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isPlaying { return }
            self.player?.isMuted = false
            self.pauseMuteWorkItem = nil
        }
        pauseMuteWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func releasePauseMute() {
        pauseMuteWorkItem?.cancel()
        pauseMuteWorkItem = nil
        player?.isMuted = false
    }

    /// 从 0 渐到当前音量（切歌、继续播放时用）
    func startFadeIn() {
        guard let player else { return }
        // 任何「开始出声」的路径都先解除暂停时的静音兜底，别出现点了播放没声
        releasePauseMute()
        guard fadeEnabled else {
            player.volume = Float(softwareVolume)
            return
        }
        cancelFade()
        let generation = fadeGeneration
        let target = Float(softwareVolume)
        player.volume = 0
        let steps = max(Int(Double(fadeDurationMs) / 50.0), 1)
        fadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self, self.fadeGeneration == generation, self.player === player else { return }
                player.volume = target * Float(step) / Float(steps)
            }
        }
    }

    /// 先渐到 0 再暂停（暂停按钮、定时停止用）
    func fadeOutThenPause(_ player: AVPlayer) {
        guard fadeEnabled, player.timeControlStatus != .paused else {
            cancelFade()
            player.pause()
            return
        }
        cancelFade()
        let generation = fadeGeneration
        let from = max(player.volume, 0.0001)
        let steps = max(Int(Double(fadeDurationMs) / 50.0), 1)
        fadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self, self.fadeGeneration == generation else { return }
                player.volume = from * Float(steps - step) / Float(steps)
            }
            guard let self, self.fadeGeneration == generation else { return }
            player.pause()
            player.volume = Float(self.softwareVolume)
        }
    }

    func setFadeEnabled(_ enabled: Bool) {
        fadeEnabled = enabled
    }

    func setFadeDuration(_ milliseconds: Int) {
        fadeDurationMs = milliseconds
    }

    private func pausePlayback() {
        clearAudioRecoveryIntent()
        isPlaying = false
        cancelFade()
        player?.pause()
        if let player {
            player.volume = Float(softwareVolume)
            player.isMuted = true
            schedulePauseMuteRelease()
        }
        stopListeningSegment()
        stopAudioSessionWatchdog()
        updateNowPlaying()
    }

    // Read the AVPlayer clock on visible lyric frames; wall-clock extrapolation
    // would advance during buffering and ignore playback speed changes.
    @MainActor
    func currentPlaybackTime() -> Double {
        guard !isBuffering, let time = player?.currentTime().seconds, time.isFinite else { return progress }
        return max(0, time)
    }

    // Bridges can reject asynchronous queue additions after a new load/ownership change.
    var queueContextRevision: Int { loadGeneration }

    // MARK: - 播放顺序

    private func buildPlayOrder(avoiding removedID: Int? = nil) {
        switch playMode {
        case .shuffle:
            var indices = Array(queue.indices).filter { $0 != removedID }
            indices.shuffle()
            playOrder = indices
            orderPosition = 0
        default:
            playOrder = Array(queue.indices)
            orderPosition = currentIndex
        }
    }

    private func advance() {
        resetCrossPlatformFallbackState()
        switch playMode {
        case .shuffle:
            guard !playOrder.isEmpty else { return }
            orderPosition = (orderPosition + 1) % playOrder.count
            currentIndex = playOrder[orderPosition]
        default:
            currentIndex = (currentIndex + 1) % queue.count
            orderPosition = currentIndex
        }
    }

    private func jumpToOrderPosition(_ index: Int) {
        resetCrossPlatformFallbackState()
        currentIndex = index
        if playMode == .shuffle {
            orderPosition = 0
            if let pos = playOrder.firstIndex(of: index) {
                orderPosition = pos
            }
        } else {
            orderPosition = index
        }
        loadCurrent()
    }

    // MARK: - 播放

    private func restartCurrent() {
        guard ensurePlaybackAllowed() else { return }
        seek(to: 0)
        player?.playImmediately(atRate: Float(rate))
        isPlaying = true
        startFadeIn()
        startListeningSegment()
        updateNowPlaying()
    }

    private func loadCurrent(
        resumeAt: Double? = nil,
        forceKugouStandard: Bool = false,
        autoplay: Bool = true
    ) {
        guard ensurePlaybackAllowed() else { return }
        guard let song = currentSong else { return }
        webDAVLoadTask?.cancel()
        webDAVLoadTask = nil
        audioRecoveryWorkItem?.cancel()
        audioRecoveryWorkItem = nil
        stopAudioSessionWatchdog()
        clearAudioRecoveryIntent()
        loadGeneration += 1
        let generation = loadGeneration
        thirdPartyRetryExcludedHostsBySong.removeValue(forKey: song.identityKey)
        attemptedThirdPartyQualitiesBySong.removeValue(forKey: song.identityKey)
        attemptedQQOfficialBRsBySong.removeValue(forKey: song.identityKey)
        activeThirdPartyQuality = nil
        activeQQOfficialBR = nil
        if externalSourcesEnabled {
            isResolvingSource = true
            let watchGeneration = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                guard let self, self.loadGeneration == watchGeneration, self.isResolvingSource else { return }
                self.isResolvingSource = false
            }
        } else {
            isResolvingSource = false
        }
        playbackRecoveryInFlightSongKey = nil
        finalizedFailureSongKey = nil
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = nil
        playbackStallWorkItem?.cancel()
        playbackStallWorkItem = nil
        thirdPartyPrefetchTask?.cancel()
        thirdPartyPrefetchTask = nil
        qqThirdPartyFallbackSongKey = nil
        officialThirdPartyFallbackSongKey = nil
        stopListeningSegment()
        flushListeningDuration()
        resetListeningProgress()
        let initialProgress = max(0, min(resumeAt ?? 0, max(song.duration, 0)))
        // 切歌时同时解除旧 item，避免旧音频在新播放器建立期间残留输出。
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        webDAVAudioLease = nil
        duration = song.duration
        progress = initialProgress
        lyricProgress = initialProgress
        isPlaying = false
        isBuffering = true
        loadFailed = false
        pushHistory(song)
        savePersistedPlaybackState()
        if let storedPath = song.localFilePath {
            // 「本地歌曲」：直接播磁盘上的文件，不找音源、不走缓存。
            // 路径失效就再找一次（重启后沙盒目录可能变过），找到就顺手把队列里的也修好。
            let localPath = repairedLocalSong(song).localFilePath ?? storedPath
            if localPath != storedPath {
                adoptRepairedPath(localPath, for: song)
            }
            let localURL = URL(fileURLWithPath: localPath)
            guard FileManager.default.fileExists(atPath: localPath) else {
                isBuffering = false
                loadFailed = true
                finishUnrecoverablePlaybackFailure(song: song, reason: "本地文件不存在，可能已被删除")
                return
            }
            activeSourceName = "本地文件"
            setupPlayer(url: localURL, resumeAt: initialProgress, autoplay: autoplay)
            return
        }
        if song.source == .webdav {
            webDAVLoadTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    guard let track = song.webDAVTrack else { throw WebDAVError.missingConnection }
                    let client = try WebDAVStore.shared.client(for: track)
                    let lease = try await WebDAVAudioCache.shared.file(for: track, client: client)
                    try Task.checkCancellation()
                    guard generation == self.loadGeneration else { return }
                    self.webDAVAudioLease = lease
                    self.setupPlayer(url: lease.url, resumeAt: initialProgress, autoplay: autoplay)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, generation == self.loadGeneration else { return }
                    self.isBuffering = false
                    self.loadFailed = true
                    self.finishUnrecoverablePlaybackFailure(song: song, reason: error.localizedDescription)
                }
            }
            return
        }
        // 之前听过并且缓存还在：直接播本地缓存文件，不用再找音源
        let audioCacheKey = AudioPlaybackCache.key(song: song, variant: AudioPlaybackCache.variantTag())
        if let cachedAudio = AudioPlaybackCache.cachedFile(key: audioCacheKey) {
            let cachedOrigin = AudioPlaybackCache.origin(key: audioCacheKey)
            // 速度优先：只要是这首歌的缓存就直接播，秒开。
            // 只有用户手动打开「严格第三方」时，才介意这份缓存是不是官方拉下来的。
            let strictThirdParty = UserDefaults.standard.bool(forKey: PlayerManager.strictThirdPartyCacheKey)
            let usableCache: Bool
            switch (PlaybackSourcePreference.effective, cachedOrigin) {
            case (.thirdParty, .official), (.thirdParty, .unknown):
                usableCache = !strictThirdParty
            default:
                usableCache = true
            }
            if usableCache {
                switch cachedOrigin {
                case .thirdParty(let name):
                    setupPlayer(
                        url: cachedAudio,
                        resumeAt: initialProgress,
                        autoplay: autoplay,
                        isThirdParty: true,
                        sourceName: name
                    )
                    prefetchNextThirdPartyIfNeeded(currentWasThirdParty: true, song: song)
                default:
                    setupPlayer(url: cachedAudio, resumeAt: initialProgress, autoplay: autoplay)
                    // 播的是存好的本地文件，胶囊上就写「本地缓存」，
                    // 别再让人以为是现拉的官方地址，白怀疑设置没生效。
                    activeSourceName = "本地缓存"
                    prefetchNextThirdPartyIfNeeded(currentWasThirdParty: false, song: song)
                }
                return
            }
        }

        Task {
            var urlString: String?
            var resolvedThirdParty: UnblockService.Resolved?
            var qqOfficialBR: String?
            var attemptedQQOfficialBRs: [String] = []
            let sourcePreference = PlaybackSourcePreference.effective
            // 只用官方时不触发第三方解析；只用第三方时完全跳过官方地址请求。
            let enableUnblock = externalSourcesEnabled && sourcePreference != .official
            let strictUnlock = shouldLockOfficialOnly(song)
            let quality = (forceKugouStandard && song.source == .kugou) ? .standard : NetworkAudioQuality.officialPreferred
            let thirdPartyQuality = NetworkAudioQuality.thirdPartyPreferred
            // 只跑一轮：自动模式内部已经把官方和第三方并发了，重跑一轮只是
            // 让用户再多等一遍同样的时间（之前是 2 轮 + 800ms，最坏几十秒），
            // 找不到就立刻认失败，给用户一个明确结果。
            let maxAttempts = 1
            for attempt in 0..<maxAttempts {
                PlaybackDiag.shared.log("点歌：\(song.name) - \(song.artists) 平台=\(song.source.rawValue) 第\(attempt + 1)次尝试")
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    if Task.isCancelled { return }
                }
                urlString = nil
                resolvedThirdParty = nil
                qqOfficialBR = nil
                attemptedQQOfficialBRs = []
                guard generation == self.loadGeneration else { return }
                if sourcePreference == .thirdParty {
                    // 远程配置里把网盘排到第三方前面时，先试网盘
                    if attempt == 0,
                       NetdiskConfigStore.shared.snapshot.audioNetdiskFirst,
                       let net = await netdiskAudioFallback(song: song) {
                        await MainActor.run {
                            guard generation == self.loadGeneration else { return }
                            self.pendingNetdiskCookie = net.cookie
                            self.setupPlayer(
                                url: net.url,
                                resumeAt: initialProgress,
                                autoplay: autoplay,
                                isThirdParty: true,
                                sourceName: "网盘"
                            )
                        }
                        return
                    }
                    // 指定第三方：完全不碰官方地址
                    resolvedThirdParty = await resolveThirdParty(
                        song: song,
                        quality: thirdPartyQuality,
                        strict: strictUnlock
                    )
                } else if sourcePreference == .official {
                    // 指定官方：只问这首歌自己的平台
                    let official = await resolveOfficialWithTimeout(
                        song: song,
                        quality: quality,
                        thirdPartyQuality: thirdPartyQuality,
                        enableUnblock: enableUnblock,
                        strict: strictUnlock,
                        timeout: nil
                    )
                    if let official {
                        urlString = official.url
                        resolvedThirdParty = official.third
                        qqOfficialBR = official.br
                        attemptedQQOfficialBRs = official.attemptedBRs
                    }
                } else {
                    // 自动：官方和所有已启用的第三方音源同时开工，谁先拿到能播的地址就用谁
                    if enableUnblock {
                        let raced = await raceOfficialAndThirdParty(
                            song: song,
                            quality: quality,
                            thirdPartyQuality: thirdPartyQuality,
                            strict: strictUnlock
                        )
                        urlString = raced.url
                        resolvedThirdParty = raced.third
                        qqOfficialBR = raced.br
                        attemptedQQOfficialBRs = raced.attemptedBRs
                    } else {
                        let official = await resolveOfficialWithTimeout(
                            song: song,
                            quality: quality,
                            thirdPartyQuality: thirdPartyQuality,
                            enableUnblock: false,
                            strict: strictUnlock,
                            timeout: 8
                        )
                        if let official {
                            urlString = official.url
                            resolvedThirdParty = official.third
                            qqOfficialBR = official.br
                            attemptedQQOfficialBRs = official.attemptedBRs
                        }
                    }
                }
                if urlString != nil || resolvedThirdParty != nil { break }
            }
            // 官方、第三方都没拿到：按设置用网盘里的同名歌兜底（选「官方」时不走这条）
            if urlString == nil, resolvedThirdParty == nil, sourcePreference != .official,
               let net = await netdiskAudioFallback(song: song) {
                await MainActor.run {
                    guard generation == self.loadGeneration else { return }
                    self.pendingNetdiskCookie = net.cookie
                    self.setupPlayer(
                        url: net.url,
                        resumeAt: initialProgress,
                        autoplay: autoplay,
                        isThirdParty: true,
                        sourceName: "网盘"
                    )
                    self.prefetchNextThirdPartyIfNeeded(currentWasThirdParty: false)
                }
                return
            }
            if var resolved = resolvedThirdParty {
                // 这个音源以前给错过版本（比如酷我那种同名不同版本）：
                // 先花最多 1.5 秒验一下时长，别让错的那首先响出来。
                if UnblockService.hasWrongMatchHistory(id: resolved.sourceID),
                   await resolvedIsWrongVersion(resolved, song: song) {
                    UnblockService.noteWrongMatch(id: resolved.sourceID)
                    let host = resolved.url.host?.lowercased()
                    if let retry = await resolveThirdParty(
                        song: song,
                        quality: NetworkAudioQuality.thirdPartyPreferred,
                        strict: false,
                        excludedHosts: host.map { [$0] } ?? []
                    ) {
                        resolved = retry
                    }
                }
                let notice = self.thirdPartyVIPNotice(for: song, sourceTitle: resolved.sourceTitle)
                await MainActor.run {
                    guard generation == self.loadGeneration else { return }
                    self.setupPlayer(
                        url: resolved.url,
                        thirdPartyVIPNotice: notice,
                        resumeAt: initialProgress,
                        autoplay: autoplay,
                        isThirdParty: true,
                        thirdPartyQuality: resolved.quality,
                        sourceName: resolved.sourceTitle,
                        thirdPartySourceID: resolved.sourceID
                    )
                    self.prefetchNextThirdPartyIfNeeded(currentWasThirdParty: true)
                }
                // 边听边把音频存一份到缓存，下次切回来直接播本地文件
                // （等播稳了再存，别在最需要出声的那几秒抢带宽）
                mirrorToCacheAfterStartup(
                    remote: resolved.url,
                    key: audioCacheKey,
                    origin: .thirdParty(resolved.sourceTitle),
                    sourceID: resolved.sourceID
                )
                return
            }
            guard let urlString, let url = URL(string: urlString) else {
                await MainActor.run {
                    guard generation == self.loadGeneration else { return }
                    self.isBuffering = false
                    self.loadFailed = true
                    let reason = "解析播放地址失败"
                    let failureMessage = beansLocalized(
                        "播放失败：\(self.playbackFailureMessage(for: song, reason: reason))",
                        "Playback failed: \(self.playbackFailureMessage(for: song, reason: reason, english: true))"
                    )
                    self.finishUnrecoverablePlaybackFailure(
                        song: song,
                        reason: reason,
                        message: failureMessage
                    )
                }
                return
            }
            await MainActor.run {
                guard generation == self.loadGeneration else { return }
                self.setupPlayer(
                    url: url,
                    resumeAt: initialProgress,
                    autoplay: autoplay,
                    qqOfficialBR: qqOfficialBR,
                    attemptedQQOfficialBRs: attemptedQQOfficialBRs
                )
                self.prefetchNextThirdPartyIfNeeded(currentWasThirdParty: false, song: song)
            }
            mirrorToCacheAfterStartup(remote: url, key: audioCacheKey, origin: .official)
        }
    }

    /// 当前歌曲已经通过第三方音源播放，或当前歌曲属于会员歌曲时，提前解析下一首。
    /// 解析结果只进入 UnblockService 的短缓存，不会改动播放队列或播放器状态。
    // MARK: - 后续歌曲预加载（等当前歌真的播起来以后再跑，避免抢当前播放的带宽）

    private var upcomingPreloadTask: Task<Void, Never>?

    /// 当前歌开始正常播放 6 秒后，才依次解析后面几首的播放地址；
    /// 每首之间留出间隔，任何一首失败都不影响正在播的这首。
    private func startUpcomingPreload() {
        upcomingPreloadTask?.cancel()
        upcomingPreloadTask = nil
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: "beans.preload.enabled") as? Bool ?? true
        guard enabled else { return }
        let count = min(max(defaults.object(forKey: "beans.preload.count") as? Int ?? 3, 1), 5)
        // 以前是开播 6 秒后、每首隔 3 秒，只解析地址不下音频；
        // 现在开播 2 秒就开始，而且下一首是真抓进本地缓存。
        let interval = min(max(defaults.object(forKey: "beans.preload.interval") as? Int ?? 1, 1), 10)
        let delay = min(max(defaults.object(forKey: "beans.preload.delay") as? Int ?? 2, 1), 20)
        upcomingPreloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            for offset in 1...max(count, 1) {
                guard let self else { return }
                if Task.isCancelled { return }
                let playing = await MainActor.run { self.isPlaying && !self.isBuffering }
                guard playing else { return }
                let song = await MainActor.run { self.upcomingSong(offset: offset) }
                guard let song else { return }
                if offset == 1 {
                    // 下一首：解析 + 整首下载，切过去就是本地文件
                    await self.prefetchAudioFile(for: song)
                } else {
                    // 再往后的只提前把地址问好，不占带宽
                    _ = await self.resolveThirdParty(
                        song: song,
                        quality: NetworkAudioQuality.thirdPartyPreferred,
                        strict: false
                    )
                }
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            }
        }
    }

    // MARK: - 列表预热（歌单/专辑/搜索结果一出现就开始准备）

    private var listWarmupTask: Task<Void, Never>?
    private var lastWarmupKeys: [String] = []

    /// 列表出现在屏幕上时叫一下：先把前几首的地址问好，第一首顺手抓进本地缓存。
    /// 只影响"点下去多快出声"，不动队列、不动正在播的这首。
    func warmUpList(_ songs: [Song], limit: Int = 3) {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: "beans.preload.enabled") as? Bool ?? true
        guard enabled else { return }
        let head = Array(songs.prefix(min(max(limit, 1), 5)))
        guard !head.isEmpty else { return }
        let keys = head.map(\.identityKey)
        // 同一个列表反复滚动、反复刷新时不必重复预热
        if keys == lastWarmupKeys { return }
        lastWarmupKeys = keys
        listWarmupTask?.cancel()
        listWarmupTask = Task { [weak self] in
            for (index, song) in head.enumerated() {
                guard let self, !Task.isCancelled else { return }
                if index == 0 {
                    // 第一首：解析 + 整首抓下来（移动网络下只解析，见 prefetchAudioFile）
                    await self.prefetchAudioFile(for: song)
                } else if self.externalSourcesEnabled, PlaybackSourcePreference.effective != .official {
                    _ = await self.resolveThirdParty(
                        song: song,
                        quality: NetworkAudioQuality.thirdPartyPreferred,
                        strict: false
                    )
                } else {
                    _ = await self.resolveOfficialWithTimeout(
                        song: song,
                        quality: NetworkAudioQuality.officialPreferred,
                        thirdPartyQuality: NetworkAudioQuality.thirdPartyPreferred,
                        enableUnblock: false,
                        strict: false,
                        timeout: 4.5
                    )
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// 现在这个网络要不要"少下点东西"：默认仅 Wi-Fi 预取，流量下不整首下。
    /// 老的 beans.preload.cellularDownload 仍然认，老用户调过的不白费。
    static var shouldSkipBulkDownloadOnCurrentNetwork: Bool {
        let defaults = UserDefaults.standard
        if let allowCellular = defaults.object(forKey: "beans.preload.cellularDownload") as? Bool,
           allowCellular {
            return false
        }
        let wifiOnly = defaults.object(forKey: "beans.preload.wifiOnly") as? Bool ?? true
        guard wifiOnly else { return false }
        return BeansNetworkStatus.shared.connectionKind == .cellular
    }

    /// 起播瞬间别跟播放抢带宽：等播放稳了再把音频镜像一份进缓存。
    /// 整首听完照样能存下来，只是不再在最先要出声的那几秒抢网。
    private func mirrorToCacheAfterStartup(
        remote: URL,
        key: String,
        origin: AudioPlaybackCache.Origin,
        sourceID: String = ""
    ) {
        // 流量下不额外镜像一份，免得同一首歌走两遍流量
        guard !Self.shouldSkipBulkDownloadOnCurrentNetwork else { return }
        let defaults = UserDefaults.standard
        let delay = min(max(defaults.object(forKey: "beans.cache.mirrorDelay") as? Int ?? 6, 0), 30)
        // 开了「边播边存」就走能断点续传的那条：听一半切走也不白下
        if AudioMirrorStore.isEnabled {
            AudioMirrorStore.shared.start(
                remote: remote,
                key: key,
                origin: origin,
                sourceID: sourceID,
                expectedDuration: currentSong?.duration ?? 0,
                delay: delay
            )
            return
        }
        Task.detached(priority: .utility) {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            }
            await AudioPlaybackCache.store(remote: remote, key: key, origin: origin)
        }
    }

    /// 把下一首的音频文件提前抓进本地缓存，切歌时直接播本地文件。
    /// 大小由「歌曲缓存上限」管着，不会无限涨；移动网络下默认只解析不下整首。
    private func prefetchAudioFile(for song: Song) async {
        let key = AudioPlaybackCache.key(song: song, variant: AudioPlaybackCache.variantTag())
        if AudioPlaybackCache.cachedFile(key: key) != nil { return }
        // 默认「仅 Wi-Fi 预取」：流量下只把地址问好，不整首下，省流量。
        // 想流量下也预取（切歌更快）就把设置里的「仅 Wi-Fi 预取」关掉。
        if Self.shouldSkipBulkDownloadOnCurrentNetwork {
            _ = await resolveThirdParty(
                song: song,
                quality: NetworkAudioQuality.thirdPartyPreferred,
                strict: false
            )
            return
        }
        if externalSourcesEnabled, PlaybackSourcePreference.effective != .official,
           let resolved = await resolveThirdParty(
               song: song,
               quality: NetworkAudioQuality.thirdPartyPreferred,
               strict: false
           ) {
            // 抓下来的同时先在本地核对时长：网上"同名不同版本"太多了，
            // 预取的时候就拦掉，等真点进去听就不会是错的那首。
            if await downloadAndVerify(resolved, key: key, song: song) { return }
            let host = resolved.url.host?.lowercased()
            if let retry = await resolveThirdParty(
                song: song,
                quality: NetworkAudioQuality.thirdPartyPreferred,
                strict: false,
                excludedHosts: host.map { [$0] } ?? []
            ) {
                _ = await downloadAndVerify(retry, key: key, song: song)
            }
            return
        }
        guard PlaybackSourcePreference.effective != .thirdParty else { return }
        let official = await resolveOfficialWithTimeout(
            song: song,
            quality: NetworkAudioQuality.officialPreferred,
            thirdPartyQuality: NetworkAudioQuality.thirdPartyPreferred,
            enableUnblock: false,
            strict: false,
            timeout: 4.5
        )
        if let urlString = official?.url, let url = URL(string: urlString) {
            await AudioPlaybackCache.store(remote: url, key: key, origin: .official)
        }
    }

    /// 抓一个第三方地址进缓存，并且当场核对时长。
    /// 返回 true 表示这份文件可用（对得上或者读不出时长），false 表示版本不对、已经删掉。
    /// 音源是按歌名歌手猜的，同名不同版本很常见，在"下载"这一步拦住最省事：
    /// 用户根本不会听到错的那首，也不用等播 2 秒再换。
    private func downloadAndVerify(
        _ resolved: UnblockService.Resolved,
        key: String,
        song: Song
    ) async -> Bool {
        await AudioPlaybackCache.store(remote: resolved.url, key: key, origin: .thirdParty(resolved.source))
        guard let file = AudioPlaybackCache.cachedFile(key: key) else { return false }
        let actual = await Self.localAudioDuration(file)
        // 读不出时长（少见格式）就不当它错，别误杀
        guard actual > 0 else { return true }
        guard song.duration > 45, actual > 5, abs(actual - song.duration) > 20 else { return true }
        AudioPlaybackCache.remove(key: key)
        UnblockService.noteWrongMatch(id: resolved.sourceID)
        PlaybackDiag.shared.log(
            "预取拦下错版本：\(song.name) - \(song.artists) 来自\(resolved.source)，实际 \(Int(actual))s / 列表 \(Int(song.duration))s"
        )
        return false
    }

    /// 读本地音频文件的真实时长（不解码整首，很快）。
    private static func localAudioDuration(_ file: URL) async -> Double {
        let asset = AVURLAsset(url: file)
        guard let duration = try? await asset.load(.duration), duration.isNumeric else { return 0 }
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return seconds
    }

    /// 播放前先验一下这个地址的真实时长（只对"以前给错过版本"的音源做）。
    /// 最多等 1.5 秒；验不出来（格式特殊、网慢）就当它是对的，不拖慢本来能播的歌。
    private func resolvedIsWrongVersion(_ resolved: UnblockService.Resolved, song: Song) async -> Bool {
        guard song.duration > 45 else { return false }
        let asset = AVURLAsset(url: resolved.url)
        let actual = await withTaskGroup(of: Double?.self) { group -> Double? in
            group.addTask {
                guard let duration = try? await asset.load(.duration), duration.isNumeric else { return nil }
                let seconds = duration.seconds
                return (seconds.isFinite && seconds > 0) ? seconds : nil
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                return nil
            }
            let first = (await group.next()) ?? nil
            group.cancelAll()
            return first
        }
        guard let actual, actual > 5 else { return false }
        return abs(actual - song.duration) > 20
    }

    /// 往后数第 offset 首要用的歌曲（跟随随机/顺序模式）。
    private func upcomingSong(offset: Int) -> Song? {
        guard !queue.isEmpty, offset > 0 else { return nil }
        if playMode == .shuffle, !playOrder.isEmpty {
            let index = playOrder[(orderPosition + offset) % playOrder.count]
            return queue.indices.contains(index) ? queue[index] : nil
        }
        let index = (currentIndex + offset) % queue.count
        guard queue.indices.contains(index), index != currentIndex else { return nil }
        return queue[index]
    }

    private func prefetchNextThirdPartyIfNeeded(currentWasThirdParty: Bool, song: Song? = nil) {
        guard externalSourcesEnabled,
              playMode != .repeatOne,
              currentWasThirdParty || song?.isVIP == true,
              let nextSong = nextSongForPrefetch else { return }

        thirdPartyPrefetchTask?.cancel()
        let quality = NetworkAudioQuality.thirdPartyPreferred
        thirdPartyPrefetchTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.resolveThirdParty(song: nextSong, quality: quality, strict: false)
        }
    }

    private var nextSongForPrefetch: Song? {
        guard !queue.isEmpty else { return nil }
        let nextIndex: Int
        if playMode == .shuffle, !playOrder.isEmpty {
            nextIndex = playOrder[(orderPosition + 1) % playOrder.count]
        } else {
            nextIndex = (currentIndex + 1) % queue.count
        }
        guard queue.indices.contains(nextIndex), nextIndex != currentIndex else { return nil }
        return queue[nextIndex]
    }

    /// 网易云播放地址解析：按设置音质取 URL，VIP/灰色歌曲交给第三方解锁。
    private func neteaseResolve(
        song: Song,
        quality: BeansAudioQuality,
        thirdPartyQuality: ThirdPartyAudioQuality = .current,
        enableUnblock: Bool,
        strict: Bool = false
    ) async -> (String?, UnblockService.Resolved?) {
        var urlString: String?
        var resolved: UnblockService.Resolved?
        let infos = try? await NetEaseAPI.shared.songURLInfo(ids: [song.id], level: quality.level)
        var info = infos?[song.id]
        if (info?.url == nil || info?.freeTrial == true), quality != .standard {
            // 高音质拿不到时自动回落到标准音质
            let fallback = try? await NetEaseAPI.shared.songURLInfo(ids: [song.id], level: "standard")
            info = fallback?[song.id]
        }
        // 新版接口连标准档都不给地址时，改走老接口要一次（同一平台，仍属官方音源）
        if info?.url == nil || info?.freeTrial == true {
            if let legacy = try? await NetEaseAPI.shared.songURLInfoLegacy(ids: [song.id], br: 320000),
               let better = legacy[song.id], better.url != nil, better.freeTrial == false {
                info = better
            }
        }
        // 试听片段 / 无 URL 一律不直接播放，交给第三方解锁，避免"只能试听"
        if let u = info?.url, info?.freeTrial != true {
            urlString = u
        } else {
            // 把网易云的真实回答写进诊断：code=404 是无版权/无权限，freeTrial 是只给试听
            let code = info?.code ?? -999
            let reason: String
            if infos == nil {
                reason = "接口没回应"
            } else if infos?.isEmpty ?? true {
                reason = "接口没回数据（可能登录态没带上）"
            } else if info == nil {
                reason = "返回里没这首（id 不匹配）"
            } else if info?.freeTrial == true {
                reason = "只给试听片段（要会员）"
            } else if code == 404 {
                reason = "没版权/这个账号没权限(code404)"
            } else {
                reason = "没给地址(code\(code))"
            }
            PlaybackDiag.shared.log("网易云官方：\(song.name) \(reason)")
        }
        // 云盘腿：官方没给地址（没版权 / 要会员 / 只给试听）时，
        // 先看自己云盘里有没有这首。云盘里是自己传的文件，版本一定对，
        // 比第三方按歌名猜靠谱；没命中再往下走第三方。
        if urlString == nil, PlaybackNetdiskOption.enabled {
            if let disk = await CloudDiskGate.streamURL(song: song, platform: .netease, quality: quality) {
                urlString = disk
                PlaybackDiag.shared.log("网易云：官方没给，云盘命中《\(song.name)》")
            }
        }
        if urlString == nil, enableUnblock {
            resolved = await UnblockService.resolve(
                name: song.name,
                artists: song.artists,
                neteaseID: song.id,
                songSource: .netease,
                quality: thirdPartyQuality,
                strict: strict
            )
        }
        return (urlString, resolved)
    }

    /// QQ 歌曲兜底：官方失败后只走 QQ 第三方接口，不跨平台匹配同名歌曲。
    private func qqFallback(
        song: Song,
        quality _: BeansAudioQuality,
        thirdPartyQuality: ThirdPartyAudioQuality = .current,
        enableUnblock: Bool,
        strict: Bool = false,
        excludedHosts: Set<String> = []
    ) async -> (String?, UnblockService.Resolved?) {
        guard enableUnblock else {
            return (nil, nil)
        }
        let resolved = await UnblockService.resolve(
            name: song.name,
            artists: song.artists,
            // QQ 专属音源要求传数字 songId；mid 仅作为兼容接口的后备参数。
            neteaseID: song.id,
            songSource: .qq,
            qqMid: song.qqMid,
            qqMediaMid: song.qqMediaMid,
            quality: thirdPartyQuality,
            strict: strict,
            excludedHosts: excludedHosts
        )
        return (nil, resolved)
    }

    /// 酷狗兜底：官方播放失败后使用内置音源作为备选。
    private func kugouFallback(
        song: Song,
        thirdPartyQuality: ThirdPartyAudioQuality = .current,
        enableUnblock: Bool
    ) async -> UnblockService.Resolved? {
        guard enableUnblock else { return nil }
        let kugouID = song.kugouHash ?? song.kugouAlbumAudioId ?? ""
        if !kugouID.isEmpty {
            let resolved = await UnblockService.resolve(
                name: song.name,
                artists: song.artists,
                neteaseID: 0,
                songSource: .kugou,
                kugouID: kugouID,
                quality: thirdPartyQuality
            )
            if let resolved {
                return resolved
            }
        }

        let strict = shouldLockOfficialOnly(song)
        if let matched = await matchNetEaseSong(
            name: song.name,
            artists: song.artists,
            durationMS: Int(song.duration * 1000),
            strict: strict
        ) {
            let resolved = await UnblockService.resolve(
                name: matched.name,
                artists: matched.artists,
                neteaseID: matched.id,
                songSource: .netease,
                quality: thirdPartyQuality,
                strict: strict
            )
            return resolved
        }

        return nil
    }

    /// 不再按歌手硬拦截跨平台兜底，避免 QQ 官方失败后把可播的网易云链路一并阻断。
    private func shouldLockOfficialOnly(_ song: Song) -> Bool {
        false
    }

    /// 在网易云按 歌名+歌手 匹配同名歌曲（QQ vkey 失败时的免费播放兜底）
    private func matchNetEaseSong(name: String, artists: String, durationMS: Int, strict: Bool = false) async -> Song? {
        let keyword = ([name, artists].filter { !$0.isEmpty }).joined(separator: " ")
        guard !keyword.isEmpty,
              let results = try? await NetEaseAPI.shared.search(keyword: keyword, limit: 8),
              !results.isEmpty else { return nil }
        let target = Double(durationMS) / 1000.0
        let artistTokens = artists.lowercased().split(whereSeparator: { $0 == " " || $0 == "/" || $0 == "&" }).map(String.init)
        // 优先：歌手匹配 + 时长接近（兼容 Jay Chou 别名）
        if let hit = results.first(where: { song in
            let durOK = abs(song.duration - target) < 12
            let songArtists = song.artists.lowercased()
            let artistOK = artistTokens.contains { !$0.isEmpty && songArtists.contains($0) }
                || (songArtists.contains("周杰伦") && artists.lowercased().contains("jay chou"))
            return durOK && artistOK
        }) { return hit }
        // 严格模式（周杰伦等版权歌手）：找不到原唱直接放弃，绝不返回翻唱
        if strict { return nil }
        // 其次：仅时长接近（必须足够接近才用，避免张冠李戴）
        if let hit = results.min(by: { abs($0.duration - target) < abs($1.duration - target) }),
           abs(hit.duration - target) < 20 {
            return hit
        }
        // 找不到可靠匹配：宁可播放失败，也不播放错误歌曲
        return nil
    }

    /// 仅在高音质地址已经交给 AVPlayer 但实际无法打开时回退标准音质。
    /// 这样正常账号仍优先使用高音质，兼容部分旧系统或账号返回的不可解码资源。
    @discardableResult
    private func retryKugouAtStandardIfNeeded(error _: Error?) -> Bool {
        guard let song = currentSong,
              song.source == .kugou,
              PlaybackSourcePreference.effective != .thirdParty,
              NetworkAudioQuality.officialPreferred != .standard,
              kugouStandardFallbackSongKey != song.identityKey else { return false }
        kugouStandardFallbackSongKey = song.identityKey
        let resume = progress
        loadCurrent(resumeAt: resume, forceKugouStandard: true)
        return true
    }

    /// 播起来之后再核一次：实际音频比这首歌短一大截，就是拿到了几十秒的试听片段
    /// （酷我这类没会员的账号很常见，前面还会带一句口播）。这种直接换源，别让它当整首播。
    @discardableResult
    private func handlePreviewPieceIfNeeded(
        item: AVPlayerItem,
        song: Song,
        isThirdParty: Bool,
        host: String?
    ) -> Bool {
        let actual = item.duration.seconds
        guard actual.isFinite, actual > 0, song.duration > 60 else { return false }
        let looksLikePreview = actual < 45 || actual < song.duration * 0.5
        guard looksLikePreview else { return false }
        if previewRetryKey != song.identityKey {
            previewRetryKey = song.identityKey
            previewRetryCount = 0
        }
        guard previewRetryCount < 2 else {
            PlaybackDiag.shared.log("只有 \(Int(actual)) 秒试听片段，换过两轮还是，直接放弃这首")
            finishUnrecoverablePlaybackFailure(song: song, reason: "只拿到试听片段")
            return true
        }
        previewRetryCount += 1
        PlaybackDiag.shared.log("播放内容只有 \(Int(actual)) 秒（这首 \(Int(song.duration)) 秒），是试听片段，换源")
        if isThirdParty, retryThirdPartyIfNeeded(excludingHost: host) { return true }
        if !isThirdParty, fallbackOfficialToThirdPartyIfNeeded() { return true }
        return false
    }

    private func retryThirdPartyIfNeeded(excludingHost: String? = nil) -> Bool {
        guard PlaybackSourcePreference.effective != .official else { return false }
        guard let song = currentSong,
              externalSourcesEnabled else { return false }
        if playbackRecoveryInFlightSongKey == song.identityKey {
            return true
        }

        let generation = loadGeneration
        let resume = progress
        let strict = shouldLockOfficialOnly(song)
        let currentQuality = activeThirdPartyQuality ?? NetworkAudioQuality.thirdPartyPreferred
        let attempted = attemptedThirdPartyQualitiesBySong[song.identityKey] ?? []
        // 音质降级链走完后，仍然允许"换一条地址/换一个音源"再试，
        // 由下面的 excludedHosts 上限控制次数，避免无限重试。
        let nextQuality = currentQuality.fallbackChain.first(where: {
            !attempted.contains($0.rawValue)
        })
        let thirdPartyQuality = nextQuality ?? currentQuality
        if let nextQuality {
            attemptedThirdPartyQualitiesBySong[song.identityKey, default: []].insert(nextQuality.rawValue)
        } else {
            attemptedThirdPartyQualitiesBySong[song.identityKey] = currentQuality.fallbackChain
                .reduce(into: Set<String>()) { $0.insert($1.rawValue) }
        }
        var excludedHosts = thirdPartyRetryExcludedHostsBySong[song.identityKey] ?? []
        if let excludingHost, !excludingHost.isEmpty {
            excludedHosts.insert(excludingHost.lowercased())
        }
        guard excludedHosts.count <= 6 else {
            return false
        }
        thirdPartyRetryExcludedHostsBySong[song.identityKey] = excludedHosts
        playbackRecoveryInFlightSongKey = song.identityKey
        let excludedHostsForRetry = excludedHosts
        Task {
            let resolved = await self.resolveThirdParty(
                song: song,
                quality: thirdPartyQuality,
                strict: strict,
                excludedHosts: excludedHostsForRetry
            )
            await MainActor.run {
                guard generation == self.loadGeneration,
                      self.currentSong?.identityKey == song.identityKey else {
                    if self.playbackRecoveryInFlightSongKey == song.identityKey {
                        self.playbackRecoveryInFlightSongKey = nil
                    }
                    return
                }
                self.playbackRecoveryInFlightSongKey = nil
                if let resolved {
                    let notice = self.thirdPartyVIPNotice(for: song, sourceTitle: resolved.sourceTitle)
                    self.setupPlayer(
                        url: resolved.url,
                        thirdPartyVIPNotice: notice,
                        resumeAt: resume,
                        isThirdParty: true,
                        thirdPartyQuality: resolved.quality,
                        sourceName: resolved.sourceTitle,
                        thirdPartySourceID: resolved.sourceID
                    )
                } else {
                    if self.retryThirdPartyIfNeeded() { return }
                    self.finishUnrecoverablePlaybackFailure(song: song, reason: "第三方播放地址重试失败")
                }
            }
        }
        return true
    }

    @discardableResult
    private func retryQQOfficialIfNeeded() -> Bool {
        guard let song = currentSong,
              song.source == .qq,
              PlaybackSourcePreference.effective != .thirdParty,
              let qqMid = song.qqMid,
              !qqMid.isEmpty else { return false }
        if playbackRecoveryInFlightSongKey == song.identityKey {
            return true
        }

        let officialBRs = ["F000", "M800", "M500", "C400"]
        let attempted = attemptedQQOfficialBRsBySong[song.identityKey] ?? []
        guard let nextBR = officialBRs.first(where: { !attempted.contains($0) }) else {
            return false
        }
        attemptedQQOfficialBRsBySong[song.identityKey, default: []].insert(nextBR)
        playbackRecoveryInFlightSongKey = song.identityKey
        let generation = loadGeneration
        let resume = progress
        Task {
            let urlString = try? await QQMusicAPI.shared.songURL(
                songmid: qqMid,
                mediaMid: song.qqMediaMid,
                br: nextBR
            )
            await MainActor.run {
                guard generation == self.loadGeneration,
                      self.currentSong?.identityKey == song.identityKey else {
                    if self.playbackRecoveryInFlightSongKey == song.identityKey {
                        self.playbackRecoveryInFlightSongKey = nil
                    }
                    return
                }
                self.playbackRecoveryInFlightSongKey = nil
                if let urlString, let url = URL(string: urlString) {
                    self.setupPlayer(
                        url: url,
                        resumeAt: resume,
                        qqOfficialBR: nextBR
                    )
                    return
                }
                if self.retryQQOfficialIfNeeded() { return }
                if self.fallbackQQToThirdPartyIfNeeded() { return }
                self.finishUnrecoverablePlaybackFailure(song: song, reason: "QQ 官方音质均不可播放")
            }
        }
        return true
    }

    @discardableResult
    /// 官方地址卡住一直转圈：只要不是「只用官方」，就直接换第三方音源重播，
    /// 不要一直干等。同一首歌只自动换一次，避免来回切。
    private func fallbackOfficialToThirdPartyIfNeeded() -> Bool {
        guard let song = currentSong,
              song.localFilePath == nil,
              song.source != .qq,
              PlaybackSourcePreference.effective != .official,
              externalSourcesEnabled,
              officialThirdPartyFallbackSongKey != song.identityKey else { return false }
        if playbackRecoveryInFlightSongKey == song.identityKey { return true }

        officialThirdPartyFallbackSongKey = song.identityKey
        playbackRecoveryInFlightSongKey = song.identityKey
        let generation = loadGeneration
        let resume = progress
        let strict = shouldLockOfficialOnly(song)
        let thirdPartyQuality = NetworkAudioQuality.thirdPartyPreferred
        PlaybackDiag.shared.log("官方地址长时间没出声，自动换第三方音源：\(song.name)")
        Task {
            let resolved = await self.resolveThirdParty(
                song: song,
                quality: thirdPartyQuality,
                strict: strict
            )
            await MainActor.run {
                guard generation == self.loadGeneration,
                      self.currentSong?.identityKey == song.identityKey else {
                    if self.playbackRecoveryInFlightSongKey == song.identityKey {
                        self.playbackRecoveryInFlightSongKey = nil
                    }
                    return
                }
                self.playbackRecoveryInFlightSongKey = nil
                if let resolved {
                    let notice = self.thirdPartyVIPNotice(for: song, sourceTitle: resolved.sourceTitle)
                    self.setupPlayer(
                        url: resolved.url,
                        thirdPartyVIPNotice: notice,
                        resumeAt: resume,
                        isThirdParty: true,
                        thirdPartyQuality: resolved.quality,
                        sourceName: resolved.sourceTitle,
                        thirdPartySourceID: resolved.sourceID
                    )
                } else {
                    self.finishUnrecoverablePlaybackFailure(
                        song: song,
                        reason: "官方音源一直没响应，第三方也没解析到地址"
                    )
                }
            }
        }
        return true
    }

    private func fallbackQQToThirdPartyIfNeeded() -> Bool {
        guard let song = currentSong,
              song.source == .qq,
              let qqMid = song.qqMid,
              !qqMid.isEmpty,
              qqThirdPartyFallbackSongKey != song.identityKey,
              externalSourcesEnabled else { return false }
        if playbackRecoveryInFlightSongKey == song.identityKey {
            return true
        }

        qqThirdPartyFallbackSongKey = song.identityKey
        playbackRecoveryInFlightSongKey = song.identityKey
        let generation = loadGeneration
        let resume = progress
        let strict = shouldLockOfficialOnly(song)
        let thirdPartyQuality = NetworkAudioQuality.thirdPartyPreferred
        Task {
            let (_, resolved) = await self.qqFallback(
                song: song,
                quality: NetworkAudioQuality.officialPreferred,
                thirdPartyQuality: thirdPartyQuality,
                enableUnblock: true,
                strict: strict
            )
            await MainActor.run {
                guard generation == self.loadGeneration,
                      self.currentSong?.identityKey == song.identityKey else {
                    if self.playbackRecoveryInFlightSongKey == song.identityKey {
                        self.playbackRecoveryInFlightSongKey = nil
                    }
                    return
                }
                self.playbackRecoveryInFlightSongKey = nil
                if let resolved {
                    let notice = self.thirdPartyVIPNotice(for: song, sourceTitle: resolved.sourceTitle)
                    self.setupPlayer(
                        url: resolved.url,
                        thirdPartyVIPNotice: notice,
                        resumeAt: resume,
                        isThirdParty: true,
                        thirdPartyQuality: resolved.quality,
                        sourceName: resolved.sourceTitle,
                        thirdPartySourceID: resolved.sourceID
                    )
                } else {
                    self.finishUnrecoverablePlaybackFailure(song: song, reason: "QQ 第三方解析失败")
                }
            }
        }
        return true
    }

    /// 网盘兜底：本机索引里找同名同歌手的那首，取到地址就播
    private func netdiskAudioFallback(song: Song) async -> (url: URL, cookie: String?)? {
        guard PlaybackNetdiskOption.enabled else { return nil }
        guard let file = await NetdiskAudioMatcher.find(song: song) else { return nil }
        return await NetdiskAudioMatcher.playableURL(for: file)
    }

    private func setupPlayer(
        url: URL,
        thirdPartyVIPNotice: ThirdPartyVIPNotice? = nil,
        resumeAt: Double = 0,
        autoplay: Bool = true,
        isThirdParty: Bool = false,
        thirdPartyQuality: ThirdPartyAudioQuality? = nil,
        qqOfficialBR: String? = nil,
        attemptedQQOfficialBRs: [String] = [],
        sourceName: String? = nil,
        thirdPartySourceID: String? = nil
    ) {
        guard ensurePlaybackAllowed(), let loadedSong = currentSong else { return }
        isResolvingSource = false
        if isThirdParty {
            let quality = thirdPartyQuality ?? NetworkAudioQuality.thirdPartyPreferred
            activeSourceName = sourceName ?? "第三方音源"
            activeSourceID = thirdPartySourceID
            PlaybackDiag.shared.log("开始播放：音源「\(activeSourceName ?? "")」音质=\(quality.rawValue)")
            activeThirdPartyQuality = quality
            activeQQOfficialBR = nil
            if let songKey = currentSong?.identityKey {
                attemptedThirdPartyQualitiesBySong[songKey, default: []].insert(quality.rawValue)
            }
        } else {
            activeSourceName = nil
            activeSourceID = nil
            activeThirdPartyQuality = nil
            activeQQOfficialBR = qqOfficialBR
            if let songKey = currentSong?.identityKey, !attemptedQQOfficialBRs.isEmpty {
                attemptedQQOfficialBRsBySong[songKey, default: []].formUnion(attemptedQQOfficialBRs)
            }
        }
        prepareForSystemPlayback()
        configureAudioSession()
        currentPlaybackHost = url.host?.lowercased()
        didCheckWrongMatch = false
        actualItemDuration = 0
        UIApplication.shared.beginReceivingRemoteControlEvents()
        removeCurrentObservers()
        // 换歌了：把上一首没下完的边播边存停掉，已下的部分留成续传数据
        AudioMirrorStore.shared.stop(saveResume: true)
        pendingThirdPartyVIPNotice = thirdPartyVIPNotice
        // QQ CDN 地址需要基础请求头；第三方地址也可能落在
        // ptqqmusic.gitv.tv / aqqmusic.tc.qq.com 等 QQ CDN 域名。
        // 这些地址在低系统上如果缺少 Referer/Cookie，常见表现是先进入
        // playing，随后以 AVFoundation -11849 失败。
        let item: AVPlayerItem
        var playbackHeaders: [String: String] = [:]
        let netdiskCookie = pendingNetdiskCookie
        pendingNetdiskCookie = nil
        if url.host?.contains("weiyun.com") == true {
            // 微云直链要带 FTN5K cookie，还得补 UA：直接丢给播放器会被 CDN 拒
            var headers = NetdiskConfigStore.shared.snapshot.headers(defaultUA: XunleiClient.webUA)
            if let netdiskCookie, !netdiskCookie.isEmpty { headers["Cookie"] = netdiskCookie }
            let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
            let asset = NetdiskStreamProxy.shared.makeAsset(url: url, fileExtension: ext, headers: headers)
            item = AVPlayerItem(asset: asset)
        } else if isQQAudioHost(url.host) {
            playbackHeaders = [
                "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0",
                "Referer": "https://y.qq.com/",
            ]
            let cookie = QQMusicAuth.shared.cookieHeader
            if !cookie.isEmpty {
                playbackHeaders["Cookie"] = cookie
            }
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": playbackHeaders
            ])
            item = AVPlayerItem(asset: asset)
        } else if url.host?.contains("kugou.com") == true || url.host?.contains("kgimg.com") == true {
            playbackHeaders = [
                "User-Agent": "Android15-1070-11440-46-0-DiscoveryDRADProtocol-wifi",
                "Referer": "https://www.kugou.com/",
            ]
            let cookie = KugouMusicAuth.shared.cookieHeader
            if !cookie.isEmpty { playbackHeaders["Cookie"] = cookie }
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": playbackHeaders
            ])
            item = AVPlayerItem(asset: asset)
        } else if isBilibiliAudioHost(url.host) {
            playbackHeaders = [:]
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": playbackHeaders
            ])
            item = AVPlayerItem(asset: asset)
        } else {
            // 第三方源基本都在意 UA：裸请求很常见的结果就是被 CDN 当成爬虫，
            // 返回 403 或空包，播放器就一直转圈 —— 而同一个地址用带 UA 的
            // 下载器却能下成功。这里统一补上 iPhone UA，别再让地址白解析。
            playbackHeaders = PlayerManager.streamingRequestHeaders
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": playbackHeaders
            ])
            item = AVPlayerItem(asset: asset)
        }
        let player = AVPlayer(playerItem: item)
        // QQ CDN 返回的首包较小，避免 AVPlayer 为了预缓冲过久而表现为
        // “点击后没反应”；真正不可播放时仍由 item 失败回调触发音质降级。
        player.automaticallyWaitsToMinimizeStalling = false
        player.volume = fadeEnabled ? 0 : Float(softwareVolume)
        player.rate = Float(rate)
        self.player = player
        configureEqualizer(for: item)
        playbackConfirmed = false
        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            self.performOnMain { [weak self] in
                guard let self,
                      self.player === player,
                      self.currentSong?.identityKey == loadedSong.identityKey else { return }
                if item.status == .readyToPlay { return }
                guard item.status == .failed else { return }
                if isThirdParty && self.retryThirdPartyIfNeeded(excludingHost: url.host) { return }
                if !isThirdParty && self.retryQQOfficialIfNeeded() { return }
                if !isThirdParty && self.fallbackQQToThirdPartyIfNeeded() { return }
                if self.retryKugouAtStandardIfNeeded(error: item.error) { return }
                let reason = false
                    ? "B站音频加载失败（\((item.error as NSError?)?.code ?? 0)），请检查网络或稍后重试"
                    : "AVPlayerItem 加载失败"
                self.finishUnrecoverablePlaybackFailure(song: loadedSong, reason: reason)
            }
        }
        timeControlStatusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            guard let self else { return }
            self.performOnMain { [weak self] in
                guard let self, self.player === player else { return }
                if player.timeControlStatus == .paused, self.isPlaying {
                    if self.applicationIsInBackground,
                       item.status == .readyToPlay {
                        // iOS 26.x can pause an AVPlayer while the app is being
                        // suspended without delivering a complete interruption
                        // sequence. Keep the user's playback intent and retry
                        // after the background audio session has settled.
                        self.rememberAudioPlaybackIntent()
                        self.isPlaying = false
                        self.stopListeningSegment()
                        self.refreshNowPlayingOwnership()
                        self.scheduleAudioRecovery(reason: "后台播放器暂停", delay: 0.25)
                    } else if self.mixesWithOthers,
                       item.status == .readyToPlay {
                        // 某些外部音频只会让 AVPlayer 暂停，不会发出完整的 interruption
                        // 通知；保留播放意图，等系统音频会话释放后自动恢复。
                        self.rememberAudioPlaybackIntent()
                        self.isPlaying = false
                        self.stopListeningSegment()
                        self.refreshNowPlayingOwnership()
                        self.scheduleAudioRecovery(reason: "外部音频暂停播放器", delay: 0.25)
                    } else if self.audioLossInProgress {
                        self.isPlaying = false
                        self.stopListeningSegment()
                        self.refreshNowPlayingOwnership()
                    }
                }
                if player.timeControlStatus == .playing, self.audioLossInProgress {
                    self.isPlaying = true
                    self.startListeningSegment()
                }
                if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                    self.isBuffering = true
                    self.playbackStallWorkItem?.cancel()
                    let stall = DispatchWorkItem { [weak self, weak player, weak item] in
                        guard let self,
                              let player,
                              let item,
                              self.player === player,
                              player.currentItem === item,
                              self.currentSong?.identityKey == loadedSong.identityKey,
                              player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                              !self.playbackConfirmed else { return }
                                if isThirdParty && self.retryThirdPartyIfNeeded(excludingHost: url.host) { return }
                        if !isThirdParty && self.retryQQOfficialIfNeeded() { return }
                        if !isThirdParty && self.fallbackQQToThirdPartyIfNeeded() { return }
                        if !isThirdParty && self.fallbackOfficialToThirdPartyIfNeeded() { return }
                        if self.retryKugouAtStandardIfNeeded(error: item.error) { return }
                        self.finishUnrecoverablePlaybackFailure(
                            song: loadedSong,
                            reason: "播放地址长时间未响应"
                        )
                    }
                    self.playbackStallWorkItem = stall
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: stall)
                    return
                }
                self.playbackStallWorkItem?.cancel()
                self.playbackStallWorkItem = nil
                guard player.timeControlStatus == .playing, !self.playbackConfirmed else { return }
                self.playbackConfirmationWorkItem?.cancel()
                let confirmation = DispatchWorkItem { [weak self, weak player, weak item] in
                    guard let self,
                          let player,
                          let item,
                          self.player === player,
                          player.currentItem === item,
                          player.timeControlStatus == .playing,
                          item.status == .readyToPlay,
                          !self.playbackConfirmed else { return }
                    self.playbackConfirmed = true
                    self.consecutivePlaybackFailures = 0
                    self.showPendingThirdPartyVIPNoticeIfNeeded()
                    if self.handlePreviewPieceIfNeeded(
                        item: item,
                        song: loadedSong,
                        isThirdParty: isThirdParty,
                        host: url.host
                    ) { return }
                }
                self.playbackConfirmationWorkItem = confirmation
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: confirmation)
            }
        }
        if resumeAt > 0.5 {
            let seekTime = CMTime(seconds: resumeAt, preferredTimescale: 600)
            player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero)
            progress = resumeAt
        }
        guard autoplay else {
            isBuffering = false
            loadFailed = false
            refreshNowPlayingOwnership()
            return
        }
        player.playImmediately(atRate: Float(rate))
        isPlaying = true
        startFadeIn()
        startListeningSegment()
        isBuffering = false
        loadFailed = false
        startAudioSessionWatchdogIfNeeded()
        // 修复：播放次数原先在 loadCurrent 里预计数，URL 加载失败/手动重试也会 +1，
        // 导致统计异常；改为真正开始播放时计数，且同一首歌同一会话只计一次。
        if let song = currentSong, lastCountedSongID != song.identityKey {
            bumpPlayCount(song)
            lastCountedSongID = song.identityKey
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self, let player = self.player else { return }
            if time.seconds.isFinite {
                self.recordListeningProgress(at: time.seconds, player: player)
                self.lyricProgress = time.seconds
                if abs(time.seconds - self.lastPublishedProgress) >= 0.18 {
                    self.lastPublishedProgress = time.seconds
                    self.progress = time.seconds
                    if abs(time.seconds - self.lastPersistedProgress) >= 5.0 {
                        self.lastPersistedProgress = time.seconds
                        self.savePersistedPlaybackState()
                    }
                }
                // 其他音频 App 播放时可能会覆盖系统唯一的 Now Playing 信息。
                // 混音模式下定期重发轻量状态，让 Beans 继续保持锁屏/灵动岛控制权。
                let uptime = ProcessInfo.processInfo.systemUptime
                if self.isPlaying,
                   self.mixesWithOthers,
                   uptime - self.lastNowPlayingRefreshUptime >= 0.6 {
                    self.lastNowPlayingRefreshUptime = uptime
                    self.refreshNowPlayingOwnership()
                }
            }
            if let itemDuration = player.currentItem?.duration, itemDuration.isNumeric {
                let seconds = itemDuration.seconds
                if seconds.isFinite, abs(seconds - self.duration) > 0.25 {
                    self.duration = seconds
                }
                if seconds.isFinite, seconds > 5 {
                    self.actualItemDuration = seconds
                }
            }
            self.checkWrongMatchIfNeeded()
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            if waiting != self.isBuffering {
                self.isBuffering = waiting
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.stopAfterCurrentSong {
                self.stopAfterCurrentSong = false
                self.pausePlayback()
            } else if self.playMode == .repeatOne {
                self.restartCurrent()
            } else if self.playMode == .sequential,
                      self.currentIndex >= self.queue.count - 1 {
                self.isPlaying = false
                self.stopListeningSegment()
                self.stopAudioSessionWatchdog()
                self.updateNowPlaying()
            } else {
                self.advance()
                self.loadCurrent()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self,
                  self.player?.currentItem === item,
                  self.currentSong?.identityKey == loadedSong.identityKey else { return }
            if !isThirdParty && self.retryQQOfficialIfNeeded() { return }
            if !isThirdParty && self.fallbackQQToThirdPartyIfNeeded() { return }
            if isThirdParty && self.retryThirdPartyIfNeeded(excludingHost: url.host) { return }
            if self.retryKugouAtStandardIfNeeded(error: item.error) { return }
            self.finishUnrecoverablePlaybackFailure(song: loadedSong, reason: "播放中断失败")
        }
        updateNowPlaying()
        startUpcomingPreload()
    }

    /// 第三方音源是按歌名/歌手猜的，偶尔会给出同名的别的版本。
    /// 播放起来后拿真实时长和歌曲自带的时长比一下，差太多就换一个音源，
    /// 免得用户整首听完才发现「歌名和歌对不上」。
    private func checkWrongMatchIfNeeded() {
        guard !didCheckWrongMatch else { return }
        guard activeThirdPartyQuality != nil else { return }
        guard let song = currentSong, song.duration > 45 else { return }
        // 以前要播满 2 秒才判，现在 0.4 秒就判：错的版本最多响一下就被换掉
        guard progress >= 0.4, actualItemDuration > 5 else { return }
        didCheckWrongMatch = true
        let diff = abs(actualItemDuration - song.duration)
        guard diff > 20 else { return }
        PlaybackDiag.shared.log(
            "疑似匹配错版本：\(song.name) - \(song.artists) 列表时长 \(Int(song.duration))s，实际播放 \(Int(actualItemDuration))s，音源=\(activeSourceName ?? "")"
        )
        // 这个音源给了错版本，记一笔，之后它排后面
        UnblockService.noteWrongMatch(id: activeSourceID ?? "")
        if retryThirdPartyIfNeeded(excludingHost: currentPlaybackHost) {
            Task { @MainActor in
                ToastCenter.shared.show("这首歌匹配到的版本不对，正在换一个音源")
            }
        }
    }

    private func performOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func finishUnrecoverablePlaybackFailure(
        song: Song?,
        reason: String,
        message: String? = nil
    ) {
        isResolvingSource = false
        PlaybackDiag.shared.log("播放失败：\(song?.name ?? "?") 原因=\(reason)")
        // 缓存文件坏了就删掉，下一次重新找音源，别一直卡在同一个坏文件上
        if let song, song.localFilePath == nil {
            AudioPlaybackCache.remove(key: AudioPlaybackCache.key(song: song, variant: AudioPlaybackCache.variantTag()))
        }
        guard let failedSong = song,
              currentSong?.identityKey == failedSong.identityKey,
              finalizedFailureSongKey != failedSong.identityKey else {
            loadFailed = true
            isBuffering = false
            isPlaying = false
            stopListeningSegment()
            stopAudioSessionWatchdog()
            return
        }
        if attemptCrossPlatformFallbackIfNeeded(for: failedSong, reason: reason) {
            loadFailed = false
            isBuffering = true
            isPlaying = false
            stopListeningSegment()
            stopAudioSessionWatchdog()
            return
        }
        loadFailed = true
        isBuffering = false
        isPlaying = false
        stopListeningSegment()
        stopAudioSessionWatchdog()
        finalizedFailureSongKey = failedSong.identityKey
        consecutivePlaybackFailures += 1
        let hitFailureLimit = consecutivePlaybackFailures >= maxConsecutivePlaybackFailures
        let shouldAutoSkip = (defaults.object(forKey: autoSkipOnFailureKey) as? Bool ?? true) && !hitFailureLimit
        if hitFailureLimit {
            PlaybackDiag.shared.log("连着 \(consecutivePlaybackFailures) 首都没播成，停止自动切歌")
        }
        let failureMessage: String
        if shouldAutoSkip && queue.count > 1 {
            failureMessage = beansLocalized(
                "播放失败：\(playbackFailureMessage(for: failedSong, reason: reason))，已自动切换到下一首",
                "Playback failed: \(playbackFailureMessage(for: failedSong, reason: reason, english: true)). Switched to the next song automatically."
            )
        } else {
            failureMessage = message ?? beansLocalized(
                "播放失败：\(playbackFailureMessage(for: failedSong, reason: reason))",
                "Playback failed: \(playbackFailureMessage(for: failedSong, reason: reason, english: true))"
            )
        }
        let officialHint = PlaybackSourcePreference.effective == .official
            ? beansLocalized(
                "（这个平台可能没有这首歌的播放权限，需要会员；可以改成自动或第三方）",
                " (This platform may not have playback rights for this song. Try Auto or Third-party.)"
            )
            : ""
        let shownMessage = hitFailureLimit
            ? beansLocalized(
                "连着 \(consecutivePlaybackFailures) 首都播放失败，已经停下来，不再自动切歌",
                "The last \(consecutivePlaybackFailures) songs all failed to play. Auto skip stopped."
            )
            : failureMessage + officialHint
        Task { @MainActor in
            ToastCenter.shared.show(shownMessage, duration: 3)
        }
        guard shouldAutoSkip, queue.count > 1 else { return }
        let failedSongKey = failedSong.identityKey
        let failedGeneration = loadGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.loadGeneration == failedGeneration,
                  self.currentSong?.identityKey == failedSongKey,
                  self.finalizedFailureSongKey == failedSongKey else {
                return
            }
            self.failureAutoSkipWorkItem = nil
            self.next(manual: false)
        }
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    /// 当前平台播放失败时，匹配其它目录平台的同一录音并重新走完整播放链。
    /// 这样会优先遵循用户的官方/第三方播放来源设置；只接受标题、歌手和时长均匹配的结果，避免播放到翻唱或不同版本。
    @discardableResult
    private func attemptCrossPlatformFallbackIfNeeded(for song: Song, reason: String) -> Bool {
        // 指定「官方」或「第三方」时都不跨平台乱换，只有自动模式才找别的平台
        guard PlaybackSourcePreference.effective == .automatic else { return false }
        // General Bilibili videos are not music catalog recordings; searching
        // other platforms by a video's title/UP name can play unrelated content.
        guard song.source != .bilibili, song.source != .webdav else { return false }
        let enabled = defaults.object(forKey: Self.autoCrossPlatformFallbackKey) as? Bool ?? true
        guard enabled,
              crossPlatformFallbackInFlightSongKey != song.identityKey else { return false }

        if crossPlatformFallbackOriginKey == nil {
            crossPlatformFallbackOriginKey = song.identityKey
            crossPlatformFallbackTriedSources = [song.source.rawValue]
        } else {
            crossPlatformFallbackTriedSources.insert(song.source.rawValue)
        }

        let sources = SongSource.allCases.filter {
            $0 != song.source && $0 != .webdav
                && !crossPlatformFallbackTriedSources.contains($0.rawValue)
        }
        guard !sources.isEmpty else { return false }

        let generation = loadGeneration
        let resume = progress
        let songKey = song.identityKey
        crossPlatformFallbackInFlightSongKey = songKey
        Task { @MainActor in
            ToastCenter.shared.show("当前平台无法播放，正在查找其它平台的同一歌曲", duration: 2)
        }
        Task { [weak self] in
            guard let self else { return }
            var replacement: Song?
            for source in sources {
                guard !Task.isCancelled else { return }
                self.crossPlatformFallbackTriedSources.insert(source.rawValue)
                if let candidate = await self.matchingSong(song, on: source) {
                    replacement = candidate
                    break
                }
            }

            await MainActor.run {
                guard generation == self.loadGeneration,
                      self.currentSong?.identityKey == songKey else { return }
                self.crossPlatformFallbackInFlightSongKey = nil
                guard let replacement,
                      self.queue.indices.contains(self.currentIndex) else {
                    self.finishUnrecoverablePlaybackFailure(song: song, reason: reason)
                    return
                }
                self.queue[self.currentIndex] = replacement
                self.crossPlatformFallbackTriedSources.insert(replacement.source.rawValue)
                ToastCenter.shared.show("当前平台无法播放，已切换到\(self.platformName(for: replacement.source))继续尝试", duration: 3)
                // 不能只将候选曲目交给第三方解析：当用户选择官方播放，或其他平台
                // 本身可正常返回地址时，也应能完成兜底播放。
                self.loadCurrent(resumeAt: resume)
            }
        }
        return true
    }

    private func matchingSong(_ sourceSong: Song, on source: SongSource) async -> Song? {
        let keyword = [sourceSong.name, sourceSong.artists]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return nil }

        let candidates: [Song]
        switch source {
        case .netease:
            candidates = (try? await NetEaseAPI.shared.search(keyword: keyword, limit: 12)) ?? []
        case .qq:
            candidates = (try? await QQMusicAPI.shared.searchSongs(keyword: keyword, limit: 12)) ?? []
        case .kugou:
            candidates = (try? await KugouMusicAPI.shared.searchSongs(keyword: keyword, limit: 12)) ?? []
        case .kuwo:
            candidates = (try? await AdditionalCatalogSearchAPI.searchKuwo(keyword: keyword, limit: 12)) ?? []
        case .migu:
            candidates = (try? await AdditionalCatalogSearchAPI.searchMigu(keyword: keyword, limit: 12)) ?? []
        case .qishui:
            candidates = []
        case .bilibili:
            candidates = []
        case .webdav: candidates = []
        }
        return bestMatchingSong(for: sourceSong, in: candidates)
    }

    private func bestMatchingSong(for source: Song, in candidates: [Song]) -> Song? {
        let title = normalizedTrackText(source.name)
        guard !title.isEmpty else { return nil }
        let sourceArtists = artistTokens(source.artists)
        return candidates.compactMap { candidate -> (Song, Int)? in
            guard normalizedTrackText(candidate.name) == title else { return nil }
            let candidateArtists = artistTokens(candidate.artists)
            guard sourceArtists.isEmpty || candidateArtists.isEmpty || !sourceArtists.isDisjoint(with: candidateArtists) else {
                return nil
            }
            let durationDifference = abs(source.duration - candidate.duration)
            guard source.duration <= 0 || candidate.duration <= 0 || durationDifference <= 12 else {
                return nil
            }
            let artistScore = sourceArtists.intersection(candidateArtists).count * 60
            return (candidate, 100 + artistScore - Int(durationDifference.rounded()))
        }
        .max { $0.1 < $1.1 }?
        .0
    }

    private func normalizedTrackText(_ value: String) -> String {
        var result = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        for marker in ["(live)", "（live）", "live", "(remix)", "（remix）", "remix", "(dj)", "（dj）", "dj"] {
            result = result.replacingOccurrences(of: marker, with: "", options: .caseInsensitive)
        }
        return result
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    private func artistTokens(_ value: String) -> Set<String> {
        Set(value
            .components(separatedBy: ["/", "&", "、", ",", "，", ";", "；", "\\"])
            .map(normalizedTrackText)
            .filter { !$0.isEmpty })
    }

    private func platformName(for source: SongSource) -> String {
        switch source {
        case .netease: return "网易云音乐"
        case .qq: return "QQ音乐"
        case .kugou: return "酷狗音乐"
        case .kuwo: return "酷我音乐"
        case .migu: return "咪咕音乐"
        case .qishui: return "汽水音乐"
        case .bilibili: return "哔哩哔哩"
        case .webdav: return "WebDAV"
        }
    }

    private func resetCrossPlatformFallbackState() {
        crossPlatformFallbackOriginKey = nil
        crossPlatformFallbackTriedSources.removeAll()
        crossPlatformFallbackInFlightSongKey = nil
    }

    private func playbackFailureMessage(for song: Song, reason: String, english: Bool = false) -> String {
        if song.source == .bilibili || song.source == .webdav { return reason }
        let category = playbackFailureCategory(for: song, reason: reason)
        // 汽水的独家内容（网友上传 / 独家发行）四大平台都没有，只能靠第三方音源。
        // 这种「找不到地址」不是故障，直接把原因说清楚，免得看着像软件坏了。
        if song.source == .qishui,
           category == .thirdPartyUnavailable || category == .sourceUnavailable || category == .unknown {
            return english
                ? "Qishui-exclusive track: no enabled custom source returned an address"
                : "这首是汽水独家内容，四大平台都没有，已启用的自定义音源也没解析到地址；云盘里存了同一首的话会优先播云盘那份"
        }
        if english {
            switch category {
            case .membership:
                return "this song may require a platform membership; sign in to the platform and try again"
            case .network:
                return "the source timed out or the network is unavailable; check the connection and try again"
            case .sourceUnavailable:
                return "the platform did not return a playable address"
            case .unsupportedFormat:
                return "the returned audio format is not supported on this device"
            case .thirdPartyUnavailable:
                return "all enabled custom sources failed to return a playable address"
            case .unknown:
                return "the audio address could not be loaded; try again or switch songs"
            }
        }

        switch category {
        case .membership:
            return "该歌曲可能需要平台会员，请登录平台账号后重试"
        case .network:
            return "音源请求超时或网络不可用，请检查网络后重试"
        case .sourceUnavailable:
            return "平台没有返回可播放地址"
        case .unsupportedFormat:
            return "返回的音频格式不受当前设备支持"
        case .thirdPartyUnavailable:
            return "所有已启用的自定义音源都没有返回可播放地址"
        case .unknown:
            return "音频地址加载失败，请重试或切换歌曲"
        }
    }

    private func playbackFailureCategory(for song: Song, reason: String) -> PlaybackFailureCategory {
        let normalizedReason = reason.lowercased()
        if normalizedReason.contains("长时间") || normalizedReason.contains("timeout") || normalizedReason.contains("超时") {
            return .network
        }
        if normalizedReason.contains("第三方") || normalizedReason.contains("自定义") {
            return .thirdPartyUnavailable
        }
        if normalizedReason.contains("格式") || normalizedReason.contains("解码") || normalizedReason.contains("unsupported") {
            return .unsupportedFormat
        }
        if song.isVIP && !hasMembership(for: song.source) && !externalSourcesEnabled {
            return .membership
        }
        if normalizedReason.contains("解析") || normalizedReason.contains("地址") || normalizedReason.contains("加载") {
            return .sourceUnavailable
        }
        return .unknown
    }

    private func ensurePlaybackAllowed() -> Bool {
        guard !defaults.bool(forKey: BeansBackendSettings.blockedKey) else {
            stopPlaybackIfBackendBlocked(showToast: true)
            return false
        }
        return true
    }

    /// 统一按当前歌曲平台重新解析第三方地址，失败重试时不跨平台匹配同名歌曲。
    ///
    /// 找源策略（按用户要求）：所有已启用的音源，同时向所有平台请求**同一种音质**，
    /// 谁先返回能播的地址就用谁；这一档全平台都没有，才统一下降一档
    /// （例如 320k → 128k）再让所有音源、所有平台重新并发出击。
    /// 这样同一时间只赌一种音质，不会各源各档乱抢，找源更快也更可控。
    private func resolveThirdParty(
        song: Song,
        quality: ThirdPartyAudioQuality,
        strict: Bool,
        excludedHosts: Set<String> = []
    ) async -> UnblockService.Resolved? {
        switch song.source {
        case .netease:
            return await UnblockService.resolve(
                name: song.name,
                artists: song.artists,
                neteaseID: song.id,
                songSource: .netease,
                quality: quality,
                strict: strict,
                excludedHosts: excludedHosts
            )
        case .qq:
            return await qqFallback(
                song: song,
                quality: NetworkAudioQuality.officialPreferred,
                thirdPartyQuality: quality,
                enableUnblock: true,
                strict: strict,
                excludedHosts: excludedHosts
            ).1
        case .kugou:
            let kugouID = song.kugouHash ?? song.kugouAlbumAudioId
            guard let kugouID, !kugouID.isEmpty else { return nil }
            return await UnblockService.resolve(
                name: song.name,
                artists: song.artists,
                neteaseID: 0,
                songSource: .kugou,
                kugouID: kugouID,
                quality: quality,
                excludedHosts: excludedHosts
            )
        case .kuwo, .migu:
            return await UnblockService.resolve(
                name: song.name,
                artists: song.artists,
                neteaseID: song.id,
                songSource: song.source,
                quality: quality,
                strict: strict,
                excludedHosts: excludedHosts
            )
        case .qishui:
            // 汽水自己的音频拿不到。先去云盘找同一首：云盘是她自己上传的，
            // 等于自己就有版权，命中就直接按云盘曲目取链，比第三方猜稳。
            if let cloudSong = await CloudDiskIndexStore.shared.match(title: song.name, artists: song.artists),
               let resolved = await resolveThirdParty(
                   song: cloudSong,
                   quality: quality,
                   strict: strict,
                   excludedHosts: excludedHosts
               ) {
                return resolved
            }
            // 云盘没有，交给第三方音源按「汽水 + 歌名歌手」去解析：
            // 支持汽水的脚本源（qs）能直接命中，不支持的会自然跳过。
            return await UnblockService.resolve(
                name: song.name,
                artists: song.artists,
                neteaseID: 0,
                songSource: .qishui,
                quality: quality,
                strict: strict,
                excludedHosts: excludedHosts
            )
        case .bilibili, .webdav:
            return nil
        }
    }

    private func stopPlaybackIfBackendBlocked(showToast: Bool = false) {
        guard defaults.bool(forKey: BeansBackendSettings.blockedKey) else { return }
        clearAudioRecoveryIntent()
        loadGeneration += 1
        webDAVLoadTask?.cancel()
        webDAVLoadTask = nil
        playbackConfirmationWorkItem?.cancel()
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        removeCurrentObservers()
        player = nil
        webDAVAudioLease = nil
        isPlaying = false
        isBuffering = false
        loadFailed = true
        updateNowPlaying()
        if showToast {
            Task { @MainActor in
                ToastCenter.shared.show("当前设备暂不可播放")
            }
        }
    }

    private func isQQAudioHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host.contains("qq.com")
            || host.contains("qqmusic")
            || host.contains("ptqqmusic")
    }

    private func removeCurrentObservers() {
        stopAudioSessionWatchdog()
        stopListeningSegment()
        flushListeningDuration()
        resetListeningProgress()
        if let timeObserver {
            player?.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        failureObserver = nil
        itemStatusObserver = nil
        timeControlStatusObserver = nil
        playbackConfirmationWorkItem?.cancel()
        playbackConfirmationWorkItem = nil
        failureAutoSkipWorkItem?.cancel()
        failureAutoSkipWorkItem = nil
        playbackStallWorkItem?.cancel()
        playbackStallWorkItem = nil
        playbackConfirmed = false
        pendingThirdPartyVIPNotice = nil
        lastPublishedProgress = -1
    }

    private func resetListeningProgress() {
        lastListeningProgress = nil
        lastListeningSongKey = nil
    }

    private func isBilibiliAudioHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "bilivideo.com" || host.hasSuffix(".bilivideo.com")
            || host == "bilivideo.cn" || host.hasSuffix(".bilivideo.cn")
    }

    private func startListeningSegment() {
        guard listeningSegmentStartedUptime == nil else { return }
        listeningSegmentStartedUptime = ProcessInfo.processInfo.systemUptime
    }

    private func stopListeningSegment() {
        guard let started = listeningSegmentStartedUptime else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, now - started)
        if elapsed > 0 {
            pendingListeningDuration += elapsed
        }
        listeningSegmentStartedUptime = nil
        flushListeningDuration()
    }

    private func recordListeningProgress(at playbackTime: TimeInterval, player: AVPlayer) {
        guard isPlaying,
              player.timeControlStatus == .playing else {
            stopListeningSegment()
            resetListeningProgress()
            return
        }

        startListeningSegment()
        // 统计真实播放经过的时间，而不是歌曲进度变化。这样拖动、循环、
        // 切歌和同一首歌反复测试都不会把统计值重复计算。
        if let started = listeningSegmentStartedUptime {
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(0, now - started)
            if elapsed > 0 {
                pendingListeningDuration += elapsed
                listeningSegmentStartedUptime = now
                // 听歌排行：同一首连续听，攒满 60 秒才记一次（暂停不清零，暂停期间不计时）
                if let song = currentSong {
                    recordPlayRank(song: song, elapsed: elapsed)
                }
                // 账号信息页的「累计收听 / 平台同步」也吃这份真实时长
                ListeningMeter.shared.add(elapsed)
                // 酷狗概念版「听歌领会员」也吃真实播放时长：任何平台放歌都算，
                // 打卡时优先用当前这首的酷狗曲目 ID。
                if let song = currentSong {
                    KugouConceptVipStore.shared.noteListening(
                        elapsed,
                        mixsongid: Int(song.kugouAlbumAudioId ?? "") ?? 0
                    )
                } else {
                    KugouConceptVipStore.shared.noteListening(elapsed)
                }
            }
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        if uptime - lastListeningPublishUptime >= 15 {
            flushListeningDuration()
        }
    }

    private func flushListeningDuration() {
        guard pendingListeningDuration > 0 else { return }
        listeningDuration += pendingListeningDuration
        pendingListeningDuration = 0
        let value = max(0, listeningDuration)
        defaults.set(value, forKey: Self.listeningDurationKey)
        lastListeningPublishUptime = ProcessInfo.processInfo.systemUptime
    }

    /// 均衡器通过 AVAudioMix 的音频处理 tap 工作，不改动 URL、队列或播放器状态。
    /// 曲目切换和开关均复用这里的挂载流程，避免让网络请求跑到主线程。
    private func applyEqualizerToCurrentItem() {
        guard let item = player?.currentItem else { return }
        configureEqualizer(for: item)
    }

    private func configureEqualizer(for item: AVPlayerItem) {
        guard BeansEqualizer.shared.isEnabled else {
            item.audioMix = nil
            return
        }

        let asset = item.asset
        asset.loadValuesAsynchronously(forKeys: ["tracks"]) { [weak self, weak item, weak asset] in
            guard let self, let item, let asset else { return }
            var error: NSError?
            guard asset.statusOfValue(forKey: "tracks", error: &error) == .loaded,
                  let track = asset.tracks(withMediaType: .audio).first,
                  let mix = BeansEqualizer.shared.makeAudioMix(for: track) else {
                return
            }
            self.performOnMain { [weak self, weak item] in
                guard let self,
                      let item,
                      self.player?.currentItem === item,
                      BeansEqualizer.shared.isEnabled else { return }
                item.audioMix = mix
            }
        }
    }

    private func thirdPartyVIPNotice(for song: Song, sourceTitle: String) -> ThirdPartyVIPNotice? {
        guard song.isVIP else { return nil }
        guard defaults.object(forKey: thirdPartyVIPNoticeKey) as? Bool ?? true else { return nil }
        guard !hasMembership(for: song.source) else { return nil }
        let sourceName = sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = sourceName.isEmpty ? "第三方音源" : "第三方音源「\(sourceName)」"
        return ThirdPartyVIPNotice(
            songKey: song.identityKey,
            message: "当前账号未识别到对应会员，《\(song.name)》已通过\(suffix)播放"
        )
    }

    private func showPendingThirdPartyVIPNoticeIfNeeded() {
        guard let notice = pendingThirdPartyVIPNotice else { return }
        guard currentSong?.identityKey == notice.songKey else {
            pendingThirdPartyVIPNotice = nil
            return
        }
        guard defaults.object(forKey: thirdPartyVIPNoticeKey) as? Bool ?? true else {
            pendingThirdPartyVIPNotice = nil
            return
        }
        Task { @MainActor in
            ToastCenter.shared.show(notice.message)
        }
        pendingThirdPartyVIPNotice = nil
    }

    private func hasMembership(for source: SongSource) -> Bool {
        switch source {
        case .qq:
            return QQMusicAuth.shared.vipBadge != nil
        case .kugou:
            return KugouMusicAuth.shared.vipBadge != nil
        case .netease:
            guard let data = defaults.data(forKey: "beans.user"),
                  let user = try? JSONDecoder().decode(NetEaseUser.self, from: data) else {
                return false
            }
            return user.vipBadge != nil
        case .kuwo, .migu, .qishui:
            return false
        case .bilibili, .webdav:
            return false
        }
    }

    private func configureAudioSession() {
        if Self.applyAudioMixPreference(mixesWithOthers) {
            sessionConfigured = true
        } else {
            sessionConfigured = false
        }
    }

    @discardableResult
    static func applyAudioMixPreference(_ mixesWithOthers: Bool, activate: Bool = true) -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            // 「与其他音频同时播放」开关：开启时 mixWithOthers，打开其他音频软件也能继续播放；关闭则自动暂停
            let options: AVAudioSession.CategoryOptions = mixesWithOthers ? [.mixWithOthers] : []
            let policy: AVAudioSession.RouteSharingPolicy = mixesWithOthers ? .default : .longFormAudio
            try session.setCategory(.playback, mode: .default, policy: policy, options: options)
            if activate {
                try session.setActive(true)
            }
            if mixesWithOthers, !session.categoryOptions.contains(.mixWithOthers) {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    /// 延后初始化系统音频服务，降低自签安装后首次启动时的兼容性风险。
    /// 播放真正开始前由 setupPlayer 兜底调用，因此不会影响播放器功能。
    private func prepareForSystemPlayback() {
        guard !systemPlaybackPrepared else { return }
        systemPlaybackPrepared = true
        observeInterruptions()
        observeRouteChanges()
        setupRemoteCommands()
    }

    private func observeRouteChanges() {
        guard !routeObserverInstalled else { return }
        routeObserverInstalled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    /// 输出设备变化（插拔耳机 / 切换扬声器 / 来电路由等）后重新激活会话，避免播放无声
    @objc private func handleRouteChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleRouteChange(notification)
            }
            return
        }
        sessionConfigured = false
        if isPlaying || player?.timeControlStatus == .playing {
            rememberAudioPlaybackIntent()
        }
        if shouldResumeAfterAudioLoss || isPlaying || player?.timeControlStatus == .playing {
            scheduleAudioRecovery(reason: "音频路由变化", delay: 0.12)
        }
    }

    // MARK: - 来电/中断处理

    private func observeInterruptions() {
        guard !interruptionObserverInstalled else { return }
        interruptionObserverInstalled = true
        let session = AVAudioSession.sharedInstance()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: session
        )
        guard !secondaryAudioHintObserverInstalled else { return }
        secondaryAudioHintObserverInstalled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSecondaryAudioHint(_:)),
            name: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: session
        )
        guard !mediaServicesObserverInstalled else { return }
        mediaServicesObserverInstalled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset(_:)),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
        guard !applicationAudioObserverInstalled else { return }
        applicationAudioObserverInstalled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleApplicationWillResignActive(_:)),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleApplicationDidBecomeActive(_:)),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleApplicationDidEnterBackground(_:)),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleInterruption(notification)
            }
            return
        }
        guard let info = notification.userInfo,
              let rawValue = info[AVAudioSessionInterruptionTypeKey] else { return }
        let rawType: UInt
        if let number = rawValue as? NSNumber {
            rawType = number.uintValue
        } else if let value = rawValue as? UInt {
            rawType = value
        } else {
            return
        }
        guard let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            interruptionResumeWorkItem?.cancel()
            interruptionResumeWorkItem = nil
            interruptionInProgress = true
            rememberAudioPlaybackIntent()
            // 混音模式下系统可能只暂停 AVPlayer 而不改变我们的状态；恢复统一交给
            // 结束通知和次级音频提示，避免在系统仍占用音频会话时抢先播放。
            if !mixesWithOthers {
                isPlaying = false
                stopListeningSegment()
                player?.pause()
                updateNowPlaying()
            } else {
                sessionConfigured = false
                scheduleAudioRecovery(reason: "mixed audio interruption", delay: 0.2)
                refreshNowPlayingOwnership()
            }
        case .ended:
            sessionConfigured = false
            guard interruptionInProgress || shouldResumeAfterAudioLoss else { return }
            scheduleAudioRecovery(reason: "系统音频中断结束", delay: 0.18)
        @unknown default:
            break
        }
    }

    /// 开启混音后，视频/语音类音频通常只发送这个通知，不发送完整 interruption ended 回调。
    @objc private func handleSecondaryAudioHint(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleSecondaryAudioHint(notification)
            }
            return
        }
        guard mixesWithOthers else { return }
        let rawValue = notification.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey]
        let rawType: UInt?
        if let number = rawValue as? NSNumber {
            rawType = number.uintValue
        } else {
            rawType = rawValue as? UInt
        }
        // 系统定义 began=1、ended=0；使用原始值兼容旧系统 SDK。
        if rawType == 1 {
            rememberAudioPlaybackIntent()
            sessionConfigured = false
            scheduleAudioRecovery(reason: "次级音频开始", delay: 0.12)
            refreshNowPlayingOwnership()
        } else {
            sessionConfigured = false
            scheduleAudioRecovery(reason: "次级音频结束", delay: 0.12)
        }
    }

    @objc private func handleMediaServicesReset(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleMediaServicesReset(notification)
            }
            return
        }
        sessionConfigured = false
        guard currentSong != nil else { return }
        rememberAudioPlaybackIntent()
        scheduleAudioRecovery(reason: "系统音频服务重置", delay: 0.2)
    }

    @objc private func handleApplicationWillResignActive(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleApplicationWillResignActive(notification)
            }
            return
        }
        guard isPlaying || player?.timeControlStatus == .playing else { return }
        rememberAudioPlaybackIntent()
    }

    @objc private func handleApplicationDidEnterBackground(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleApplicationDidEnterBackground(notification)
            }
            return
        }
        applicationIsInBackground = true
        guard currentSong != nil,
              isPlaying || shouldResumeAfterAudioLoss || player?.timeControlStatus == .playing else { return }
        rememberAudioPlaybackIntent()
        sessionConfigured = false
        scheduleAudioRecovery(reason: "进入后台保持播放", delay: 0.25)
    }

    @objc private func handleApplicationDidBecomeActive(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleApplicationDidBecomeActive(notification)
            }
            return
        }
        applicationIsInBackground = false
        guard currentSong != nil else { return }
        sessionConfigured = false
        if shouldResumeAfterAudioLoss || isPlaying || player?.timeControlStatus == .playing {
            scheduleAudioRecovery(reason: "应用重新激活", delay: 0.12)
        }
    }

    private func rememberAudioPlaybackIntent() {
        guard currentSong != nil else { return }
        let active = isPlaying || player?.timeControlStatus == .playing || player?.rate != 0
        if active {
            shouldResumeAfterAudioLoss = true
            wasPlayingBeforeInterruption = true
        }
        audioLossInProgress = true
    }

    private func clearAudioRecoveryIntent() {
        shouldResumeAfterAudioLoss = false
        audioLossInProgress = false
        interruptionInProgress = false
        wasPlayingBeforeInterruption = false
        audioRecoveryWorkItem?.cancel()
        audioRecoveryWorkItem = nil
        interruptionResumeWorkItem?.cancel()
        interruptionResumeWorkItem = nil
    }

    /// 混音播放时，部分应用既不发送完整中断通知，也会暂停 AVPlayer 的时间回调。
    /// 用主线程定时器补足这条通知链，同时重新发布系统正在播放信息。
    private func startAudioSessionWatchdogIfNeeded() {
        guard mixesWithOthers,
              currentSong != nil,
              audioSessionWatchdogTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.performOnMain { [weak self] in
                self?.handleAudioSessionWatchdogTick()
            }
        }
        audioSessionWatchdogTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopAudioSessionWatchdog() {
        audioSessionWatchdogTimer?.invalidate()
        audioSessionWatchdogTimer = nil
    }

    private func handleAudioSessionWatchdogTick() {
        guard mixesWithOthers, currentSong != nil else {
            stopAudioSessionWatchdog()
            return
        }
        guard let currentPlayer = player else {
            stopAudioSessionWatchdog()
            return
        }

        let itemReady = currentPlayer.currentItem?.status == .readyToPlay
        let playerIsPlaying = currentPlayer.timeControlStatus == .playing
        let playerIsPaused = currentPlayer.timeControlStatus == .paused

        if playerIsPaused, itemReady, (!interruptionInProgress || mixesWithOthers) {
            if !shouldResumeAfterAudioLoss {
                rememberAudioPlaybackIntent()
            }
            if isPlaying {
                isPlaying = false
                stopListeningSegment()
                refreshNowPlayingOwnership()
            }
        }

        let session = AVAudioSession.sharedInstance()
        if !session.categoryOptions.contains(.mixWithOthers) {
            sessionConfigured = Self.applyAudioMixPreference(true)
        }
        let otherAudioIsActive = session.isOtherAudioPlaying || session.secondaryAudioShouldBeSilencedHint
        if shouldResumeAfterAudioLoss,
           !playerIsPlaying,
           itemReady,
           (mixesWithOthers || !otherAudioIsActive) {
            scheduleAudioRecovery(reason: "外部音频结束", delay: 0)
        }

        // 其它应用可能已经覆盖系统唯一的 Now Playing 槽位；播放期间持续重发，
        // 结束后也能立即恢复封面、控制中心和灵动岛内容。
        if playerIsPlaying || (shouldResumeAfterAudioLoss && !otherAudioIsActive) {
            let uptime = ProcessInfo.processInfo.systemUptime
            if uptime - lastNowPlayingRefreshUptime >= 0.6 {
                lastNowPlayingRefreshUptime = uptime
                refreshNowPlayingOwnership()
            }
        }
    }

    private func scheduleAudioRecovery(reason: String, delay: TimeInterval, attempt: Int = 0) {
        guard currentSong != nil else { return }
        guard shouldResumeAfterAudioLoss || isPlaying || player?.timeControlStatus == .playing else { return }
        audioRecoveryWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.recoverAudioSession(reason: reason, attempt: attempt)
        }
        audioRecoveryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func recoverAudioSession(reason: String, attempt: Int) {
        guard currentSong != nil else { return }
        let session = AVAudioSession.sharedInstance()
        if !mixesWithOthers,
           session.isOtherAudioPlaying || session.secondaryAudioShouldBeSilencedHint {
            scheduleAudioRecovery(
                reason: reason,
                delay: min(0.8, 0.18 + Double(attempt) * 0.08),
                attempt: attempt + 1
            )
            return
        }

        sessionConfigured = false
        guard Self.applyAudioMixPreference(mixesWithOthers) else {
            scheduleAudioRecovery(reason: reason, delay: 0.35, attempt: attempt + 1)
            return
        }

        guard let currentPlayer = player else {
            let resume = progress
            clearAudioRecoveryIntent()
            loadCurrent(resumeAt: resume)
            return
        }
        if currentPlayer.currentItem == nil || currentPlayer.currentItem?.status == .failed {
            let resume = progress
            clearAudioRecoveryIntent()
            loadCurrent(resumeAt: resume)
            return
        }

        currentPlayer.playImmediately(atRate: Float(rate))
        isPlaying = true
        startListeningSegment()
        isBuffering = false
        audioLossInProgress = false
        shouldResumeAfterAudioLoss = false
        interruptionInProgress = false
        wasPlayingBeforeInterruption = false
        startAudioSessionWatchdogIfNeeded()
        refreshNowPlayingOwnership()
    }

    // MARK: - 播放历史与统计

    private func pushHistory(_ song: Song) {
        history.removeAll { $0.identityKey == song.identityKey }
        history.insert(song, at: 0)
        if history.count > 50 {
            history = Array(history.prefix(50))
        }
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: historyKey)
        }
    }

    private func loadHistory() {
        guard let data = defaults.data(forKey: historyKey),
              let saved = try? JSONDecoder().decode([Song].self, from: data) else { return }
        history = saved
    }

    // MARK: - 听歌排行（同名同歌手不分平台，连续听满 1 分钟才记一次）

    struct PlayRankEntry: Codable, Equatable {
        var title: String
        var artist: String
        var count: Int
        var lastAt: Date
        /// 每天各听了几次（"2026-12-24" → 次数），用来做最近 7 天 / 30 天；
        /// 用可选，老数据没有这个字段也能正常解出来，不会把整张排行弄丢
        var days: [String: Int]?
        /// 最后一次听到的那首歌本身，点排行能直接播（找不到就退回按歌名搜）
        var sampleSong: Song?
    }

    private let playRankKey = "beans.playrank.v1"

    /// 排行用的合并口径：歌名 + 主歌手，忽略大小写、空格和全角半角差异
    static func playRankIdentity(title: String, artist: String) -> String {
        func normalize(_ text: String) -> String {
            let folded = text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            return folded.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "　", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let primaryArtist = artist
            .components(separatedBy: CharacterSet(charactersIn: "/、,，&;；"))
            .first.map { $0 } ?? artist
        return normalize(title) + "|" + normalize(primaryArtist)
    }

    private func loadPlayRank() {
        guard let data = defaults.data(forKey: playRankKey),
              let saved = try? JSONDecoder().decode([String: PlayRankEntry].self, from: data) else { return }
        playRank = saved
    }

    private func recordPlayRank(song: Song, elapsed: TimeInterval) {
        let key = Self.playRankIdentity(title: song.name, artist: song.artists)
        if playRankSegmentKey != key {
            playRankSegmentKey = key
            playRankSegmentSeconds = 0
            playRankCountedThisRound = false
        }
        playRankSegmentSeconds += elapsed
        guard !playRankCountedThisRound, playRankSegmentSeconds >= 60 else { return }
        playRankCountedThisRound = true
        var entry = playRank[key] ?? PlayRankEntry(
            title: song.name,
            artist: song.artists,
            count: 0,
            lastAt: Date()
        )
        entry.count += 1
        entry.title = song.name
        entry.artist = song.artists
        entry.lastAt = Date()
        entry.sampleSong = song
        var days = entry.days ?? [:]
        days[Self.playRankDayKey(Date()), default: 0] += 1
        // 只留最近 120 天，别让这份记录无限长
        if days.count > 120 {
            let keep = days.keys.sorted().suffix(120)
            days = days.filter { keep.contains($0.key) }
        }
        entry.days = days
        playRank[key] = entry
        // 长年累月下来条目会很多，只留次数最高的 400 首
        if playRank.count > 400 {
            let keep = Set(playRankList.prefix(400).map { Self.playRankIdentity(title: $0.title, artist: $0.artist) })
            playRank = playRank.filter { keep.contains($0.key) }
        }
        if let data = try? JSONEncoder().encode(playRank) {
            defaults.set(data, forKey: playRankKey)
        }
    }

    /// 排行按天统计用的日期 key
    private static let playRankDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static func playRankDayKey(_ date: Date) -> String {
        playRankDayFormatter.string(from: date)
    }

    /// 听歌排行列表：次数多的在前，次数相同按最近听过排序
    var playRankList: [PlayRankEntry] {
        playRank.values.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return a.lastAt > b.lastAt
        }
    }

    /// 指定时间窗的排行：windowDays 传 nil 就是全部记录
    func playRankList(windowDays: Int?) -> [PlayRankEntry] {
        guard let windowDays else { return playRankList }
        let cutoffDate = Date().addingTimeInterval(-Double(max(1, windowDays) - 1) * 86400)
        let cutoff = Self.playRankDayKey(cutoffDate)
        return playRank
            .compactMap { _, entry -> PlayRankEntry? in
                let days = entry.days ?? [:]
                let inWindow = days.filter { $0.key >= cutoff }.values.reduce(0, +)
                guard inWindow > 0 else { return nil }
                var copy = entry
                copy.count = inWindow
                // 时间窗里的"最近"也只能按这个窗口算
                return copy
            }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.lastAt > b.lastAt
            }
    }

    /// 最近在听的几首（按最后一次听的时间）
    func recentlyRanked(limit: Int = 5) -> [PlayRankEntry] {
        playRank.values.sorted { $0.lastAt > $1.lastAt }.prefix(limit).map { $0 }
    }

    private func bumpPlayCount(_ song: Song) {
        playCounts[song.identityKey, default: 0] += 1
        if let data = try? JSONEncoder().encode(playCounts) {
            defaults.set(data, forKey: countsKey)
        }
    }

    private func loadPlayCounts() {
        guard let data = defaults.data(forKey: countsKey),
              let saved = try? JSONDecoder().decode([String: Int].self, from: data) else { return }
        playCounts = saved
    }

    private func savePersistedPlaybackState() {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else {
            defaults.removeObject(forKey: playbackStateKey)
            return
        }
        let state = PersistedPlaybackState(
            queue: queue,
            currentIndex: currentIndex,
            progress: progress,
            duration: duration,
            savedAt: Date()
        )
        let defaults = self.defaults
        let key = playbackStateKey
        playbackPersistenceQueue.async {
            guard let data = try? JSONEncoder().encode(state) else { return }
            defaults.set(data, forKey: key)
        }
    }

    /// 本地文件路径失效时，重新找回一个能用的：
    /// 先按文件名拼回当前目录，再按「歌名 + 歌手」在本地曲库里认。
    func repairedLocalSong(_ song: Song) -> Song {
        guard let raw = song.localFilePath, !raw.isEmpty else { return song }
        if FileManager.default.fileExists(atPath: raw) { return song }
        let fileName = (raw as NSString).lastPathComponent
        if !fileName.isEmpty {
            let candidate = LocalSongStore.shared.directory.appendingPathComponent(fileName).path
            if FileManager.default.fileExists(atPath: candidate) {
                return song.replacingLocalPath(candidate)
            }
        }
        if let match = LocalSongStore.shared.items.first(where: {
            $0.title == song.name && $0.displayArtist == song.artists
        }) {
            let url = LocalSongStore.shared.fileURL(for: match)
            if FileManager.default.fileExists(atPath: url.path) {
                return song.replacingLocalPath(url.path)
            }
        }
        return song
    }

    /// 找回新路径后，把队列里同一首歌也换掉，歌词 / 封面这些跟着路径的逻辑就不用再兜
    private func adoptRepairedPath(_ path: String, for song: Song) {
        guard let index = queue.firstIndex(where: { $0.identityKey == song.identityKey }) else { return }
        queue[index] = queue[index].replacingLocalPath(path)
        savePersistedPlaybackState()
    }

    /// 把「当前歌 / 在播状态」同步到轻量广播，列表页只看它，不再跟着播放进度重绘
    private func bindNowPlayingFlag() {
        Publishers.CombineLatest($currentIndex, $queue)
            .map { index, queue in
                queue.indices.contains(index) ? queue[index].identityKey : nil
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { NowPlayingFlag.shared.key = $0 }
            .store(in: &nowPlayingFlagCancellables)
        $isPlaying
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { NowPlayingFlag.shared.isPlaying = $0 }
            .store(in: &nowPlayingFlagCancellables)
    }

    private func restorePersistedPlaybackState() {
        guard let data = defaults.data(forKey: playbackStateKey),
              let saved = try? JSONDecoder().decode(PersistedPlaybackState.self, from: data),
              !saved.queue.isEmpty else { return }
        // 重装 / 更新过 App 之后，沙盒目录那串随机名字会变，
        // 老队列里存的本地绝对路径就指不到了（点播放直接报"文件不存在"）。
        // 这里统一按文件名 / 歌名歌手找回来，不用用户再手动点一遍。
        queue = saved.queue.map { repairedLocalSong($0) }
        currentIndex = min(max(saved.currentIndex, 0), saved.queue.count - 1)
        duration = max(saved.duration, currentSong?.duration ?? 0)
        progress = max(0, min(saved.progress, max(duration, currentSong?.duration ?? 0)))
        isPlaying = false
        isBuffering = false
        loadFailed = false
        buildPlayOrder()
    }

    /// 听歌排行：按播放次数排序的前几首
    var topPlayed: [(song: Song, count: Int)] {
        var result: [(song: Song, count: Int)] = []
        for (key, count) in playCounts {
            if let song = history.first(where: { $0.identityKey == key }) {
                result.append((song, count))
            }
        }
        return result.sorted { $0.count > $1.count }.prefix(8).map { $0 }
    }

    // MARK: - 系统正在播放

    private func updateNowPlaying() {
        guard nowPlayingEnabled else {
            clearNowPlayingInfo()
            return
        }
        guard let song = currentSong else { return }
        let sameSong = nowPlayingSongKey == song.identityKey
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artists,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: max(duration, song.duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if sameSong, let artwork = nowPlayingInfo[MPMediaItemPropertyArtwork] {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        if let artworkURL = CustomSongCoverStore.shared.url(for: song) ?? song.coverURL {
            let artworkKey = song.identityKey + "|" + artworkURL.absoluteString
            if let cached = Self.nowPlayingArtworkCache.object(forKey: artworkURL as NSURL) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            } else if lastNowPlayingArtworkKey != artworkKey {
                lastNowPlayingArtworkKey = artworkKey
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let image: UIImage?
                    if artworkURL.isFileURL {
                        image = CustomCoverMedia.systemArtworkImage(at: artworkURL)
                    } else if let data = try? Data(contentsOf: artworkURL) {
                        image = UIImage(data: data)
                    } else {
                        image = nil
                    }
                    if let image {
                        Self.nowPlayingArtworkCache.setObject(image, forKey: artworkURL as NSURL)
                        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                        DispatchQueue.main.async {
                            guard let self,
                                  self.currentSong?.identityKey == song.identityKey,
                                  (CustomSongCoverStore.shared.url(for: song) ?? song.coverURL) == artworkURL else { return }
                            guard self.nowPlayingEnabled else { return }
                            self.nowPlayingSongKey = song.identityKey
                            self.nowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
                            self.publishNowPlayingInfo()
                        }
                    }
                }
            }
            for (key, artwork) in lockScreenArtwork.artwork(sourceURL: artworkURL) { info[key] = artwork }
        } else {
            lastNowPlayingArtworkKey = nil
        }
        nowPlayingSongKey = song.identityKey
        nowPlayingInfo = info
        publishNowPlayingInfo()
    }

    /// 混音播放时只更新锁屏所需的轻量字段，避免重复下载或解码封面。
    /// 系统的 Now Playing 信息是全局单例，其他音乐 App 播放后需要重新声明当前内容。
    private func refreshNowPlayingOwnership() {
        guard nowPlayingEnabled, let song = currentSong else { return }
        guard nowPlayingSongKey == song.identityKey, !nowPlayingInfo.isEmpty else {
            updateNowPlaying()
            return
        }
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = progress
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
        nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = max(duration, song.duration)
        if let artworkURL = CustomSongCoverStore.shared.url(for: song) ?? song.coverURL,
           let cached = Self.nowPlayingArtworkCache.object(forKey: artworkURL as NSURL) {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
        }
        publishNowPlayingInfo()
    }

    private func publishNowPlayingInfo() {
        guard nowPlayingEnabled, !nowPlayingInfo.isEmpty else { return }
        if isPlaying {
            let center = MPRemoteCommandCenter.shared()
            center.nextTrackCommand.isEnabled = true
            center.previousTrackCommand.isEnabled = true
            center.skipForwardCommand.isEnabled = false
            center.skipBackwardCommand.isEnabled = false
            UIApplication.shared.beginReceivingRemoteControlEvents()
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        // 这里的刷新很频繁（播放、暂停、换封面都会走），歌词得沿用上次算好的，
        // 不能拿空串重发，否则锁屏上的歌词会一闪一闪地消失。
        Task { @MainActor in
            BeansNowPlayingLiveActivity.shared.update(
                song: self.currentSong,
                isPlaying: self.isPlaying,
                lyric: BeansLiveLyrics.shared.currentLyric,
                nextLyric: BeansLiveLyrics.shared.currentNextLyric
            )
        }
    }

    private func clearNowPlayingInfo() {
        lastNowPlayingArtworkKey = nil
        nowPlayingSongKey = nil
        nowPlayingInfo = [:]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        Task { @MainActor in BeansNowPlayingLiveActivity.shared.update(song: nil, isPlaying: false) }
    }

    func refreshLockScreenArtwork() { updateNowPlaying() }

    private func setupRemoteCommands() {
        guard !remoteCommandsInstalled else { return }
        remoteCommandsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.performOnMain { [weak self] in
                guard let self else { return }
                guard self.ensurePlaybackAllowed() else { return }
                self.clearAudioRecoveryIntent()
                self.player?.playImmediately(atRate: Float(self.rate))
                self.isPlaying = true
                self.startListeningSegment()
                self.updateNowPlaying()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.performOnMain { [weak self] in
                guard let self else { return }
                self.clearAudioRecoveryIntent()
                self.isPlaying = false
                self.stopListeningSegment()
                self.player?.pause()
                self.stopAudioSessionWatchdog()
                self.updateNowPlaying()
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in
                self?.next()
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in
                self?.previous()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.performOnMain { [weak self] in
                self?.togglePlayPause()
            }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.performOnMain { [weak self] in
                self?.seek(to: event.positionTime)
            }
            return .success
        }
    }

    // MARK: - 与其他音频同时播放

    /// 与其他 App 音频混合播放。此开关与锁屏/灵动岛显示相互独立。
    var mixesWithOthers: Bool {
        get { defaults.object(forKey: audioMixKey) as? Bool ?? false }
        set { setMixesWithOthers(newValue) }
    }

    /// 更新混音会话后立即重申系统正在播放信息，避免混音开关影响锁屏和灵动岛显示。
    func setMixesWithOthers(_ enabled: Bool) {
        defaults.set(enabled, forKey: audioMixKey)
        sessionConfigured = false
        configureAudioSession()
        if enabled, isPlaying || player?.timeControlStatus == .playing {
            startAudioSessionWatchdogIfNeeded()
        } else if !enabled {
            stopAudioSessionWatchdog()
        }
        updateNowPlaying()
    }

    /// 独立控制锁屏和灵动岛的系统正在播放信息，不影响与其他音频混合播放。
    var nowPlayingEnabled: Bool {
        get { defaults.object(forKey: nowPlayingEnabledKey) as? Bool ?? true }
        set { setNowPlayingEnabled(newValue) }
    }

    func setNowPlayingEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: nowPlayingEnabledKey)
        if enabled {
            updateNowPlaying()
        } else {
            clearNowPlayingInfo()
        }
    }

}
