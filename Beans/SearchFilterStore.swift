import SwiftUI

/// 搜索页那两排按钮（搜索平台 / 结果类型）的排序与隐藏。
/// 只用字符串 key 存，避免把搜索页内部枚举暴露出去。
final class SearchFilterStore: ObservableObject {
    static let shared = SearchFilterStore()

    static let allProviderKeys = ["聚合", "网易云音乐", "QQ音乐", "酷狗音乐", "酷我音乐", "咪咕音乐", "汽水音乐"]
    static let allTypeKeys = ["综合", "单曲", "歌手", "专辑", "歌单", "MV视频"]

    @Published private(set) var providerOrder: [String]
    @Published private(set) var hiddenProviders: Set<String>
    @Published private(set) var typeOrder: [String]
    @Published private(set) var hiddenTypes: Set<String>

    private let providerOrderKey = "beans.searchFilter.providerOrder.v1"
    private let hiddenProviderKey = "beans.searchFilter.hiddenProviders.v1"
    private let typeOrderKey = "beans.searchFilter.typeOrder.v1"
    private let hiddenTypeKey = "beans.searchFilter.hiddenTypes.v1"

    private init() {
        providerOrder = Self.loadOrder(providerOrderKey, defaults: Self.allProviderKeys)
        hiddenProviders = Self.loadHidden(hiddenProviderKey)
        typeOrder = Self.loadOrder(typeOrderKey, defaults: Self.allTypeKeys)
        hiddenTypes = Self.loadHidden(hiddenTypeKey)
        sanitize()
    }

    private static func loadOrder(_ key: String, defaults: [String]) -> [String] {
        let stored = (UserDefaults.standard.array(forKey: key) as? [String]) ?? []
        // 补上后续版本新增的项，去掉已经不存在的项
        var order = stored.filter { defaults.contains($0) }
        for item in defaults where !order.contains(item) { order.append(item) }
        return order
    }

    private static func loadHidden(_ key: String) -> Set<String> {
        Set((UserDefaults.standard.array(forKey: key) as? [String]) ?? [])
    }

    /// 保证每类至少留一个可见，也保证顺序里不漏项。
    private func sanitize() {
        for key in Self.allProviderKeys where !providerOrder.contains(key) { providerOrder.append(key) }
        for key in Self.allTypeKeys where !typeOrder.contains(key) { typeOrder.append(key) }
        if hiddenProviders.count >= Self.allProviderKeys.count {
            hiddenProviders.remove(providerOrder.first ?? "聚合")
        }
        if hiddenTypes.count >= Self.allTypeKeys.count {
            hiddenTypes.remove(typeOrder.first ?? "综合")
        }
        save()
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(providerOrder, forKey: providerOrderKey)
        defaults.set(Array(hiddenProviders), forKey: hiddenProviderKey)
        defaults.set(typeOrder, forKey: typeOrderKey)
        defaults.set(Array(hiddenTypes), forKey: hiddenTypeKey)
    }

    // MARK: - 给搜索页用

    func arrangeProviders<T>(_ all: [T], key: (T) -> String) -> [T] {
        arrange(all, key: key, order: providerOrder, hidden: hiddenProviders)
    }

    func arrangeTypes<T>(_ all: [T], key: (T) -> String) -> [T] {
        arrange(all, key: key, order: typeOrder, hidden: hiddenTypes)
    }

    private func arrange<T>(_ all: [T], key: (T) -> String, order: [String], hidden: Set<String>) -> [T] {
        let sorted = all.sorted { lhs, rhs in
            let left = order.firstIndex(of: key(lhs)) ?? Int.max
            let right = order.firstIndex(of: key(rhs)) ?? Int.max
            return left < right
        }
        let visible = sorted.filter { !hidden.contains(key($0)) }
        return visible.isEmpty ? Array(sorted.prefix(1)) : visible
    }

    // MARK: - 设置页改动

    func isHiddenProvider(_ key: String) -> Bool { hiddenProviders.contains(key) }
    func isHiddenType(_ key: String) -> Bool { hiddenTypes.contains(key) }

