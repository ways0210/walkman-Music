import SwiftUI

/// 从小窗点「播放器风格」进来的矮面板：换风格时面板不关，直接看到效果
struct PlayerStyleSwitcherSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("beans.coverPlayerStyle") private var styleRaw = BeansCoverPlayerStyle.appleMusic.rawValue

    var onOpenLayoutEditor: () -> Void = {}
    var onOpenFullSettings: () -> Void = {}

    private var selected: BeansCoverPlayerStyle {
        BeansCoverPlayerStyle.resolved(rawValue: styleRaw)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("播放器风格")
                        .font(BeansFont.appFont(17, .bold))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Button {
                        BeansHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.beansComment.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                }

                VStack(spacing: 8) {
                    ForEach(BeansCoverPlayerStyle.availableCases) { style in
                        styleRow(style)
                    }
                }

                Divider().opacity(0.6)

                Button {
                    BeansHaptics.select()
                    onOpenLayoutEditor()
                } label: {
                    rowLabel(icon: "slider.horizontal.3", title: "打开播放器布局编辑器", caption: "进播放页后点取消或完成都会回到播放器")
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.98))

                Button {
                    BeansHaptics.tap()
                    onOpenFullSettings()
                } label: {
                    rowLabel(icon: "gearshape", title: "更多播放器设置", caption: "按钮颜色、封面、动效这些")
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.98))
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .background(BeansLiquidSheetBackground())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func styleRow(_ style: BeansCoverPlayerStyle) -> some View {
        let isSelected = selected == style
        return Button {
            styleRaw = style.rawValue
            BeansHaptics.select()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: style.icon)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.beansAmber.opacity(0.14)))
                    .foregroundStyle(Color.beansAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(style.title))
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text(LocalizedStringKey(style.subtitle))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(
                isSelected ? Color.beansAmber.opacity(0.12) : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.beansAmber.opacity(0.42) : Color.beansComment.opacity(0.10),
                        lineWidth: 0.8
                    )
            }
        }
        .buttonStyle(.plain)
    }

    private func rowLabel(icon: String, title: String, caption: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.primary.opacity(0.06)))
                .foregroundStyle(Color.beansLabel)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Text(caption)
                    .font(BeansFont.appFont(10))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.beansComment.opacity(0.7))
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}