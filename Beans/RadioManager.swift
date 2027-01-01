import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine

extension Notification.Name {
    /// 电台即将开始播放：音乐需要先让出音频
    static let beansRadioWillStart = Notification.Name("beans.radio.willStart")
    /// 电台已经彻底停止：锁屏命令需要还给音乐
    static let beansRadioDidStop = Notification.Name("beans.radio.didStop")
    /// 用户点了播放音乐：电台需要先停
    static let beansMusicWillStart = Notification.Name("beans.music.willStart")
}

/// 播放进度单独背一份。
///
/// 放在 RadioManager 的 @Published 里的话，回听时每 0.5 秒一次的时间回调
/// 会让整个电台首页重新计算，列表滑动就掉帧。拆开后只有进度条自己刷新。
final class RadioPlaybackClock: ObservableObject {
    static let shared = RadioPlaybackClock()

    @Published var time: Double = 0
    @Published var duration: Double = 0

    private init() {}
}

/// 电台播放管理。
///
/// 设计原则（和音乐完全隔离）：
/// - 自己持有独立的 AVPlayer，不碰 PlayerManager 的队列与「最近播放」；
/// - 收藏的电台、收藏的节目单独存两份，不混进歌曲收藏；
/// - 进电台前通知音乐暂停，播音乐前通知电台停止，两边绝不同时出声；
/// - 电台在播期间接管锁屏信息与锁屏按键，退出后交还给音乐。
final class RadioManager: ObservableObject {
    static let shared = RadioManager()

    /// 当前正在播（或刚停）的电台
    @Published private(set) var currentStation: RadioStation?
    /// 最近一次真正播过的台。播回听节目时 currentStation 会被清空，
    /// 但资料页/回听页还得知道是哪家台，所以这里留一份。
    @Published private(set) var lastStation: RadioStation?
    /// 当前正在播的节目（回听时才非空）
    @Published private(set) var currentProgram: RadioProgram?

    /// 播客倍速。电台是直播流，永远 1 倍速，这个只对点播节目生效
    @Published var playbackRate: Float = 1.0
    /// 回听节目的总时长（秒）；直播拿不到，是 0
    /// 进度两件套单独放在 RadioPlaybackClock 里，避免每 0.5 秒一次的时间更新
    /// 把整个电台首页（几十个方格）反复重算，那是列表卡顿的主因。
    var duration: Double {
        get { RadioPlaybackClock.shared.duration }
        set { RadioPlaybackClock.shared.duration = newValue }
    }
    /// 回听节目的播放位置（秒）
    var currentTime: Double {
        get { RadioPlaybackClock.shared.time }
        set { RadioPlaybackClock.shared.time = newValue }
    }
    @Published private(set) var isPlaying = false
    /// 上一次按暂停的时间，用来判断直播是否已经落后
    private var pausedAt: Date?
    @Published private(set) var isLoading = false
    /// 播放失败提示，界面读一次就清掉
    @Published var errorMessage: String?
    /// 电台界面是否打开（整屏切换，不是浮层）
    @Published private(set) var isPresented = false
    /// 定时关闭：还剩多少秒，0 表示没设
    @Published private(set) var sleepRemaining: Int = 0

    @Published private(set) var favoriteStations: [RadioStation] = []
    @Published private(set) var favoritePrograms: [RadioProgram] = []
    /// 最近听过的台（新的在前，最多 24 个）
    @Published private(set) var history: [RadioStation] = []
    /// 播客节目的播放历史（和电台的台历史分开放，播放页按正在放什么决定看哪一份）
    @Published private(set) var podcastHistory: [RadioProgram] = []
    /// 切台范围：用户是从哪一份列表里点进来的，上一台/下一台和播放列表都按它走
    @Published private(set) var context: [RadioStation] = []

    /// 当前台解析出来的全部线路，以及正在试第几条
    private var sources: [URL] = []
    private var sourceIndex = 0
    private var playTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var attemptToken = UUID()

    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    /// 回听进度的时间观察者
    private var timeObserver: Any?
    private var observers: [NSObjectProtocol] = []
    private var nowPlayingArtwork: MPMediaItemArtwork?
    /// 是否已经抢过锁屏按键（退出时要还回去）
    private var didTakeOverRemote = false

