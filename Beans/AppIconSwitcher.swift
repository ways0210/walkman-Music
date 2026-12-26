import SwiftUI
import UIKit

/// App 桌面图标样式。切换走系统自带的「备用图标」机制，不需要越狱或额外权限。
extension Notification.Name {
    /// 桌面图标换好了：设置页右上角那个圆形图标要跟着换
    static let beansAppIconDidChange = Notification.Name("beans.appIconDidChange")
}

enum BeansAppIcon: String, CaseIterable, Identifiable {
    case classic
    case monoLight
    case monoDark
    case colorLight
    case colorDark
    case glass
    case solid

    var id: String { rawValue }

    /// 传给 setAlternateIconName 的名字，nil 就是回到默认图标。
    var alternateName: String? {
        switch self {
        case .classic: return nil
        case .monoLight: return "AppIconMonoLight"
        case .monoDark: return "AppIconMonoDark"
        case .colorLight: return "AppIconColorLight"
        case .colorDark: return "AppIconColorDark"
        case .glass: return "AppIconGlass"
        case .solid: return "AppIconSolid"
        }
    }

    var title: String {
        switch self {
        case .classic: return "经典"
        case .monoLight: return "白底黑"
        case .monoDark: return "黑底白"
        case .colorLight: return "白底彩"
        case .colorDark: return "黑底彩"
        case .glass: return "玻璃"
        case .solid: return "立体"
        }
    }

    var previewImage: String {
        switch self {
        case .classic: return "AppIconClassicPreview"
        case .monoLight: return "AppIconMonoLightPreview"
        case .monoDark: return "AppIconMonoDarkPreview"
        case .colorLight: return "AppIconColorLightPreview"
        case .colorDark: return "AppIconColorDarkPreview"
        case .glass: return "AppIconGlassPreview"
        case .solid: return "AppIconSolidPreview"
        }
    }

    static var currentName: String? {
        UIApplication.shared.alternateIconName
    }

    /// 按名字找回当前图标，找不到就给经典。
    static var current: BeansAppIcon {
        let name = currentName
        return allCases.first { $0.alternateName == name } ?? .classic
    }
}

/// 换图标的统一入口：成功回 true，失败把原因带回来。
enum BeansAppIconSwitcher {
    static var isSupported: Bool {
        UIApplication.shared.supportsAlternateIcons
    }

    static func apply(_ icon: BeansAppIcon, completion: @escaping (Bool) -> Void) {
        guard isSupported else {
            completion(false)
            return
        }
        guard UIApplication.shared.alternateIconName != icon.alternateName else {
            completion(true)
            return
        }
        UIApplication.shared.setAlternateIconName(icon.alternateName) { error in
            DispatchQueue.main.async {
                if error == nil {
                    NotificationCenter.default.post(name: .beansAppIconDidChange, object: nil)
                }
                completion(error == nil)
            }
        }
    }
}

/// 设置页里的「App 图标」折叠区。
struct AppIconPickerSection: View {
    @AppStorage("beans.settings.appIcon") private var storedIcon = BeansAppIcon.classic.rawValue
    @State private var expanded = false
    @State private var current: BeansAppIcon = .classic
    @State private var failed = false

    private var selected: BeansAppIcon {
        BeansAppIcon(rawValue: storedIcon) ?? .classic
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                BeansHaptics.tap()
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "app.badge.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                    Text("App 图标")
                        .font(BeansFont.appFont(14))
                        .foregroundStyle(Color.beansLabel)
                    Spacer(minLength: 8)
                    Text(selected.title)
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansSecondary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.beansSecondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(BeansAppIcon.allCases) { icon in
                                iconCell(icon)
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 2)
                    }
                    .beansScrollIndicatorsHidden()

                    Text(failed
                         ? "这次没换成功，系统不支持这套图标，先换回经典再试一次。"
                         : "换的时候系统会弹一次提示，属于正常现象。")
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(failed ? Color.red.opacity(0.8) : Color.beansSecondary)
                }
                .padding(.top, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear { current = BeansAppIcon.current }
    }

    private func iconCell(_ icon: BeansAppIcon) -> some View {
        Button {
            BeansHaptics.select()
            failed = false
            BeansAppIconSwitcher.apply(icon) { success in
                if success {
                    storedIcon = icon.rawValue
                    current = icon
                    BeansHaptics.success()
                } else {
                    failed = true
                }
            }
        } label: {
            VStack(spacing: 6) {
                Image(icon.previewImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if current == icon {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color.white, Color.beansAmber)
                                .offset(x: 4, y: 4)
                        }
                    }
                Text(icon.title)
                    .font(BeansFont.appFont(11, .medium))
                    .foregroundStyle(current == icon ? Color.beansAmber : Color.beansSecondary)
            }
        }
        .buttonStyle(.plain)
    }
}