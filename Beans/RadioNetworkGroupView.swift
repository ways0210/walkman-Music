import SwiftUI

/// 网络电台的某个分组列表（河南网络台 / AsiaFM / 国外电台……）。
///
/// 和省市电台页是一个规格：上面没有搜索框（首页那个搜索已经能搜到），
/// 下面一行一个台，点一下就开始播，同时进播放页。
struct RadioNetworkGroupView: View {
    @EnvironmentObject private var radio: RadioManager

    let group: String
    var onSelect: (RadioStation, [RadioStation]) -> Void = { _, _ in }

    private var list: [NetworkStation] {
        RadioCatalogStore.current.networks.filter { $0.group == group }
    }

    var body: some View {
        List {
            if list.isEmpty {
                Text("这一组暂时没有台，配置里可能刚改过，回上一页再看一次")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(list) { item in
                        row(item, context: list.map(\.station))
                    }
                } header: {
                    HStack {
                        Text(group)
                        Spacer()
                        Text("\(list.count) 个台")
                            .font(.caption.weight(.regular))
                            .foregroundStyle(.secondary)
                    }
                    .textCase(nil)
                } footer: {
                    Text("网络直播台。地址来自远程配置，某一条打不开的话告诉我台名，我换线路。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(group)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ item: NetworkStation, context: [RadioStation]) -> some View {
        let playing = radio.currentStation?.resId == item.id
        return Button {
            radio.setContext(context)
            radio.play(item.station)
            onSelect(item.station, context)
        } label: {
            HStack(spacing: 12) {
                StationCover(urlString: item.cover ?? "", size: 42, title: item.name)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.body)
                        .foregroundStyle(playing ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                    Text(subtitle(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if playing {
                    Image(systemName: radio.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func subtitle(_ item: NetworkStation) -> String {
        if let note = item.note, !note.isEmpty { return note }
        return group
    }
}
