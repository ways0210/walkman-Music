import SwiftUI

/// 电台入口页。
///
/// 三块内容，跟歌曲完全分开：
/// 1. 我的电台——收藏的台，横向大卡片，点一下就换台；
/// 2. 我的节目——收藏的回听节目（央广录音，永久有效）；
/// 3. 全国电台——省份默认折叠，点开是城市，再点开才是台。
/// 电台内部的页面路由
enum RadioRoute: Hashable {
    case player
}

struct RadioHomeView: View {
    @EnvironmentObject private var radio: RadioManager

    @State private var searchText = ""
    @State private var expandedProvinces: Set<String> = []
    @State private var expandedCities: Set<String> = []
    @State private var path: [RadioRoute] = []

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if isSearching {
                    searchSection
                } else {
                    favoriteSection
                    programSection
                    catalogSection
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("电台")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "台名、城市或频率")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        radio.exit()
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 16, weight: .semibold))
                            Text("返回")
                        }
                    }
                    .accessibilityLabel("返回音乐")
                }
            }
            .navigationDestination(for: RadioRoute.self) { _ in
                RadioPlayerView()
                    .environmentObject(radio)
            }
        }
    }

    // MARK: - 搜索结果

    private var searchSection: some View {
        Section {
            let results = radio.search(searchText)
            if results.isEmpty {
                Text("没找到这个台，换个关键词试试")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(results.prefix(60)) { station in
                    stationRow(station)
                }
                if results.count > 60 {
                    Text("还有 \(results.count - 60) 个结果，把关键词再写具体一点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("搜索结果 \(radio.search(searchText).count) 个")
        }
    }

    // MARK: - 我的电台

    private var favoriteSection: some View {
        Section {
            if radio.favoriteStations.isEmpty {
                Text("还没有收藏的电台，往下翻到「全国电台」挑一个")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(radio.favoriteStations) { station in
                            Button {
                                tune(to: station)
                            } label: {
                                FavoriteStationCard(
                                    station: station,
                                    isPlaying: radio.currentStation?.resId == station.resId && radio.isPlaying
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(height: 176)
            }
        } header: {
            Text("我的电台")
        }
    }

    // MARK: - 我的节目

    private var programSection: some View {
        Section {
            if radio.favoritePrograms.isEmpty {
                Text("还没有收藏的节目")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(radio.favoritePrograms) { program in
                    Button {
                        radio.play(program)
                        if path.last != .player { path.append(.player) }
                    } label: {
                        HStack(spacing: 12) {
                            StationCover(urlString: program.cover, size: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(program.title)
                                    .font(.body)
                                    .lineLimit(1)
                                Text("\(program.stationName) · \(program.timeRangeText)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("我的节目")
        }
    }

    // MARK: - 全国电台

    private var catalogSection: some View {
        Section {
            ForEach(RadioStationCatalog.provinces, id: \.self) { province in
                DisclosureGroup(isExpanded: expandedBinding(for: province, in: $expandedProvinces)) {
                    ForEach(RadioStationCatalog.cities(in: province), id: \.self) { city in
                        DisclosureGroup(isExpanded: expandedBinding(for: "\(province)/\(city)", in: $expandedCities)) {
                            ForEach(RadioStationCatalog.stations(in: province, city: city)) { station in
                                stationRow(station)
                            }
                        } label: {
                            Text(city)
                                .font(.subheadline)
                        }
                    }
                } label: {
                    HStack {
                        Text(province)
                        Spacer()
                        Text("\(RadioStationCatalog.stations(in: province).count) 个台")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("全国电台")
        } footer: {
            Text("共 \(RadioStationCatalog.all.count) 个台，数据来自蜻蜓 FM。台表内置在本地，选台不需要联网。")
        }
    }

    // MARK: - 行

    private func stationRow(_ station: RadioStation) -> some View {
        Button {
            tune(to: station)
        } label: {
            HStack(spacing: 12) {
                StationCover(urlString: station.cover, size: 42)
                VStack(alignment: .leading, spacing: 3) {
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
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 交互

    private func tune(to station: RadioStation) {
        radio.play(station)
        if path.last != .player { path.append(.player) }
    }

    private func expandedBinding(for key: String, in set: Binding<Set<String>>) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(key) },
            set: { isOpen in
                if isOpen {
                    set.wrappedValue.insert(key)
                } else {
                    set.wrappedValue.remove(key)
                }
            }
        )
    }
}

// MARK: - 收藏电台的大卡片

private struct FavoriteStationCard: View {
    let station: RadioStation
    let isPlaying: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StationCover(urlString: station.cover, size: 116)
                .overlay(alignment: .bottomTrailing) {
                    if isPlaying {
                        Image(systemName: "waveform")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(Circle().fill(Color.accentColor))
                            .padding(6)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(station.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(station.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 116, alignment: .leading)
        }
    }
}

// MARK: - 台标

struct StationCover: View {
    let urlString: String
    var size: CGFloat = 48

    init(urlString: String, size: CGFloat = 48) {
        self.urlString = urlString
        self.size = size
    }

    init(station: RadioStation, size: CGFloat = 48) {
        self.urlString = station.cover
        self.size = size
    }

    private var corner: CGFloat { size * 0.2 }

    var body: some View {
        Group {
            if let url = URL(string: urlString), !urlString.isEmpty {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(Color.secondary.opacity(0.12))
            .overlay {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(.secondary)
            }
    }
}
