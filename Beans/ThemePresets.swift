import SwiftUI
import UIKit

// MARK: - 预设配色

/// 一套配色只动三样：强调色（图标/按钮）、浅色背景、文字色。
/// 不做渐变、不改深色背景，就是不想让颜色太杂。
struct BeansColorPreset: Identifiable, Equatable {
    let id: String
    let name: String
    let accentHex: String
    let backgroundLightHex: String
    let labelLightHex: String

    var accentColor: Color { Color(hex: accentHex) ?? Color.red }
    var previewBackground: Color { Color(hex: backgroundLightHex) ?? Color.white }
    /// 背景色块上的小圆点用强调色，方便一眼看出这套什么调子
    var previewDot: Color { accentColor }

    static let coverID = "cover"

    static let all: [BeansColorPreset] = [
        BeansColorPreset(id: "classicRed", name: "经典红", accentHex: "#D93A3A", backgroundLightHex: "#FBF3F3", labelLightHex: "#241B1B"),
        BeansColorPreset(id: "amberGold", name: "琥珀金", accentHex: "#C0871F", backgroundLightHex: "#FBF5E9", labelLightHex: "#241E14"),
        BeansColorPreset(id: "lakeGreen", name: "青碧", accentHex: "#2E8B7A", backgroundLightHex: "#EDF6F3", labelLightHex: "#16231F"),
        BeansColorPreset(id: "sakuraPink", name: "樱粉", accentHex: "#D96A93", backgroundLightHex: "#FDF1F5", labelLightHex: "#241A1E"),
        BeansColorPreset(id: "starryBlue", name: "星蓝", accentHex: "#3F6FD1", backgroundLightHex: "#EFF3FC", labelLightHex: "#17202F"),
        BeansColorPreset(id: "violetPurple", name: "罗兰紫", accentHex: "#7A5AD1", backgroundLightHex: "#F4F0FC", labelLightHex: "#1E1A2B"),
        BeansColorPreset(id: "peachPink", name: "蜜桃", accentHex: "#D9825E", backgroundLightHex: "#FDF3ED", labelLightHex: "#241C18"),
        BeansColorPreset(id: "inkGold", name: "墨金", accentHex: "#B08A2E", backgroundLightHex: "#F6F2E8", labelLightHex: "#1A1813")
    ]

    static func preset(id: String?) -> BeansColorPreset? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }
}

// MARK: - 封面取色缓存

private enum ThemeCoverColorCache {
    static var colors: [String: RGBColor] = [:]
}

extension RGBColor {
    var themeHexString: String {
        let ri = Int((min(max(r, 0), 1) * 255).rounded())
        let gi = Int((min(max(g, 0), 1) * 255).rounded())
        let bi = Int((min(max(b, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}

// MARK: - 主题：应用预设 / 跟随封面

extension ThemeStore {
    // extension 里不能放 static 存储属性，这里用计算属性返回同一个 key
    static var presetIDKey: String { "beans.themePresetID" }
    static var presetLabelKey: String { "beans.presetLabelHex" }
    static var followCoverKey: String { "beans.themeFollowCover" }

    /// 点一下换一整套：强调色 + 浅色背景 + 文字色
    func applyPreset(_ preset: BeansColorPreset) {
        setCustomAccent(preset.accentHex)
        setBackground(preset.backgroundLightHex, for: .light)
        presetLabelHex = preset.labelLightHex
        UserDefaults.standard.set(preset.labelLightHex, forKey: Self.presetLabelKey)
        presetID = preset.id
        UserDefaults.standard.set(preset.id, forKey: Self.presetIDKey)
        // 预设和跟随封面是两个入口，选了一个就关掉另一个，免得打架
        setFollowCoverTheme(false)
    }

    /// 回到默认：背景色、强调色、文字色一起回到出厂的样子
    func clearPreset() {
        presetID = nil
        UserDefaults.standard.removeObject(forKey: Self.presetIDKey)
        presetLabelHex = nil
        UserDefaults.standard.removeObject(forKey: Self.presetLabelKey)
        clearCustomAccent()
        setBackground("#F2F2F7", for: .light)
    }

    func setFollowCoverTheme(_ on: Bool) {
        followCoverTheme = on
        UserDefaults.standard.set(on, forKey: Self.followCoverKey)
    }

    /// 跟随当前歌曲封面：拿到封面地址后取主色，配成强调色 + 一层很淡的背景。
    /// 取不到图（没封面/网络失败）就什么都不改，保持上一次的样子。
    func refreshCoverTheme(coverURL: URL?) {
        guard followCoverTheme, let url = coverURL else { return }
        let key = url.absoluteString
        if let cached = ThemeCoverColorCache.colors[key] {
            applyCoverColor(cached)
            return
        }
        Task { [weak self] in
            guard let response = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: response.0),
                  let rgb = PaletteExtractor.dominantColor(in: image) else { return }
            await MainActor.run {
                ThemeCoverColorCache.colors[key] = rgb
                self?.applyCoverColor(rgb)
            }
        }
    }

    /// 主色太艳会花：饱和度压到 0.35~0.6，明度固定在 0.42；
    /// 背景用同色相、近乎白的一层，只做底不抢内容。
    private func applyCoverColor(_ rgb: RGBColor) {
        guard followCoverTheme else { return }
        let hsl = rgb.toHSL()
        let accent = RGBColor.fromHSL(
            h: hsl.h,
            s: min(max(hsl.s, 0.35), 0.60),
            l: 0.42
        )
        setCustomAccent(accent.themeHexString)
        let background = RGBColor.fromHSL(h: hsl.h, s: 0.20, l: 0.965)
        setBackground(background.themeHexString, for: .light)
        // 跟随封面时文字色回默认墨黑，不然每首歌一套字色太跳
        presetLabelHex = nil
        UserDefaults.standard.removeObject(forKey: Self.presetLabelKey)
        presetID = BeansColorPreset.coverID
        UserDefaults.standard.set(BeansColorPreset.coverID, forKey: Self.presetIDKey)
    }
}