    /// 返回 false 表示这次没改（最后一个不允许藏）
    @discardableResult
    func toggleProvider(_ key: String) -> Bool {
        if hiddenProviders.contains(key) {
            hiddenProviders.remove(key)
        } else {
            guard Self.allProviderKeys.count - hiddenProviders.count > 1 else { return false }
            hiddenProviders.insert(key)
        }
        save()
        return true
    }

    @discardableResult
    func toggleType(_ key: String) -> Bool {
        if hiddenTypes.contains(key) {
            hiddenTypes.remove(key)
        } else {
            guard Self.allTypeKeys.count - hiddenTypes.count > 1 else { return false }
            hiddenTypes.insert(key)
        }
        save()
        return true
    }

    func moveProvider(_ key: String, up: Bool) {
        providerOrder = moved(providerOrder, key: key, up: up)
        save()
    }

    func moveType(_ key: String, up: Bool) {
        typeOrder = moved(typeOrder, key: key, up: up)
        save()
    }

    private func moved(_ list: [String], key: String, up: Bool) -> [String] {
        guard let index = list.firstIndex(of: key) else { return list }
        let target = up ? index - 1 : index + 1
        guard list.indices.contains(target) else { return list }
        var copy = list
        copy.swapAt(index, target)
        return copy
    }

    func reset() {
        providerOrder = Self.allProviderKeys
        hiddenProviders = []
        typeOrder = Self.allTypeKeys
        hiddenTypes = []
        save()
    }
}

/// 设置里「搜索栏排序与隐藏」的小面板
struct SearchFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SearchFilterStore.shared

    var body: some View {
        BeansNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    group(
                        title: "搜索平台",
                        note: "上面这排按钮的顺序，不想要的可以藏起来",
                        keys: store.providerOrder,
                        isHidden: store.isHiddenProvider,
                        onToggle: { store.toggleProvider($0) },
                        onMove: { store.moveProvider($0, up: $1) }
                    )
                    group(
                        title: "结果类型",
                        note: "综合 / 单曲 / 歌手 / 专辑 / 歌单这一排",
                        keys: store.typeOrder,
                        isHidden: store.isHiddenType,
                        onToggle: { store.toggleType($0) },
                        onMove: { store.moveType($0, up: $1) }
                    )
                    Button {
                        BeansHaptics.tap()
                        withAnimation { store.reset() }
                    } label: {
                        Text("恢复默认")
                            .font(BeansFont.appFont(14, .medium))
                            .foregroundStyle(Color.beansAmber)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
            .beansScrollIndicatorsHidden()
            .navigationTitle("搜索栏排序与隐藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func group(
        title: String,
        note: String,
        keys: [String],
        isHidden: @escaping (String) -> Bool,
        onToggle: @escaping (String) -> Bool,
        onMove: @escaping (String, Bool) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(BeansFont.appFont(15, .semibold))
                .foregroundStyle(Color.beansLabel)
            Text(note)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
            VStack(spacing: 0) {
                ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                    HStack(spacing: 10) {
                        Text(key)
                            .font(BeansFont.appFont(15))
                            .foregroundStyle(isHidden(key) ? Color.beansComment : Color.beansLabel)
                        Spacer(minLength: 8)
                        Button {
                            BeansHaptics.tap()
                            withAnimation(.easeInOut(duration: 0.18)) { onMove(key, true) }
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.beansComment)
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)
                        .disabled(index == 0)
                        .opacity(index == 0 ? 0.3 : 1)

                        Button {
                            BeansHaptics.tap()
                            withAnimation(.easeInOut(duration: 0.18)) { onMove(key, false) }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.beansComment)
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)
                        .disabled(index == keys.count - 1)
                        .opacity(index == keys.count - 1 ? 0.3 : 1)

                        Button {
                            BeansHaptics.tap()
                            if onToggle(key) == false {
                                ToastCenter.shared.show("至少要留一个")
                            }
                        } label: {
                            Image(systemName: isHidden(key) ? "eye.slash" : "eye")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(isHidden(key) ? Color.beansComment : Color.beansAmber)
                                .frame(width: 38, height: 34)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background {
                        if index > 0 {
                            Rectangle()
                                .fill(Color.beansLabel.opacity(0.06))
                                .frame(height: 0.6)
                                .frame(maxHeight: .infinity, alignment: .top)
                        }
                    }
                }
            }
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}