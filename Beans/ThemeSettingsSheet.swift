import SwiftUI

/// 「主题与壁纸」独立页：自己画，不复用整页设置的分组容器，避免一进来就闪退。
struct ThemeSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage("beans.themeMode") private var themeModeRaw = BeansThemeMode.system.rawValue
    @AppStorage("beans.language") private var languageRaw = AppLanguage.chinese.rawValue
    @AppStorage("beans.disableLiquidGlass") private var disableLiquidGlass = false
    @AppStorage("beans.highRefreshRate") private var highRefreshRate = true
    @AppStorage(BeansImmersiveDetailHeader.enabledKey) private var immersiveDetail = true

    @State private var showWallpaperPicker = false

    private var themeMode: BeansThemeMode {
        BeansThemeMode(rawValue: themeModeRaw) ?? .system
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                Text("主题与壁纸")
                    .font(BeansFont.appFont(16, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Spacer(minLength: 8)
                Button {
                    BeansHaptics.tap()
                    dismiss()
                } label: {
                    Text("关闭")
                        .font(BeansFont.appFont(14, .medium))
                        .foregroundStyle(Color.beansAmber)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    appearanceCard
                    wallpaperCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
            .beansScrollIndicatorsHidden()
        }
        .background(Color.beansBackground.ignoresSafeArea())
        .sheet(isPresented: $showWallpaperPicker) {
            WallpaperPhotoPicker { data in
                theme.addWallpaper(data, for: colorScheme)
                BeansHaptics.success()
            }
            .ignoresSafeArea()
        }
    }

    // MARK: - 主题

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("主题模式")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansSecondary)

            Picker("主题模式", selection: $themeModeRaw) {
                ForEach(BeansThemeMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)

            Toggle("沉浸详情界面", isOn: $immersiveDetail)
                .tint(Color.beansAmber)

            // 高刷新率不写死在代码里：换到没有高刷的机器、或者觉得耗电，关了就是 60 帧
            Toggle("高刷新率（120Hz）", isOn: $highRefreshRate)
                .tint(Color.beansAmber)
                .onChange(of: highRefreshRate) { _, _ in
                    HighRefreshKeeper.shared.applyFrameRatePreference()
                }

            if #available(iOS 26, *) {
                Toggle("关闭液态模式", isOn: $disableLiquidGlass)
                    .tint(Color.beansAmber)
            }

            HStack {
                Text("语言")
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Picker("语言", selection: $languageRaw) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .tint(Color.beansAmber)
            }

            Divider()
                .opacity(0.4)

            AppIconPickerSection()
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }

    // MARK: - 壁纸

    private var wallpaperCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("静态壁纸")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansSecondary)

            HStack(spacing: 14) {
                if let image = theme.customBackgroundImage(for: colorScheme) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.beansComment.opacity(0.12))
                        .frame(width: 64, height: 64)
                        .overlay {
                            Image(systemName: "photo")
                                .foregroundStyle(Color.beansComment)
                        }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        BeansHaptics.tap()
                        showWallpaperPicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Text(theme.customBackgroundImage(for: colorScheme) == nil ? "选择图片" : "更换图片")
                            Image(systemName: "photo.badge.plus")
                        }
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)

                    if theme.customBackgroundImage(for: colorScheme) != nil {
                        Button {
                            theme.clearBackgroundImage(for: colorScheme)
                            BeansHaptics.select()
                        } label: {
                            Text("清除图片背景")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }

            Text("支持 jpg / png，从相册选一张就行，会自动压缩成手机友好的尺寸。")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)

            Picker("显示范围", selection: Binding(
                get: { theme.wallpaperScope },
                set: { theme.setWallpaperScope($0) }
            )) {
                ForEach(BeansWallpaperScope.allCases) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .tint(Color.beansAmber)

            Text(theme.wallpaperScope == .all
                 ? "当前：搜索、音乐库、我的、播放界面都铺这张图。"
                 : "当前：除了播放界面，其它页面都铺这张图。")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
        }
        .padding(16)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .beansCardShadow(radius: 8, y: 3)
    }
}