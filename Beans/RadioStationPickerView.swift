import SwiftUI

/// 播放页左上角的选台面板：可以手动挑任意一个台。
/// 中央台和各地区默认都是收起的，点哪个开哪个，省得满屏台名滚半天。
struct RadioStationPickerView: View {
    @EnvironmentObject private var radio: RadioManager
    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""
    /// 当前展开的地区（中央台用空字符串当 key）
    @State private var expanded: Set<String> = []
    /// 打开时要滚到哪一组
    @State private var scrollTarget: String?

    private var trimmed: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                if trimmed.isEmpty {
                    group(key: "", title: "中央台", stations: CentralRadio.stations)

                    ForEach(RadioStationCatalog.provinces, id: \.self) { province in
                        group(
                            key: province,
                            title: province,
                            stations: RadioStationCatalog.stations(in: province)
                        )
                    }

                    // 配置里的网络电台，按组收在这里，和首页那一块保持一致
                    ForEach(Array(RadioCatalogStore.groupedNetworks.enumerated()), id: \.offset) { pair in
                        let groupName = pair.element.0
                        let stations = pair.element.1.map(\.station)
                        group(key: "net-\(groupName)", title: "网络·\(groupName)", stations: stations)
                    }
                } else {
                    let local = radio.search(trimmed)
                    let nets = RadioCatalogStore.searchNetworks(trimmed).map(\.station)
                    let results = nets + local
                    Section {
                        if results.isEmpty {
                            Text("没找到这个台，换个关键词试试")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(results.prefix(80)) { station in
                                row(station, context: results)
                            }
                        }
                    } header: {
                        Text("找到 \(results.count) 个")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(
                text: $keyword,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "台名、城市或频率"
            )
            .navigationTitle("选择电台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                // 正在听哪个地区，打开就直接站在那儿，不从顶上滑下来
                openCurrentRegion()
                guard let target = scrollTarget else { return }
                // 布局没稳时先跳一次，稳了再补一次；都不带动画
                DispatchQueue.main.async {
                    proxy.scrollTo(target, anchor: .top)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            }
        }
    }

    // MARK: - 打开就定位到正在听的地区

    private func openCurrentRegion() {
        guard expanded.isEmpty, let station = radio.currentStation else { return }
        if station.isNetwork {
            guard let hit = RadioCatalogStore.groupedNetworks.first(where: { pair in
                pair.1.contains { $0.station.resId == station.resId }
            }) else { return }
            expanded.insert("net-\(hit.0)")
            scrollTarget = "region-net-\(hit.0)"
        } else if station.isCentral {
            expanded.insert("")
            scrollTarget = "region-"
        } else {
            expanded.insert(station.province)
            scrollTarget = "region-\(station.province)"
        }
    }

    /// 一组可折叠的地区
    private func group(key: String, title: String, stations: [RadioStation]) -> some View {
        let isOpen = expanded.contains(key)
        return Section {
            if isOpen {
                ForEach(stations) { station in
                    row(station, context: stations)
                }
            }
        } header: {
            Button {
                BeansHaptics.tap()
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isOpen { expanded.remove(key) } else { expanded.insert(key) }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    Text("\(stations.count) 个台")
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .font(.footnote)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .textCase(nil)
        }
        .id("region-\(key)")
    }

    private func row(_ station: RadioStation, context: [RadioStation]) -> some View {
        Button {
            radio.setContext(context)
            radio.play(station)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                StationCover(urlString: station.cover, size: 38, title: station.name)

                VStack(alignment: .leading, spacing: 2) {
                    Text(station.name)
                        .font(.body)
                        .lineLimit(1)
                    Text(station.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if radio.currentStation?.resId == station.resId {
                    Image(systemName: radio.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }
}