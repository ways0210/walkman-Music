import SwiftUI

/// 播放页的音源选择面板：自动 / 指定某个已启用音源。
/// 指定后仅对当前歌曲重新解析，不改动其它设置。
/// 这里不用系统 List，是因为浅色模式下它会白底白字几乎看不见，
/// 自己画卡片、自己指定 label 颜色，深浅色都稳。
struct PlayerSourcePickerSheet: View {
    @ObservedObject private var store = UnblockSourceStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let lockedSourceID: String?
    let onSelect: (String?, String?) -> Void

    private var enabledSources: [ThirdPartySource] {
        store.sources.filter(\.enabled)
    }

    private var pageBackground: Color {
        colorScheme == .dark ? Color(uiColor: .systemBackground) : Color(uiColor: .systemGroupedBackground)
    }

    private var cardBackground: Color {
        colorScheme == .dark
            ? Color(uiColor: .secondarySystemBackground)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var primaryText: Color { Color(uiColor: .label) }
    private var secondaryText: Color { Color(uiColor: .secondaryLabel) }
    private var accent: Color { Color(uiColor: .systemBlue) }
    private var separator: Color { Color(uiColor: .separator) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    card {
                        row(
                            title: "自动切换（推荐）",
                            subtitle: "按音源顺序依次尝试，失败自动换下一个",
                            selected: lockedSourceID == nil
                        ) {
                            onSelect(nil, nil)
                            dismiss()
                        }
                    }

                    Text("手动指定后，这首歌只用这一个音源；播放失败不会自动换源，可在播放页再点这里换回来。")
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .padding(.horizontal, 4)

                    if enabledSources.isEmpty {
                        card {
                            Text("还没有启用任何自定义音源")
                                .font(.footnote)
                                .foregroundStyle(secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 12)
                                .padding(.horizontal, 16)
                        }
                    } else {
                        Text("已启用音源")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(secondaryText)
                            .padding(.horizontal, 4)
                        card {
                            ForEach(Array(enabledSources.enumerated()), id: \.element.id) { index, source in
                                if index > 0 {
                                    Divider().overlay(separator)
                                }
                                row(
                                    title: source.name,
                                    subtitle: nil,
                                    selected: lockedSourceID == source.id
                                ) {
                                    onSelect(source.id, source.name)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(pageBackground)
            .navigationTitle("选择音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(primaryText)
                }
            }
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func row(title: String, subtitle: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(primaryText)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(secondaryText)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}