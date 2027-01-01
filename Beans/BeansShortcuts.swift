import Foundation
import ObjectiveC
import UIKit

/// 长按图标弹出的三项快捷操作，最终都翻译成「打开 App 之后要做的一件事」。
///
/// 冷启动时 SwiftUI 还没挂起来，通知发出去没人听，所以先把请求存在 `pending` 里，
/// 等 RootView 出现再取走。
enum BeansShortcut {
    static let resumeType = "com.sushenting.music.shortcut.resume"
    static let radioType = "com.sushenting.music.shortcut.radio"
    static let searchType = "com.sushenting.music.shortcut.search"

    static let requestedNote = Notification.Name("beans.shortcut.requested")

    /// 还没被界面消费掉的请求
    static var pending: String?

    static func accept(_ type: String) {
        pending = type
        NotificationCenter.default.post(name: requestedNote, object: type)
    }

    /// 取走并清空；没有就返回 nil
    static func takePending() -> String? {
        defer { pending = nil }
        return pending
    }
}

/// SwiftUI 自己有一层 scene delegate，长按快捷项的回调被它接下来了，
/// `UIApplicationDelegate.application(_:performActionFor:completionHandler:)` 根本收不到，
/// 表现就是「点了只打开 App，什么也没发生」。
/// 这里直接给当前的 scene delegate 补上这个方法（没实现就加，实现了就换），把回调接回来。
enum BeansShortcutHook {
    private static var installed = false

    /// 等 scene 连上来之后再装；最多试 3 秒。
    /// 每次都重新装一遍：SwiftUI 有可能在中途换掉 scene delegate，
    /// 只装一次的话换掉之后就再也收不到回调了（表现就是点了没反应）。
    static func installWhenReady(attempt: Int = 0) {
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
           let delegate = scene.delegate as? UIWindowSceneDelegate {
            install(on: delegate)
            return
        }
        guard attempt < 60 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            installWhenReady(attempt: attempt + 1)
        }
    }

    private static func install(on delegate: UIWindowSceneDelegate) {
        let selector = NSSelectorFromString("windowScene:performActionForShortcutItem:completionHandler:")
        let cls: AnyClass = type(of: delegate)

        let block: @convention(block) (AnyObject, UIWindowScene, UIApplicationShortcutItem, (Bool) -> Void) -> Void = { _, _, item, completion in
            BeansShortcut.accept(item.type)
            completion(true)
        }
        let imp = imp_implementationWithBlock(block)
        // 返回 void；参数依次是 self、_cmd、UIWindowScene、UIApplicationShortcutItem、completion block
        let types = "v@:@@@?"

        // 先试着新增；已经有实现（SwiftUI 自己接过这个方法）就直接覆盖掉。
        // class_replaceMethod 两种情况都能处理，比 add + setImplementation 稳。
        if !class_addMethod(cls, selector, imp, types) {
            class_replaceMethod(cls, selector, imp, types)
        }
        installed = true
    }
}

final class BeansAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if let item = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
            BeansShortcut.accept(item.type)
        }
        BeansShortcutHook.installWhenReady()
        return true
    }

    /// 没有 scene delegate 接管时，系统会走这里
    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        BeansShortcut.accept(shortcutItem.type)
        completionHandler(true)
    }
}