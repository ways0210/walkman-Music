import SwiftUI

/// 歌名下面那一排「音源 / 音质 / 倍速」胶囊，所有播放页风格共用。
/// 音源点开可换音源，音质点开可换音质，倍速点开可换速度。
struct PlayerInfoChips: View {
    @EnvironmentObject private var player: PlayerManager

    var textColor: Color = Color.beansLabel
    var accentColor: Color = Color.beansAmber
    /// 唱片模式这类空间紧的地方可以只留音质 + 倍速。
    var showsSourceChip: Bool = true
    /// 倍速后面那颗「主页」胶囊，点了直接进歌手主页。
    var showsArtistChip: Bool = true
    var fontSize: CGFloat = 11

    @State private var showSourcePicker = false
    @State private var showArtistHome = false
    @State private var showQualityPicker = false
    @State private var showRatePicker = false

    private let rateOptions: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    private var qualityChoices: [ThirdPartyAudioQuality] {
        ThirdPartyAudioQuality.supported(for: player.currentSong?.source ?? .netease)
    }

    private var preferredQuality: ThirdPartyAudioQuality {
        NetworkAudioQuality.thirdPartyPreferred
    }

    /// 本地歌曲没有「音源」可选，这里只显示一行字，点了也没反应
    private var isLocalSong: Bool {
        player.currentSong?.localFilePath != nil
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsSourceChip && isLocalSong {
                HStack(spacing: 5) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 5, height: 5)
                    Text("本地歌曲")
                        .lineLimit(1)
                }
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(textColor.opacity(0.88))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
            } else if showsSourceChip {
                Button {
                    BeansHaptics.tap()
                    showSourcePicker = true
                } label: {
                    HStack(spacing: 5) {
                        if player.isResolvingSource {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(textColor.opacity(0.7))
                        } else {
                            Circle()
                                .fill(accentColor)
                                .frame(width: 5, height: 5)
                        }
                        Text(player.isResolvingSource ? "找源中" : beansCompactSourceTitle(player.activeSourceName ?? "官方音源"))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 7, weight: .semibold))
                            .opacity(0.5)
                    }
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(textColor.opacity(0.88))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // 音质胶囊：用 Button + 底部选择器，避免 Menu 在某些页面层级里点不动
            if isLocalSong {
                // 本地歌的码率是文件里写死的，点开也没得挑，所以只显示真实值
                Text(player.currentQualityLabel)
                    .lineLimit(1)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(textColor.opacity(0.88))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            } else {
                Button {
                    BeansHaptics.tap()
                    showQualityPicker = true
                } label: {
                    HStack(spacing: 4) {
                        Text(player.currentQualityLabel)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 7, weight: .semibold))
                            .opacity(0.5)
                    }
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(textColor.opacity(0.88))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                BeansHaptics.tap()
                showRatePicker = true
            } label: {
                HStack(spacing: 4) {
                    Text(beansRateLabel(player.rate))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 7, weight: .semibold))
                        .opacity(0.5)
                }
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(textColor.opacity(0.88))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            if showsArtistChip, beansArtistName(for: player.currentSong) != nil {
                Button {
                    BeansHaptics.tap()
                    showArtistHome = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: fontSize - 1, weight: .semibold))
                        Text("主页")
                            .lineLimit(1)
                    }
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(textColor.opacity(0.88))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .fullScreenCover(isPresented: $showArtistHome) {
            if let name = beansArtistName(for: player.currentSong) {
                ArtistHomeSheet(artistName: name, artistSource: player.currentSong?.source ?? .netease)
            }
        }
        .sheet(isPresented: $showSourcePicker) {
            PlayerSourcePickerSheet(lockedSourceID: player.lockedSourceID) { id, name in
                player.selectAudioSource(id: id, name: name)
                showSourcePicker = false
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("选择音质", isPresented: $showQualityPicker, titleVisibility: .visible) {
            ForEach(qualityChoices, id: \.self) { quality in
                Button(quality == preferredQuality ? "✓ \(quality.displayName)" : quality.displayName) {
                    BeansHaptics.select()
                    NetworkAudioQuality.setThirdPartyPreferred(quality)
                    player.applyPreferredQualityChange()
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("播放速度", isPresented: $showRatePicker, titleVisibility: .visible) {
            ForEach(rateOptions, id: \.self) { rate in
                Button(abs(rate - player.rate) < 0.001
                       ? "✓ \(beansRateLabel(rate))"
                       : beansRateLabel(rate)) {
                    BeansHaptics.select()
                    player.setRate(rate)
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

/// 歌曲的歌手名：正常读 artists，导入歌单里「歌手 - 歌名」这种命名就从歌名里抠一个出来。
func beansArtistName(for song: Song?) -> String? {
    if let name = beansFirstArtistName(song?.artists) { return name }
    guard let title = song?.name else { return nil }
    guard let range = title.range(of: " - ") else { return nil }
    let prefix = title[title.startIndex..<range.lowerBound].trimmingCharacters(in: .whitespaces)
    guard !prefix.isEmpty, prefix.count <= 24 else { return nil }
    return prefix
}

/// 从「歌手A / 歌手B」这类文本里取第一位歌手名，取不到返回 nil。
func beansFirstArtistName(_ raw: String?) -> String? {
    guard let raw else { return nil }
    // 本地文件里常写成「吉他：吴余涛」「作词: xxx」，冒号前面是职能名不是歌手，
    // 拿这串去搜写真、找本地写真目录都对不上，先剥掉
    var cleaned = raw
    if let range = cleaned.range(of: "：") ?? cleaned.range(of: ":") {
        let head = cleaned[cleaned.startIndex..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = cleaned[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty, head.count <= 6 {
            cleaned = tail
        }
    }
    let separators = [" / ", "/", "、", ",", "，", " & ", " &", "& ", " feat. ", " Feat. ", " ft. ", " Ft. "]
    let normalized = separators.reduce(cleaned) { value, separator in
        value.replacingOccurrences(of: separator, with: "|")
    }
    let first = normalized
        .split(separator: "|")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty }
    return first.map { String($0) }
}

/// 「聆澜音源(赞助版)[过期: 27-09-01 14:46:47]」→「聆澜音源」
func beansCompactSourceTitle(_ raw: String) -> String {
    var text = raw
    if let cut = text.firstIndex(where: { $0 == "[" || $0 == "【" }) {
        text = String(text[text.startIndex..<cut])
    }
    for suffix in ["（赞助版）", "(赞助版)", "（赞助）", "(赞助)"] {
        text = text.replacingOccurrences(of: suffix, with: "")
    }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { text = "音源" }
    if text.count > 10 {
        text = String(text.prefix(9)) + "…"
    }
    return text
}

func beansRateLabel(_ rate: Double) -> String {
    if abs(rate - rate.rounded()) < 0.001 {
        return String(format: "%.0fx", rate)
    }
    var text = String(format: "%.2f", rate)
    while text.hasSuffix("0") { text.removeLast() }
    return text + "x"
}