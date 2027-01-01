import SwiftUI

/// 一个地区的电台列表。
///
/// - 央广（province 传空字符串）：一层，19 个国家级频率
/// - 地方台：按城市分组，每组一个 Section，不再层层折叠
struct RadioRegionView: View {
    @EnvironmentObject private var radio: RadioManager

    /// 省名。空字符串表示央广
    let province: String
    var onSelect: (RadioStation, [RadioStation]) -> Void = { _, _ in }

    /// 每个台正在播什么
    @State private var liveMap: [String: RadioLiveInfo] = [:]

    private var isCentral: Bool { province.isEmpty }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if isCentral {
                    Section {
                        ForEach(CentralRadio.stations) { station in
                            row(station, context: CentralRadio.stations)
                                .id("st-\(station.resId)")
                        }
                    } header: {
                        Text("中央台")
                    } footer: {
                        Text("19 个国家级频率，直播流来自央广云听官方。点台名进去可以看回听。")
                    }
                } else {
                    ForEach(RadioStationCatalog.cities(in: province), id: \.self) { city in
                        Section {
                            ForEach(RadioStationCatalog.stations(in: province, city: city)) { station in
                                row(
                                    station,
                                    context: RadioStationCatalog.stations(in: province, city: city)
                                )
                                .id("st-\(station.resId)")
                            }
                        } header: {
                            HStack {
                                Text(city)
                                Spacer()
                                Text("\(RadioStationCatalog.stations(in: province, city: city).count) 个台")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(isCentral ? "中央台" : province)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: province) {
                if isCentral {
                    // 央广的台蜻蜓接口里没有，得按台去问央广自己的当天编排
                    liveMap = await RadioNowPlayingService.fetchCentral()
                } else {
                    liveMap = await RadioNowPlayingService.fetch(province: province)
                }

                // 正在听的就是这个地区的台，自动滚到它
                if let current = radio.currentStation {
                    let belongs = isCentral ? current.isCentral : (current.province == province)
                    if belongs {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo("st-\(current.resId)", anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func row(_ station: RadioStation, context: [RadioStation]) -> some View {
        Button {
            onSelect(station, context)
        } label: {
            HStack(spacing: 12) {
                StationCover(urlString: station.cover, size: 42, title: station.name)

                VStack(alignment: .leading, spacing: 3) {
                    Text(station.name)
                        .font(.body)
                        .lineLimit(1)

                    subtitleLine(station)
                }

                Spacer(minLength: 8)

                if radio.currentStation?.resId == station.resId {
                    Image(systemName: radio.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func subtitleLine(_ station: RadioStation) -> some View {
        if let live = RadioNowPlayingService.liveInfo(for: station, in: liveMap) {
            HStack(spacing: 4) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.accentColor)
                Text(live.showTitle)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                Text(live.timeText)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .font(.caption)
        } else if station.isCentral {
            Text("官方直播 · 云听")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            Text(station.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// 首页的地区小方格：中间显示地区名，下面显示台数
struct RegionTile: View {
    let name: String
    let count: Int
    var highlighted: Bool = false

    var body: some View {
        VStack(spacing: 3) {
            Text(name)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text("\(count) 个台")
                .font(.system(size: 10.5))
                .foregroundStyle(highlighted ? Color.accentColor.opacity(0.85) : Color.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 60)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.tertiarySystemFill))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(highlighted ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1.4)
        )
    }
}
