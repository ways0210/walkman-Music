import SwiftUI

/// 播放页左上角的选台面板：可以手动挑任意一个台。
struct RadioStationPickerView: View {
    @EnvironmentObject private var radio: RadioManager
    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""

    private var trimmed: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                if trimmed.isEmpty {
                    Section {
                        ForEach(CentralRadio.stations) { station in
                            row(station, context: CentralRadio.stations)
                        }
                    } header: {
                        Text("中央台")
                    }

                    ForEach(RadioStationCatalog.provinces, id: \.self) { province in
                        Section {
                            ForEach(RadioStationCatalog.stations(in: province)) { station in
                                row(station, context: RadioStationCatalog.stations(in: province))
                            }
                        } header: {
                            Text(province)
                        }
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
