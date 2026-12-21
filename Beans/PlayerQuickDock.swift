import SwiftUI

/// 播放页底部小窗：轻点歌词弹出，贴着屏幕底边，里面用酷狗那种小方块按钮。
/// 网格按 2 行 × 4 列预留 8 个位置，现在只摆前 4 个，下面留白。
struct PlayerQuickDock: View {
    /// Apple Music 风格没有「专辑封面」这一项（那个风格不生效）
    var showsCoverItem: Bool = true
    let backdropMode: PlayerBackdropMode
    let textColor: Color
    let accentColor: Color
    var bottomInset: CGFloat = 0
    var onCover: () -> Void = {}
    var onArtist: () -> Void = {}
    var onLyricSearch: () -> Void = {}
    var onPortraitSearch: () -> Void = {}

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

    private var portraitActive: Bool { backdropMode == .artist }

    var body: some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: columns, spacing: 16) {
                if showsCoverItem {
                    dockButton(icon: "square.stack.fill", title: "专辑封面", active: !portraitActive, dimWhenInactive: true) {
                        onCover()
                    }
                }
                dockButton(icon: "person.crop.rectangle.fill", title: "歌手写真", active: portraitActive, dimWhenInactive: true) {
                    onArtist()
                }
                dockButton(icon: "text.magnifyingglass", title: "歌词搜索", active: false) {
                    onLyricSearch()
                }
                // 写真是深灰的样子（能看见但不亮），点了先提示去开「歌手写真」
                dockButton(
                    icon: "photo.on.rectangle.angled",
                    title: "写真搜索",
                    active: false,
                    enabled: portraitActive
                ) {
                    onPortraitSearch()
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 168 + bottomInset, alignment: .top)
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: 24,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 24,
                style: .continuous
            )
            .fill(.ultraThinMaterial)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(.white.opacity(0.16))
                    .frame(height: 0.8)
            }
            .ignoresSafeArea(edges: .bottom)
        }
    }

    private func dockButton(
        icon: String,
        title: String,
        active: Bool,
        enabled: Bool = true,
        dimWhenInactive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            BeansHaptics.tap()
            if enabled {
                action()
            } else {
                ToastCenter.shared.show("先打开「歌手写真」才能搜写真")
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(active ? accentColor.opacity(0.22) : Color.white.opacity(0.10))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                active ? accentColor.opacity(0.85) : Color.white.opacity(0.16),
                                lineWidth: active ? 1.3 : 0.8
                            )
                    }
                Text(title)
                    .font(BeansFont.appFont(10, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(buttonColor(active: active, enabled: enabled, dimWhenInactive: dimWhenInactive))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.94))
    }

    private func buttonColor(active: Bool, enabled: Bool, dimWhenInactive: Bool) -> Color {
        if !enabled { return Color.beansComment.opacity(0.45) }
        if active { return accentColor }
        // 专辑封面 / 歌手写真互斥：没选中的那个变深灰，但仍然能点着切过去
        return dimWhenInactive ? Color.beansComment.opacity(0.55) : textColor.opacity(0.9)
    }
}