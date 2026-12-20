import SwiftUI

/// 歌曲列表右下角的「定位当前播放」按钮：
/// 只有当前播放的歌不在屏幕内时才出现，点了滚回正在播的那首。
struct SongLocatorButton: View {
    let shows: Bool
    let action: () -> Void

    var body: some View {
        if shows {
            Button {
                BeansHaptics.tap()
                action()
            } label: {
                Image(systemName: "scope")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 44, height: 44)
                    .background {
                        BeansGlass(shape: Circle())
                    }
                    .clipShape(Circle())
                    .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.92))
            .transition(.scale(scale: 0.8).combined(with: .opacity))
            .accessibilityLabel("回到正在播放的歌曲")
        }
    }
}