import Foundation
import Darwin

/// 环境自检：被人挂上调试器 / 注入工具时，把下载这类「要授权才给用」的能力收起来。
/// 不闪退（避免误判把人挡在门外），只降级。
enum EnvGuard {
    /// 只算一次，后面都读这个
    static let isBeingDebugged: Bool = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let result = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard result == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }()

    /// 包名被人改过（简单重打包的特征）
    static let bundleLooksPatched: Bool = {
        let expected = "com.beans.music"
        let actual = Bundle.main.bundleIdentifier ?? ""
        return !actual.isEmpty && actual != expected
    }()

    /// 环境可疑：调试器挂着，或者包名被改过
    static var looksTampered: Bool { isBeingDebugged || bundleLooksPatched }
}
