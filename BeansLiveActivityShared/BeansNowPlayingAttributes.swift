import ActivityKit

struct BeansNowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 是否在播
        var isPlaying: Bool
        /// 正在唱的这句；空串表示这首歌没有歌词
        var lyric: String
        /// 下一句，给当前句一点上下文（没有就留空）
        var nextLyric: String

        init(isPlaying: Bool, lyric: String = "", nextLyric: String = "") {
            self.isPlaying = isPlaying
            self.lyric = lyric
            self.nextLyric = nextLyric
        }

        private enum CodingKeys: String, CodingKey {
            case isPlaying
            case lyric
            case nextLyric
        }

        /// 老版本写进系统的活动里没有歌词字段，解码要能兜住，不能让整张卡读不出来。
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            isPlaying = try container.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
            lyric = try container.decodeIfPresent(String.self, forKey: .lyric) ?? ""
            nextLyric = try container.decodeIfPresent(String.self, forKey: .nextLyric) ?? ""
        }
    }

    let songKey: String
    let title: String
    let artist: String
}