    /// 音乐播放器（弱引用）。只旁听它的播放状态、只调它自己的播放开关，
    /// 绝不修改 PlayerManager 里的任何代码或属性。
    private weak var musicPlayer: PlayerManager?
    private var musicBag = Set<AnyCancellable>()

    private let defaults = UserDefaults.standard
    private let stationKey = "beans.radio.favorites.v1"
    private let programKey = "beans.radio.programs.v1"
    private let historyKey = "beans.radio.history.v1"
    private let podcastHistoryKey = "beans.radio.podcastHistory.v1"
    private let lastStationKey = "beans.radio.last.v1"

    private init() {
        favoriteStations = Self.decode([RadioStation].self, key: stationKey) ?? []
        favoritePrograms = Self.decode([RadioProgram].self, key: programKey) ?? []
        history = Self.decode([RadioStation].self, key: historyKey) ?? []
        podcastHistory = Self.decode([RadioProgram].self, key: podcastHistoryKey) ?? []
        // 上次听的那个台也要在冷启动时恢复出来，
        // 不然「打开电台自动播放」重启后会找不到台，等于失效
        lastStation = Self.decode(RadioStation.self, key: lastStationKey)
        installObservers()
    }

    // MARK: - 定时关闭

    /// 设一个倒计时，到点自动停播。分钟数限制在 1 ~ 1439（23 小时 59 分）。
    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        let clamped = min(max(minutes, 1), 23 * 60 + 59)
        let deadline = Date().addingTimeInterval(TimeInterval(clamped * 60))
        sleepRemaining = clamped * 60

        sleepTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                let left = Int(deadline.timeIntervalSinceNow)
                if left <= 0 {
                    self.sleepRemaining = 0
                    self.sleepTask = nil
                    // 到点只是不再出声，台还留着：
                    // 这样直接点播放按钮就能接着听，不用回列表重新点一次
                    self.pause()
                    return
                }
                self.sleepRemaining = left
            }
        }
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepRemaining = 0
    }

    var hasSleepTimer: Bool { sleepRemaining > 0 }

    var sleepRemainingText: String {
        let total = max(sleepRemaining, 0)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - 切台范围与历史

    /// 设定切台范围。用户在哪儿点的台，上下台就在哪儿轮。
    func setContext(_ stations: [RadioStation]) {
        context = stations
    }

    /// 当前是否还能切台
    var canStep: Bool {
        currentStation != nil && RadioStationCatalog.all.count > 1
    }

    /// 记一笔播放历史（同一个台不重复，最多留 24 个）
    private func recordHistory(_ station: RadioStation) {
        var list = history.filter { $0.resId != station.resId }
        list.insert(station, at: 0)
        if list.count > 24 { list = Array(list.prefix(24)) }
        history = list
        persist(history, key: historyKey)
    }

    /// 清空播放历史
    func clearHistory() {
        history = []
        persist(history, key: historyKey)
    }

    /// 记一笔播客节目历史（同一集不重复，最多留 30 条）
    private func recordPodcastHistory(_ program: RadioProgram) {
        guard program.isPodcast else { return }
        var list = podcastHistory.filter { $0.id != program.id }
        list.insert(program, at: 0)
        if list.count > 30 { list = Array(list.prefix(30)) }
        podcastHistory = list
        persist(list, key: podcastHistoryKey)
    }

    func clearPodcastHistory() {
        podcastHistory = []
        persist(podcastHistory, key: podcastHistoryKey)
    }

    // MARK: - 与音乐的联动（不改动 PlayerManager 的代码）

    /// 绑定音乐播放器。
    /// 只做两件事：电台要出声时把音乐按暂停；音乐开始播时把电台停掉。
    func bind(player: PlayerManager) {
        musicBag.removeAll()
        musicPlayer = player
        player.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playing in
                guard let self, playing, self.isPlaying else { return }
                self.stop()
            }
            .store(in: &musicBag)
    }

    /// 如果音乐正在响，就按它自己的播放开关把它停下来。
    private func pauseMusicIfNeeded() {
        guard let musicPlayer, musicPlayer.isPlaying else { return }
        musicPlayer.togglePlayPause()
    }

    // MARK: - 界面进出

    /// 打开电台界面：像切到另一个 App，整屏替换，同时让音乐停下。
    func present() {
        guard !isPresented else { return }
        pauseMusicIfNeeded()
        restoreLastStationIfNeeded()
        isPresented = true
        // 「打开电台自动播放」开着，就直接把上次听的台拉起来
        if autoResumeEnabled, player == nil, let station = currentStation ?? lastStation {
            currentStation = station
            play(station)
        }
        // 按设置里的策略拉一次线路配置（每次打开 / 每 N 小时），不满足条件就直接跳过
        RadioSources.refreshIfNeeded()
    }

    /// 打开电台后自动续播上次听的台，默认关
    static let autoResumeKey = "beans.radio.autoResume"

    var autoResumeEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.autoResumeKey)
    }

    /// 恢复上次听的那个台：只恢复成「待播」状态，不出声，点一下才播。
    private func restoreLastStationIfNeeded() {
        guard currentStation == nil, currentProgram == nil else { return }
        if var last = Self.decode(RadioStation.self, key: lastStationKey) {
            // 网络台的地址在远程配置里，可能早换过了；按最新配置刷一遍再续播
            if last.isNetwork,
               let fresh = RadioCatalogStore.current.networks.first(where: { $0.id == last.resId }) {
                last = fresh.station
            }
            currentStation = last
            // 网络台没有节目单，不用去拉，不然直播进度条也拿不到东西
            if !last.isNetwork {
                RadioProgramGuide.shared.load(for: last)
            }
        }
    }

    /// 从左上角返回音乐：电台立即停止，界面收回去。
    func exit() {
        stop()
        RadioProgramGuide.shared.clear()
        isPresented = false
        // 彻底退出电台入口了，下次再进来重新拉播客数据
        PodcastService.resetSessionCache()
    }

    // MARK: - 播放

    /// 播放某个电台。会先让音乐停下。
    func play(_ station: RadioStation) {
        // 换台就把正在录的那段收尾，免得录到别的台
        if RadioRecorder.shared.isRecording {
            RadioRecorder.shared.stop()
        }
        currentProgram = nil
        currentStation = station
        lastStation = station
        recordHistory(station)
        persist(station, key: lastStationKey)
        startResolving(station)
        if !station.isNetwork {
            RadioProgramGuide.shared.load(for: station)
        }
    }

    /// 先把这个台的线路都拿到（蜻蜓两个域名 / 央广官方多档），再开播。
    private func startResolving(_ station: RadioStation) {
        playTask?.cancel()
        isLoading = true
        errorMessage = nil
        playTask = Task { @MainActor [weak self] in
            let resolved = await RadioStreamResolver.sources(for: station)
            guard let self, !Task.isCancelled else { return }
            guard self.currentStation?.resId == station.resId else { return }
            guard !resolved.isEmpty else {
                self.isLoading = false
                self.isPlaying = false
                self.errorMessage = "这个台暂时连不上，换一个试试"
                return
            }
            self.sources = resolved
            self.sourceIndex = 0
            self.startPlayback(
                url: resolved[0],
                title: station.name,
                subtitle: station.subtitle,
                artworkURL: station.cover
            )
        }
    }

    /// 当前线路不通，换下一条；全都不通才报错
    private func tryNextSource() {
        guard sourceIndex + 1 < sources.count else {
            isLoading = false
            isPlaying = false
            errorMessage = currentProgram == nil
                ? "这个台所有线路都连不上，换一个试试"
                : "这段录音暂时放不了，换一段试试"
            return
        }
        sourceIndex += 1
        guard let station = currentStation else { return }
        startPlayback(
            url: sources[sourceIndex],
            title: station.name,
            subtitle: station.subtitle,
            artworkURL: station.cover
        )
    }

    /// 播放某个回听节目（央广录音或地方台 lcache 录音，直链，可拖动进度）
    func play(_ program: RadioProgram) {
        // 点了就算听过，播客单独记一份，播放页的「最近播放」用它
        recordPodcastHistory(program)
        // 回放没有备用线路，清掉上一个台的线路，免得超时兜底切到别的台
        sources = []
        sourceIndex = 0
        // 下过的就放本地，省流量也稳
        if let local = RadioDownloadStore.localURL(for: program.id) {
            currentStation = nil
            startPlayback(url: local, title: program.title, subtitle: program.stationName, artworkURL: program.cover)
            currentProgram = program
            return
        }
        // 蜻蜓的点播地址要现要（服务端每次签名，存下来会过期）
        if program.audioURL.hasPrefix("qtapi://") {
            playQingtingProgram(program)
            return
        }
        // 酷狗听书的地址也带时间戳，同样得现取
        if program.audioURL.hasPrefix("kgapi://") {
            playKugouProgram(program)
            return
        }
        if program.audioURL.hasPrefix("cctv://") {
            playCCTVProgram(program)
            return
        }
        guard let url = program.streamURL else {
            errorMessage = "这个节目的录音地址已失效"
            return
        }
        currentStation = nil
        startPlayback(
            url: url,
            title: program.title,
            subtitle: program.stationName,
            artworkURL: program.cover,
            userAgent: program.userAgent
        )
        currentProgram = program
    }

    /// 蜻蜓点播：现要一次真实地址再开播，取不到就给一句人话
    private func playQingtingProgram(_ program: RadioProgram) {
        let parts = program.audioURL
            .replacingOccurrences(of: "qtapi://", with: "")
            .split(separator: "/")
        guard parts.count == 2 else {
            errorMessage = "这个节目的地址不对"
            return
        }
        let cid = String(parts[0])
        let pid = String(parts[1])
        isLoading = true
        errorMessage = nil
        playTask?.cancel()
        playTask = Task { @MainActor [weak self] in
            let real = await PodcastSources.qingtingAudioURL(cid: cid, pid: pid)
            guard let self, !Task.isCancelled else { return }
            guard let real, let url = URL(string: real) else {
                self.isLoading = false
                self.isPlaying = false
                self.errorMessage = "这一集暂时取不到音频，换一集试试"
                return
            }
            self.currentStation = nil
            self.startPlayback(
                url: url,
                title: program.title,
                subtitle: program.stationName,
                artworkURL: program.cover,
                userAgent: program.userAgent
            )
            self.currentProgram = program
        }
    }

    /// 酷狗听书：按 hash 现取一次地址再开播
    /// 央视听音：按每集 guid 现取一次 m3u8 再开播
    private func playCCTVProgram(_ program: RadioProgram) {
        let guid = program.audioURL.replacingOccurrences(of: "cctv://", with: "")
        guard !guid.isEmpty else {
            errorMessage = "这个节目的地址不对"
            return
        }
        isLoading = true
        errorMessage = nil
        playTask?.cancel()
        playTask = Task { @MainActor [weak self] in
            let real = await PodcastSources.cctvAudioURL(guid: guid)
            guard let self, !Task.isCancelled else { return }
            guard let real, let url = URL(string: real) else {
                self.isLoading = false
                self.isPlaying = false
                self.errorMessage = "这一集暂时取不到音频，换一集试试"
                return
            }
            self.currentStation = nil
            self.startPlayback(
                url: url,
                title: program.title,
                subtitle: program.stationName,
                artworkURL: program.cover,
                userAgent: program.userAgent
            )
            self.currentProgram = program
        }
    }

    private func playKugouProgram(_ program: RadioProgram) {
        let hash = program.audioURL.replacingOccurrences(of: "kgapi://", with: "")
        guard !hash.isEmpty else {
            errorMessage = "这个节目的地址不对"
            return
        }
        isLoading = true
        errorMessage = nil
        playTask?.cancel()
        playTask = Task { @MainActor [weak self] in
            let real = await PodcastSources.kugouAudioURL(hash: hash)
            guard let self, !Task.isCancelled else { return }
            guard let real, let url = URL(string: real) else {
                self.isLoading = false
                self.isPlaying = false
                self.errorMessage = "这一集暂时取不到音频，换一集试试"
                return
            }
            self.currentStation = nil
            self.startPlayback(
                url: url,
                title: program.title,
                subtitle: program.stationName,
                artworkURL: program.cover,
                userAgent: program.userAgent
            )
            self.currentProgram = program
        }
    }

    private func startPlayback(
        url: URL,
        title: String,
        subtitle: String,
        artworkURL: String,
        userAgent: String? = nil
    ) {
        // 1. 先让音乐让位
        pauseMusicIfNeeded()

        // 2. 清掉上一个
        teardownPlayer()
        errorMessage = nil
        isLoading = true

        // 3. 建立新的播放器
        // 喜马拉雅 CDN 只放行播客客户端，需要时可以带自定义 UA
        let item: AVPlayerItem
        if let userAgent, !userAgent.isEmpty {
            let asset = AVURLAsset(
                url: url,
                options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": userAgent]]
            )
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        player = newPlayer

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.isLoading = false
                    self.applyRateIfNeeded()
                case .failed:
                    self.isLoading = false
                    self.isPlaying = false
                    self.tryNextSource()
                default:
                    break
                }
            }
        }

        activateAudioSession()
        newPlayer.play()
        isPlaying = true

        // 回听节目才有进度可言，直播流拿到的时长是无限，直接不管
        duration = 0
        currentTime = 0
        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            let seconds = time.seconds
            self.currentTime = seconds.isFinite ? max(0, seconds) : 0
            let total = newPlayer.currentItem?.duration.seconds ?? 0
            self.duration = total.isFinite && total > 0 ? total : 0
        }

        // 有的线路不报错也不出声，12 秒还没 ready 就当它不通，换下一条
        let token = UUID()
        attemptToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.attemptToken == token, self.isLoading else { return }
            self.tryNextSource()
        }

        updateNowPlaying(title: title, subtitle: subtitle, artworkURL: artworkURL)
        installRemoteCommands()
    }

    /// 拖动回听进度
    func seek(to seconds: Double) {
        guard let player, duration > 0 else { return }
        let target = CMTime(seconds: min(max(0, seconds), duration), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target.seconds
    }

    /// 播客往前/往后跳几秒。直播流没有时间轴，直接不理
    func skip(by seconds: Double) {
        guard currentProgram != nil, let player else { return }
        let target = max(0, currentTime + seconds)
        let cm = CMTime(seconds: target, preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
    }

    /// 换倍速。电台不动，只有播客生效
    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        guard currentProgram != nil else { return }
        if isPlaying { applyRateIfNeeded() }
    }

    private func applyRateIfNeeded() {
        guard currentProgram != nil, let player, isPlaying else { return }
        if playbackRate != 1.0 { player.rate = playbackRate }
    }

    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        pausedAt = Date()
        refreshNowPlayingState()
    }

    func resume() {
        guard let player else { return }
        activateAudioSession()
        isPlaying = true

        let paused = pausedAt.map { Date().timeIntervalSince($0) } ?? 0
        pausedAt = nil

        // 直播没有进度，暂停久了再按播放会从暂停那一刻接着放，
        // 听到的就是几分钟前的内容。这里直接贴着直播边缘播；
        // 有的流压根不给 seekable 区间，那就把这一路重新拉一遍，保证是最新的。
        if currentProgram == nil, paused > 2 {
            if !jumpToLiveEdge(of: player), let station = currentStation {
                play(station)
                return
            }
        } else {
            player.play()
            applyRateIfNeeded()
        }
        refreshNowPlayingState()
    }

    /// 手动回到直播最新位置
    func jumpToLive() {
        guard let player else { return }
        activateAudioSession()
        isPlaying = true
        pausedAt = nil
        if !jumpToLiveEdge(of: player), let station = currentStation {
            play(station)
            return
        }
        refreshNowPlayingState()
    }

    /// 返回是否真的能贴到直播边缘；贴不了说明这条流没有可跳的时间轴
    @discardableResult
    private func jumpToLiveEdge(of player: AVPlayer) -> Bool {
        guard let item = player.currentItem,
              let range = item.seekableTimeRanges.last?.timeRangeValue,
              range.end.isValid, range.end.seconds.isFinite
        else {
            return false
        }

        let edge = range.end
        let current = item.currentTime()
        // 只往前追，落后不到 2 秒就不折腾
        if current.isValid, current.seconds.isFinite, (edge - current).seconds < 2 {
            player.play()
            return true
        }

        player.seek(to: edge, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            player.play()
        }
        return true
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
            return
        }
        // App 重启后恢复出来的台还没有播放器，重新拉起一次
        if player == nil, let station = currentStation {
            play(station)
            return
        }
        resume()
    }

    /// 彻底停止（退出电台页面、或开始播音乐时调用）
    func stop() {
        guard player != nil || currentStation != nil || currentProgram != nil else {
            restoreMusicControlsIfNeeded()
            return
        }
        teardownPlayer()
        currentStation = nil
        currentProgram = nil
        isPlaying = false
        isLoading = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        restoreMusicControlsIfNeeded()
        NotificationCenter.default.post(name: .beansRadioDidStop, object: nil)
    }

    private func teardownPlayer() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        duration = 0
        currentTime = 0
        player?.pause()
        player = nil
        nowPlayingArtwork = nil
        isLoading = false
    }

    private func restoreMusicControlsIfNeeded() {
        guard didTakeOverRemote else { return }
        didTakeOverRemote = false
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
    }

    // MARK: - 切台（在收藏的台里轮换）

    func nextStation() {
        step(by: 1)
    }

    func previousStation() {
        step(by: -1)
    }

    private func step(by offset: Int) {
        guard let current = currentStation else { return }

        // 优先按用户点进来的那份列表轮；没有就用同一个城市的台；再没有就全国轮
        var pool = context
        if pool.count <= 1 {
            let sameCity = RadioStationCatalog.stations(in: current.province, city: current.city)
            pool = sameCity.count > 1 ? sameCity : RadioStationCatalog.all
        }
        guard pool.count > 1 else { return }
        guard let index = pool.firstIndex(where: { $0.resId == current.resId }) else {
            // 当前台不在范围里，直接从头播一个
            if let first = pool.first { play(first) }
            return
        }
        let count = pool.count
        let next = pool[(index + offset + count) % count]
        guard next.resId != current.resId else { return }
        play(next)
    }

    // MARK: - 收藏（电台）

    func isFavorite(_ station: RadioStation) -> Bool {
        favoriteStations.contains { $0.resId == station.resId }
    }

    func toggleFavorite(_ station: RadioStation) {
        if let index = favoriteStations.firstIndex(where: { $0.resId == station.resId }) {
            favoriteStations.remove(at: index)
        } else {
            favoriteStations.insert(station, at: 0)
        }
        persist(favoriteStations, key: stationKey)
    }

    // MARK: - 收藏（节目）

    func isFavorite(_ program: RadioProgram) -> Bool {
        favoritePrograms.contains { $0.id == program.id }
    }

    func toggleFavorite(_ program: RadioProgram) {
        if let index = favoritePrograms.firstIndex(where: { $0.id == program.id }) {
            favoritePrograms.remove(at: index)
        } else {
            favoritePrograms.insert(program, at: 0)
        }
        persist(favoritePrograms, key: programKey)
    }

    // MARK: - 搜索

    /// 本地模糊搜索：台名、城市、省份、频率、resId 都能命中
    func search(_ query: String) -> [RadioStation] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return [] }
        return RadioStationCatalog.all.filter { $0.searchKey.contains(keyword) }
    }

    // MARK: - 锁屏

    private func updateNowPlaying(title: String, subtitle: String, artworkURL: String) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: subtitle,
            MPMediaItemPropertyAlbumTitle: "电台直播",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        nowPlayingArtwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing

        // 台标异步拉取，避免阻塞主线程
        guard let url = URL(string: artworkURL) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let result = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: result.0) else { return }
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.nowPlayingArtwork = artwork
            var current = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
            current[MPMediaItemPropertyArtwork] = artwork
            MPNowPlayingInfoCenter.default().nowPlayingInfo = current
        }
    }

    private func refreshNowPlayingState() {
        guard MPNowPlayingInfoCenter.default().nowPlayingInfo != nil else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)

        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = favoriteStations.count > 1
        center.previousTrackCommand.isEnabled = favoriteStations.count > 1

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextStation() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousStation() }
            return .success
        }
        didTakeOverRemote = true
    }

    // MARK: - 音频会话与中断

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    private func installObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .beansMusicWillStart, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        })
        // 直播流卡住时自动重新拉一次
        observers.append(center.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.player?.play()
            }
        })
        // 一集播完：交给播客按循环模式接下一集
        observers.append(center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.currentProgram != nil else { return }
                PodcastStore.shared.handleEnded()
            }
        })
        // 来电等被系统打断：结束后自动接着播
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            Task { @MainActor in
                guard let self, self.currentStation != nil || self.currentProgram != nil else { return }
                if type == .began {
                    self.player?.pause()
                    self.isPlaying = false
                    self.refreshNowPlayingState()
                } else if type == .ended {
                    self.resume()
                }
            }
        })
    }

    // MARK: - 持久化

    private func persist<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
