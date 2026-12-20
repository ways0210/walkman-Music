import SwiftUI

/// 手动搜歌词：当前平台搜不到时，去别的平台（已登录的优先）按歌名 + 歌手捞。
struct LyricSearchSheet: View {
    let initialName: String
    let initialArtist: String
    let onUse: (CrossPlatformLyricHit) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var artist: String
    @State private var results: [CrossPlatformLyricHit] = []
    @State private var searching = false
    @State private var searched = false

    init(name: String, artist: String, onUse: @escaping (CrossPlatformLyricHit) -> Void) {
        self.initialName = name
        self.initialArtist = artist
        self.onUse = onUse
        _name = State(initialValue: name)
        _artist = State(initialValue: artist)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    field(title: "歌曲", text: $name)
                    field(title: "歌手", text: $artist)

                    Button {
                        BeansHaptics.tap()
                        Task { await search() }
                    } label: {
                        HStack {
                            Spacer()
                            if searching {
                                ProgressView().tint(.white)
                            } else {
                                Text("搜索")
                                    .font(BeansFont.appFont(16, .semibold))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 12)
                        .background(Color.accentColor)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(searching)

                    if searching && results.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在其它平台找歌词…")
                                .font(BeansFont.appFont(13))
                                .foregroundStyle(Color.beansComment)
                        }
                        .padding(.top, 6)
                    } else if searched && results.isEmpty {
                        EmptyStateView(icon: "text.magnifyingglass", text: "其它平台也没找到，换个歌名或只填歌手试试")
                    }

                    ForEach(results) { hit in
                        card(hit)
                    }
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .background(LinearGradient.beansBackdrop.ignoresSafeArea())
            .navigationTitle("搜索歌词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
            }
            .task {
                if results.isEmpty && !searched {
                    await search()
                }
            }
        }
        .presentationDetents([.large])
    }

    private func field(title: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(BeansFont.appFont(14, .medium))
                .foregroundStyle(Color.beansComment)
                .frame(width: 38, alignment: .leading)
            TextField(title, text: text)
                .font(BeansFont.appFont(15))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.beansGlassFill)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func card(_ hit: CrossPlatformLyricHit) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(hit.platform)
                    .font(BeansFont.appFont(11, .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.beansAmber.opacity(0.14))
                    .clipShape(Capsule())
                Text("\(hit.songName) · \(hit.artist)")
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                Spacer(minLength: 6)
            }
            Text(hit.preview)
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
                .lineSpacing(2)
                .lineLimit(6)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                BeansHaptics.success()
                onUse(hit)
                dismiss()
            } label: {
                Text("使用")
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 8)
                    .background(Color.accentColor)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @MainActor
    private func search() async {
        let songName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !songName.isEmpty || !artist.isEmpty else { return }
        searching = true
        let hits = await CrossPlatformLyricService.search(
            name: songName,
            artist: artist.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        results = hits
        searching = false
        searched = true
    }
}