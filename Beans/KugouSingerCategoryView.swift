import SwiftUI

// MARK: - 歌手分类（华语 / 粤语 / 闽南语 / 韩国 / 日本 / 欧美 / 其他）
//
// 数据来自酷狗 ocean/v6/singer/list：一次请求返回这个分类「热门 + A~Z」的全部歌手，
// 同时把语种和性别的筛选字典（enu_list）一起带回来，所以这两排胶囊不用写死。
// 切分类时才重新请求，结果按分类缓存 30 分钟；行里只画当前屏幕附近的人（LazyVStack）。

@MainActor
final class KugouSingerCategoryCache {
    static let shared = KugouSingerCategoryCache()
    private var storage: [String: (result: KugouSingerCategoryResult, savedAt: Date)] = [:]
    private let ttl: TimeInterval = 30 * 60

    func cached(_ key: String) -> KugouSingerCategoryResult? {
        guard let item = storage[key],
              Date().timeIntervalSince(item.savedAt) < ttl else { return nil }
        return item.result
    }

    func save(_ result: KugouSingerCategoryResult, key: String) {
        storage[key] = (result, Date())
        // 分类很多，只留最近 6 份，避免一直攒着
        if storage.count > 6,
           let oldest = storage.min(by: { $0.value.savedAt < $1.value.savedAt })?.key {
            storage.removeValue(forKey: oldest)
        }
    }
}

@MainActor
struct KugouSingerCategoryView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var favorites: FavoritesStore

    @State private var groups: [KugouSingerCategoryGroup] = []
    @State private var types: [KugouSingerFilter] = []
    @State private var sexTypes: [KugouSingerFilter] = []
    @State private var selectedTypeIndex = 1
    @State private var selectedSexIndex = 0
    @State private var loading = true
    @State private var errorText = ""
    @State private var selectedSinger: Artist?

    private var currentFilter: KugouSingerFilter? {
        types.indices.contains(selectedTypeIndex) ? types[selectedTypeIndex] : nil
    }

    private var currentSex: KugouSingerFilter? {
        sexTypes.indices.contains(selectedSexIndex) ? sexTypes[selectedSexIndex] : nil
    }

    private var cacheKey: String {
        "\(currentFilter?.type ?? 1)-\(currentSex?.type ?? 0)-\(currentFilter?.musician ?? 0)"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                content
            }
            .navigationTitle("歌手分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task {
            if loading { await load() }
        }
        .fullScreenCover(item: $selectedSinger) { artist in
            ArtistHomeSheet(artist: artist)
                .environmentObject(theme)
                .environmentObject(auth)
                .environmentObject(favorites)
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            filterBar
            if loading && groups.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读歌手列表…")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                emptyState
            } else {
                singerScroll
            }
        }
    }

    private var filterBar: some View {
        VStack(spacing: 8) {
            capsuleRow(items: types, selectedIndex: $selectedTypeIndex) {
                Task { await load() }
            }
            capsuleRow(items: sexTypes, selectedIndex: $selectedSexIndex) {
                Task { await load() }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private func capsuleRow(
        items: [KugouSingerFilter],
        selectedIndex: Binding<Int>,
        onChange: @escaping () -> Void
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let selected = selectedIndex.wrappedValue == index
                    Button {
                        guard selectedIndex.wrappedValue != index else { return }
                        BeansHaptics.tap()
                        selectedIndex.wrappedValue = index
                        onChange()
                    } label: {
                        Text(item.label)
                            .font(BeansFont.appFont(13, selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.white : Color.beansLabel)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background {
                                if selected {
                                    Capsule().fill(Color.beansAmber)
                                } else {
                                    Capsule().fill(Color.beansGlassFill)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var singerScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        Text(group.title)
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.beansComment)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                            .padding(.bottom, 6)
                            .id(group.id)
                        ForEach(group.singers) { singer in
                            singerRow(singer)
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            .beansScrollIndicatorsHidden()
            .overlay(alignment: .trailing) {
                indexBar(proxy: proxy)
            }
        }
    }

    private func singerRow(_ singer: KugouSingerItem) -> some View {
        Button {
            BeansHaptics.tap()
            selectedSinger = Artist(
                id: singer.id,
                name: singer.name,
                coverURL: singer.coverURL,
                source: .kugou
            )
        } label: {
            HStack(spacing: 12) {
                BeansAvatarView(remoteURL: singer.coverURL, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(singer.name)
                            .font(BeansFont.appFont(15, .medium))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                        if singer.isSettled {
                            Text("已入驻")
                                .font(BeansFont.appFont(10, .semibold))
                                .foregroundStyle(Color.beansAmber)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.beansAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    if !fansText(singer.fansCount).isEmpty {
                        Text("粉丝：\(fansText(singer.fansCount))")
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 右侧字母索引：点一下跳到对应分组
    private func indexBar(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 1) {
            ForEach(groups) { group in
                Button {
                    BeansHaptics.tap()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(group.id, anchor: .top)
                    }
                } label: {
                    Text(group.title == "热门" ? "热" : group.title)
                        .font(BeansFont.appFont(9, .semibold, .rounded))
                        .foregroundStyle(Color.beansComment.opacity(0.85))
                        .frame(width: 16, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.trailing, 2)
        .padding(.vertical, 6)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Color.beansComment)
            Text(errorText.isEmpty ? "这个分类暂时没有歌手" : errorText)
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
            Button("重试") {
                BeansHaptics.tap()
                Task { await load(force: true) }
            }
            .font(BeansFont.appFont(13, .semibold))
            .foregroundStyle(Color.beansAmber)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func fansText(_ count: Int) -> String {
        guard count > 0 else { return "" }
        if count >= 100_000_000 {
            return String(format: "%.1f亿", Double(count) / 100_000_000)
        }
        if count >= 10_000 {
            return String(format: "%.1f万", Double(count) / 10_000)
        }
        return "\(count)"
    }

    // MARK: - 数据

    @MainActor
    private func load(force: Bool = false) async {
        let key = cacheKey
        if !force, let cached = KugouSingerCategoryCache.shared.cached(key) {
            apply(cached)
            loading = false
            return
        }
        if groups.isEmpty { loading = true }
        errorText = ""
        do {
            let result = try await KugouMusicAPI.shared.singerCategory(
                type: currentFilter?.type ?? 1,
                sex: currentSex?.type ?? 0,
                musician: currentFilter?.musician ?? 0,
                hotSize: 200
            )
            KugouSingerCategoryCache.shared.save(result, key: key)
            apply(result)
            if groups.isEmpty { errorText = "歌手列表没读出来，稍后再试" }
        } catch {
            errorText = "歌手列表没读出来，稍后再试"
        }
        loading = false
    }

    private func apply(_ result: KugouSingerCategoryResult) {
        if !result.types.isEmpty, types.count != result.types.count {
            types = result.types
        }
        if !result.sexTypes.isEmpty, sexTypes.count != result.sexTypes.count {
            sexTypes = result.sexTypes
        }
        groups = result.groups
    }
}
