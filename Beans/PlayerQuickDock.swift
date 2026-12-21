import SwiftUI

/// 播放页底部小窗：轻点歌词弹出，贴着屏幕底边，里面用酷狗那种小方块按钮。
/// 网格按 2 行 × 4 列预留 8 个位置，现在摆 6 个，剩下留白。
struct PlayerQuickDock: View {
    @Environment(\.colorScheme) private var colorScheme

    /// Apple Music 风格没有「专辑封面」这一项（那个风格不生效）
    var showsCoverItem: Bool = true
    let backdropMode: PlayerBackdropMode
    let accentColor: Color
    var bottomInset: CGFloat = 0
    var onCover: () -> Void = {}
    var onArtist: () -> Void = {}
    var onLyricSearch: () -> Void = {}
    var onPortraitSearch: () -> Void = {}
    var onPlayerStyle: () -> Void = {}
    var onLyricSettings: () -> Void = {}

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

    private var portraitActive: Bool { backdropMode == .artist }

    /// 小窗里自己适配深浅色：浅色用深字，深色用白字
    private var labelColor: Color {
        colorScheme == .dark ? .white : Color(red: 0.12, green: 0.12, blue: 0.13)
    }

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
                dockButton(
                    icon: "photo.on.rectangle.angled",
                    title: "写真搜索",
                    active: false,
                    enabled: portraitActive
                ) {
                    onPortraitSearch()
                }
                dockButton(icon: "square.on.square.dashed", title: "播放器风格", active: false) {
                    onPlayerStyle()
                }
                dockButton(icon: "textformat", title: "歌词设置", active: false) {
                    onLyricSettings()
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 216 + bottomInset, alignment: .top)
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: 24,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 24,
                style: .continuous
            )
            .fill(.ultraThinMaterial)
            .overlay {
                // 外圈亮线跟着「按钮颜色」走
                UnevenRoundedRectangle(
                    topLeadingRadius: 24,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 24,
                    style: .continuous
                )
                .strokeBorder(accentColor.opacity(colorScheme == .dark ? 0.55 : 0.45), lineWidth: 1)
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
                            .fill(active ? accentColor.opacity(0.22) : labelColor.opacity(colorScheme == .dark ? 0.10 : 0.07))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                active ? accentColor.opacity(0.85) : labelColor.opacity(colorScheme == .dark ? 0.16 : 0.12),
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
        if !enabled { return labelColor.opacity(0.34) }
        if active { return accentColor }
        // 专辑封面 / 歌手写真互斥：没选中的那个压暗一点，但仍然能点着切过去
        return labelColor.opacity(dimWhenInactive ? 0.65 : 0.9)
    }
}