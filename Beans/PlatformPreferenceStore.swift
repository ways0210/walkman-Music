import SwiftUI
import Combine

/// 用户选择需要显示的平台。只控制入口可见性，不删除平台能力。
final class PlatformPreferenceStore: ObservableObject {
    static let shared = PlatformPreferenceStore()

    private static let key = "beans.enabledPlatforms.v1"
    private static let orderKey = "beans.platformOrder.v1"

    @Published private(set) var selectedRaw: Set<String>
    @Published var orderedRaw: [String]

    /// 仅隐藏页面顶部的平台切换控件，不影响平台启用状态或后台加载能力。
    static let hidePickerKey = "beans.hidePlatformPicker"

    var changes: AnyPublisher<Set<String>, Never> { $selectedRaw.eraseToAnyPublisher() }

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        var selected = saved.isEmpty
            ? Set(SearchProvider.activeCases.map(\.rawValue))
            : Set(saved.map(Self.migrateRawValue))
        selectedRaw = selected
        orderedRaw = UserDefaults.standard.stringArray(forKey: Self.orderKey)?
            .map(Self.migrateRawValue) ?? []
        normalize()
        normalizeOrder()
    }

    var enabledSearchProviders: [SearchProvider] {
        let list = orderedSearchProviders
            .filter { SearchProvider.activeCases.contains($0) }
            .filter { selectedRaw.contains($0.rawValue) }
        return list.isEmpty ? [.netease] : list
    }

    var enabledLibraryProviders: [LibraryProvider] {
        let providers = enabledSearchProviders.filter { $0 != .qishui }.compactMap { provider in
            LibraryProvider(rawValue: provider.rawValue)
        }
        return providers.isEmpty ? [.netease] : providers
    }

    var summaryText: String {
        enabledSearchProviders.map(\.rawValue).joined(separator: " / ")
    }

    func isEnabled(_ provider: SearchProvider) -> Bool {
        guard !SearchProvider.retiredCases.contains(provider) else { return false }
        return selectedRaw.contains(provider.rawValue)
    }

    func isEnabled(_ provider: LibraryProvider) -> Bool {
        isEnabled(provider.searchProvider)
    }

    func set(_ provider: SearchProvider, enabled: Bool) {
        if enabled {
            selectedRaw.insert(provider.rawValue)
        } else if selectedRaw.count > 1 {
            selectedRaw.remove(provider.rawValue)
        }
        normalize()
        save()
    }

    func ensureVisible(_ provider: SearchProvider) -> SearchProvider {
        isEnabled(provider) ? provider : enabledSearchProviders.first ?? .netease
    }

    func ensureVisible(_ provider: LibraryProvider) -> LibraryProvider {
        enabledLibraryProviders.contains(provider) ? provider : enabledLibraryProviders.first ?? .netease
    }

    func resetToDefault() {
        selectedRaw = Set(SearchProvider.activeCases.map(\.rawValue))
        resetOrder()
        save()
    }

    func resetOrder() {
        orderedRaw = SearchProvider.activeCases.map(\.rawValue)
        saveOrder()
        objectWillChange.send()
    }

    var orderedSearchProviders: [SearchProvider] {
        orderedRaw.compactMap(SearchProvider.init(rawValue:))
    }

    func moveProviders(from offsets: IndexSet, to destination: Int) {
        orderedRaw.move(fromOffsets: offsets, toOffset: destination)
        normalizeOrder()
        saveOrder()
        objectWillChange.send()
    }

    private func normalize() {
        let allowed = Set(SearchProvider.activeCases.map(\.rawValue))
        selectedRaw = selectedRaw.intersection(allowed)
        if selectedRaw.isEmpty {
            selectedRaw = [SearchProvider.netease.rawValue]
        }
    }

    private func save() {
        UserDefaults.standard.set(Array(selectedRaw), forKey: Self.key)
    }

    private func normalizeOrder() {
        let defaults = SearchProvider.activeCases.map(\.rawValue)
        var result = orderedRaw.filter { defaults.contains($0) }
        for raw in defaults where !result.contains(raw) {
            result.append(raw)
        }
        orderedRaw = result
    }

    private func saveOrder() {
        UserDefaults.standard.set(orderedRaw, forKey: Self.orderKey)
    }

    private static func migrateRawValue(_ raw: String) -> String {
        raw == "网易云" ? SearchProvider.netease.rawValue : raw
    }
}

extension LibraryProvider {
    var searchProvider: SearchProvider {
        switch self {
        case .netease: return .netease
        case .qq: return .qq
        case .kugou: return .kugou
        case .qishui: return .qishui
        case .bilibili: return .bilibili
        }
    }
}

struct PlatformPreferencePicker: View {
    @ObservedObject private var store = PlatformPreferenceStore.shared

    var body: some View {
        VStack(spacing: 10) {
            ForEach(store.orderedSearchProviders) { provider in
                Button {
                    BeansHaptics.select()
                    store.set(provider, enabled: !store.isEnabled(provider))
                } label: {
                    HStack(spacing: 12) {
                        if let imageName = provider.brandImageName {
                            Image(imageName)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 28, height: 28)
                        } else {
                            Image(systemName: provider.icon)
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(provider.rawValue))
                                .font(BeansFont.appFont(14, .semibold))
                                .foregroundStyle(Color.beansLabel)
                                Text(LocalizedStringKey(store.isEnabled(provider) ? "已显示" : "已隐藏"))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                        Spacer()
                        Image(systemName: store.isEnabled(provider) ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(store.isEnabled(provider) ? Color.beansAmber : Color.beansComment)
                    }
                    .padding(12)
                    .background {
                        ZStack {
                            BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous), forceLiquid: true)
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(store.isEnabled(provider) ? Color.beansAmber.opacity(0.14) : Color.clear)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(store.isEnabled(provider) ? Color.beansAmber.opacity(0.35) : Color.beansComment.opacity(0.12), lineWidth: 0.8)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

extension SearchProvider {
    /// 已下线平台：不再出现在任何选择器、列表和搜索入口里。
    /// 汽水音乐已接回（搜索走官方 luna 接口），只留 B 站下线。
    static let retiredCases: Set<SearchProvider> = [.bilibili]

    static var activeCases: [SearchProvider] {
        allCases.filter { !retiredCases.contains($0) }
    }
}

extension LibraryProvider {
    static var activeCases: [LibraryProvider] {
        // 库页只放有账号/歌单的平台：汽水只有搜索和热歌榜，没有「我的收藏」，不进库页
        allCases.filter { !SearchProvider.retiredCases.contains($0.searchProvider) && $0 != .qishui }
    }
}
