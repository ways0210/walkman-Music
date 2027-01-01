import CoreGraphics

/// 决定 iPad 横屏时是否走侧边栏布局（原先定义在 B 站相关文件里，删除 B 站后迁移至此）。
enum BeansWindowLayoutPolicy {
    static func usesSidebar(isPad: Bool, window: CGSize, proposed: CGSize) -> Bool {
        let size = window.width > 0 && window.height > 0 ? window : proposed
        return isPad && size.width > size.height
    }
}
