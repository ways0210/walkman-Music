import Combine
import Foundation

/// 「现在播的是哪首、在不在播」的轻量广播。
/// PlayerManager 每 0.18 秒推一次播放进度，列表页如果直接观察 PlayerManager，
/// 就会跟着每 0.18 秒把整张表重算一遍——歌一多就明显掉帧。
/// 列表只认这个对象：它只在换歌、暂停/继续时变，滚动就不会被进度带着抖。
final class NowPlayingFlag: ObservableObject {
    static let shared = NowPlayingFlag()

    @Published var key: String?
    @Published var isPlaying: Bool = false

    private init() {}
}
