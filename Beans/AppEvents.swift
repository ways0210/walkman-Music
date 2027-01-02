import Foundation

extension Notification.Name {
    static let beansNeteaseLoginDidUpdate = Notification.Name("beans.netease.login.didUpdate")
    static let beansQQLoginDidUpdate = Notification.Name("beans.qq.login.didUpdate")
    static let beansKugouLoginDidUpdate = Notification.Name("beans.kugou.login.didUpdate")
    /// 从备份恢复完成后广播，各页面刷新自己的数据
    static let beansBackupRestored = Notification.Name("beans.backup.restored")
    /// 主页点「精选」时整页弹出歌单广场
    static let beansOpenPlaylistSquare = Notification.Name("beans.open.playlistSquare")
    static let beansBackendBlockStateDidChange = Notification.Name("beans.backend.blockState.didChange")
    static let beansListeningStatsDidSync = Notification.Name("beans.listeningStats.didSync")
    static let beansSearchBackRequested = Notification.Name("beans.search.backRequested")
    /// 强调色/配色主题变了：系统 tabBar 的 tintColor 需要跟着重设
    static let beansAccentChanged = Notification.Name("beans.accent.changed")
}
