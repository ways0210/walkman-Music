import AVFoundation
import MediaPlayer
import UIKit

/// 系统媒体音量。
///
/// iOS 没有公开接口能直接设置媒体音量，能写的地方只有两处：
/// `AVPlayer.volume`（只管这个 App 自己的声音）和 `AVAudioSession`（只读）。
/// 想动到「跟手机音量键同一个」的那个音量，各家播放器通用的办法是：
/// 把一个 MPVolumeView 挂在窗口上，改它内部那个滑杆，系统音量就跟着走。
/// 前提是这个 MPVolumeView 真的在视图层级里，否则拿不到滑杆、改了也不生效。
final class SystemVolume {
    static let shared = SystemVolume()

    private let volumeView: MPVolumeView = {
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 20, height: 20))
        view.showsRouteButton = false
        view.alpha = 0.01
        return view
    }()

    private var slider: UISlider? {
        volumeView.subviews.compactMap { $0 as? UISlider }.first
    }

    /// 挂到窗口上；挂过一次就不再重复挂
    func attach() {
        if volumeView.superview != nil {
            volumeView.layoutIfNeeded()
            return
        }
        guard let window = Self.keyWindow() else { return }
        window.addSubview(volumeView)
        window.sendSubviewToBack(volumeView)
        volumeView.layoutIfNeeded()
    }

    /// 当前系统音量 0...1
    var current: Float {
        attach()
        if let slider { return slider.value }
        return AVAudioSession.sharedInstance().outputVolume
    }

    /// 设置系统音量，落到硬件那一档上
    func set(_ value: Float) {
        let target = min(max(value, 0), 1)
        attach()
        guard let slider else { return }
        slider.value = target
        slider.sendActions(for: .valueChanged)
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }
}
