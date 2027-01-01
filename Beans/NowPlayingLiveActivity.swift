import ActivityKit
import Foundation

/// 实时活动：把「最新想要的状态」交给一个常驻的 worker 依次落地。
///
/// 以前的写法是每次调用都开一个 Task，再用版本号把之前没执行的 Task 丢掉。
/// 但播放期间系统播放信息每 0.6 秒重发一次，版本号一直在涨，
/// 算歌词那一次永远轮不到执行 —— 卡上就一直是空的。
/// 现在改成：调用只记下目标，worker 串行执行，后来的覆盖先来的，一条都不丢。
@MainActor
final class BeansNowPlayingLiveActivity {
    static let shared = BeansNowPlayingLiveActivity()

    private var activity: Activity<BeansNowPlayingAttributes>?
    /// 已经真正落地到系统的那份状态
    private var appliedSongKey: String?
    private var appliedState: BeansNowPlayingAttributes.ContentState?

    /// 上一次向系统申请实时活动失败的原因，设置页会显示出来
    private(set) var lastError: String?

    /// 排着队还没执行的目标
    private var target: (song: Song?, state: BeansNowPlayingAttributes.ContentState)?
    private var isDraining = false

    func update(song: Song?, isPlaying: Bool, lyric: String = "", nextLyric: String = "", force: Bool = false) {
        let state = BeansNowPlayingAttributes.ContentState(
            isPlaying: isPlaying,
            lyric: lyric,
            nextLyric: nextLyric
        )
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let resolvedSong = enabled ? song : nil

        // 已经落地成这个样子了，不用再动
        if !force, !isDraining,
           appliedSongKey == resolvedSong?.identityKey,
           appliedState == state {
            return
        }
        // 已经排着同样的活，也不用重复排
        if !force, isDraining,
           let queued = target,
           queued.song?.identityKey == resolvedSong?.identityKey,
           queued.state == state {
            return
        }

        target = (resolvedSong, state)
        guard !isDraining else { return }
        isDraining = true
        Task { await drain() }
    }

    private func drain() async {
        while let job = target {
            target = nil
            await apply(song: job.song, state: job.state)
        }
        isDraining = false
    }

    private func apply(song: Song?, state: BeansNowPlayingAttributes.ContentState) async {
        guard let song else {
            if let activity {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            activity = nil
            appliedSongKey = nil
            appliedState = nil
            return
        }

        // 换歌了：收掉旧的，重新开一张
        if activity?.attributes.songKey != song.identityKey {
            if let activity {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            activity = nil
            appliedSongKey = nil
            appliedState = nil
            let attributes = BeansNowPlayingAttributes(
                songKey: song.identityKey,
                title: song.name,
                artist: song.artists
            )
            do {
                activity = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
                appliedSongKey = song.identityKey
                appliedState = state
                lastError = nil
            } catch {
                // 失败不写标记，下一轮还会再试；原因留给设置页看
                lastError = error.localizedDescription
            }
            return
        }

        if state != appliedState, let activity {
            await activity.update(ActivityContent(state: state, staleDate: nil))
            appliedState = state
        }
        appliedSongKey = song.identityKey
    }
}