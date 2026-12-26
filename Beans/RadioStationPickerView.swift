import SwiftUI

/// 播放页左上角的选台面板：可以手动挑任意一个台。
/// 中央台和各地区默认都是收起的，点哪个开哪个，省得满屏台名滚半天。
struct RadioStationPickerView: View {
    @EnvironmentObject private var radio: RadioManager
    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""
    /// 当前展开的地区（中央台用空字符串当 key）
    @State private var expanded: Set<String> = []

    private var trimmed: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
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
                } else {
                    let results = radio.search(trimmed)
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
    }

    private func row(_ station: RadioStation, context: [RadioStation]) -> some View {
        Button {
            radio.setContext(context)
            radio.play(station)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                StationCover(urlString: station.cover, size: 38)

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