import SwiftUI

/// 手动搜索歌手写真：不读缓存，现场搜一批，但仍然走和自动流程同一套筛选
///（900px 以上、100KB 以上、画面里正好一张脸），只有过了筛的图才会摆出来。
struct ArtistPortraitSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore

    let artistName: String
    let source: SongSource
    let isPinned: Bool
    let onSelect: (URL) -> Void
    let onClearPin: () -> Void

    @State private var keyword: String
    @State private var results: [URL] = []
    @State private var searching = false
    @State private var searchedOnce = false

    init(
        artistName: String,
        source: SongSource,
        isPinned: Bool,
        onSelect: @escaping (URL) -> Void,
        onClearPin: @escaping () -> Void
    ) {
        self.artistName = artistName
        self.source = source
        self.isPinned = isPinned
        self.onSelect = onSelect
        self.onClearPin = onClearPin
        _keyword = State(initialValue: artistName)
    }

    var body: some View {
        let _ = theme.accent
        NavigationView {
            VStack(spacing: 0) {
                searchBar
                content
            }
            .background(BeansLiquidSheetBackground())
            .navigationTitle("搜索写真")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isPinned {
                        Button("恢复自动") {
                            onClearPin()
                            dismiss()
                        }
                        .foregroundStyle(Color.beansComment)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task {
            if !searchedOnce { await search() }
        }
    }

    private var searchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.beansComment)
                    TextField("歌手名（可以改）", text: $keyword)
                        .font(BeansFont.appFont(14))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { Task { await search() } }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color.beansComment.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background { BeansSurface(shape: Capsule()) }

                Button {
                    Task { await search() }
                } label: {
                    if searching {
                        ProgressView().controlSize(.small)
                            .frame(width: 54, height: 34)
                    } else {
                        Text("搜索")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 54, height: 34)
                            .background(Capsule().fill(Color.beansAmber))
                    }
                }
                .buttonStyle(.plain)
                .disabled(searching)
            }

            Text("只看 900px 以上、画面里正好一张脸的图，搜完再出结果")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        if searching {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在搜图并逐张筛选，稍等一下")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if results.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: searchedOnce ? "photo.on.rectangle.angled" : "sparkle.magnifyingglass")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.beansComment.opacity(0.6))
                Text(searchedOnce ? "没搜到合格的写真，换个关键词试试" : "点搜索开始找写真")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(results, id: \.absoluteString) { url in
                        Button {
                            onSelect(url)
                            dismiss()
                        } label: {
                            PortraitThumb(url: url)
                        }
                        .buttonStyle(GlassPressButtonStyle(scale: 0.96))
                    }
                }
                .padding(16)
            }
        }
    }

    private func search() async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searching = true
        let found = await ArtistPortraitStore.shared.searchPortraits(keyword: trimmed)
        results = found
        searchedOnce = true
        searching = false
    }
}

/// 搜索结果的缩略图：走封面那套磁盘缓存，已经是下过的图，不用再下一次
private struct PortraitThumb: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(height: 148)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.10), lineWidth: 0.8)
        }
        .task(id: url) {
            if let cached = BeansCoverImageStore.memoryImage(for: url) ?? BeansCoverImageStore.cachedImage(for: url) {
                image = cached.preparingThumbnail(of: CGSize(width: 260, height: 340)) ?? cached
                return
            }
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue("https://cn.bing.com/", forHTTPHeaderField: "Referer")
            guard let (data, response) = try? await BeansCoverImageStore.session.data(for: request),
                  let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
                  let full = UIImage(data: data) else { return }
            BeansCoverImageStore.persist(data: data, for: url)
            BeansCoverImageStore.memoryCache.setObject(full, forKey: url as NSURL)
            image = full.preparingThumbnail(of: CGSize(width: 260, height: 340)) ?? full
        }
    }
}