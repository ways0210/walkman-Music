import SwiftUI
import PhotosUI

/// 手动搜索歌手写真：不读缓存，现场搜一批，但仍然走和自动流程同一套筛选
///（900px 以上、100KB 以上、画面里正好一张脸），只有过了筛的图才会摆出来。
/// 也能从相册传自己的图，传过的会单独排在上面，和网络搜到的用分割线分开。
struct ArtistPortraitSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @ObservedObject private var photoLibrary = ArtistPhotoLibrary.shared

    let artistName: String
    let source: SongSource
    let isPinned: Bool
    let onSelect: (URL) -> Void
    let onApplyRotation: ([URL]) -> Void
    let onClearPin: () -> Void

    @State private var keyword: String
    @State private var results: [URL] = []
    @State private var searching = false
    @State private var searchedOnce = false
    /// 多选：选两张及以上才出现「下载」按钮，下载后作为轮换池
    @State private var selected: Set<String> = []
    @State private var downloading = false

    @State private var localPhotos: [URL] = []
    /// 已经点过「应用」（本地 + 选中的网络图合成一组）
    @State private var appliedMix = false
    @State private var applying = false
    @State private var showPhotoPicker = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var importing = false

    init(
        artistName: String,
        source: SongSource,
        isPinned: Bool,
        onSelect: @escaping (URL) -> Void,
        onApplyRotation: @escaping ([URL]) -> Void,
        onClearPin: @escaping () -> Void
    ) {
        self.artistName = artistName
        self.source = source
        self.isPinned = isPinned
        self.onSelect = onSelect
        self.onApplyRotation = onApplyRotation
        self.onClearPin = onClearPin
        _keyword = State(initialValue: artistName)
    }

    private var localLimitReached: Bool {
        localPhotos.count >= ArtistPhotoLibrary.maxPerArtist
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
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 14) {
                        uploadButton
                        if selected.count >= 2 {
                            Button {
                                Task { await downloadSelection() }
                            } label: {
                                if downloading {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label("下载", systemImage: "arrow.down.circle")
                                }
                            }
                            .disabled(downloading)
                        }
                    }
                }
                // 没内容时干脆不建这个位置，否则 iOS 26 会画出一个空的白色圆圈
                if !localPhotos.isEmpty || !selected.isEmpty || isPinned {
                    ToolbarItem(placement: .confirmationAction) {
                        HStack(spacing: 12) {
                            if !localPhotos.isEmpty || !selected.isEmpty {
                                applyButton
                            }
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
            }
        }
        .navigationViewStyle(.stack)
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $pickerItems,
            maxSelectionCount: max(1, ArtistPhotoLibrary.maxPerArtist - localPhotos.count),
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await importPicked(items) }
        }
        .onAppear { reloadLocal() }
        .onChange(of: photoLibrary.revision) { _, _ in reloadLocal() }
        .task {
            if !searchedOnce { await search() }
        }
    }

    // MARK: - 工具栏「应用」

    /// 只有本地上传过照片才出现：不点它只用本地那几张，
    /// 点了才把选中的网络图叠进本地这组一起轮换。
    private var applyButton: some View {
        Button {
            guard !applying else { return }
            if selected.isEmpty {
                BeansHaptics.tap()
                ToastCenter.shared.show("先在下面挑 1 张以上网络图，再点应用")
                return
            }
            Task { await applySelection() }
        } label: {
            HStack(spacing: 4) {
                if applying {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: appliedMix ? "checkmark.circle.fill" : "square.on.square")
                        .font(.system(size: 12, weight: .semibold))
                    Text(appliedMix ? "已应用" : "应用")
                        .font(BeansFont.appFont(14, .semibold))
                }
            }
            .foregroundStyle(selected.isEmpty ? Color.beansComment.opacity(0.55) : Color.beansAmber)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(
                    (selected.isEmpty ? Color.beansComment : Color.beansAmber).opacity(0.16)
                )
            )
        }
        .buttonStyle(.plain)
        .disabled(applying)
    }

    // MARK: - 工具栏上传

    private var uploadButton: some View {
        Button {
            guard !importing else { return }
            if localLimitReached {
                BeansHaptics.tap()
                ToastCenter.shared.show("最多只能存 10 张，删掉几张再传")
                return
            }
            showPhotoPicker = true
        } label: {
            if importing {
                ProgressView().controlSize(.small)
            } else {
                Label("上传", systemImage: "photo.badge.plus")
                    .labelStyle(.titleAndIcon)
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(localLimitReached ? Color.beansComment.opacity(0.45) : Color.beansAmber)
            }
        }
        .buttonStyle(.plain)
        .disabled(importing)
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

            Text("点一张直接替换，长按多选 2 张以上可下载当轮换；从相册传自己的图会自动优先用，想和网络图一起轮换就挑好再点右上角「应用」")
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
        if searching && localPhotos.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在搜图并逐张筛选，稍等一下")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !localPhotos.isEmpty {
                        sectionTitle("本地写真", subtitle: "点一下设为背景 · 点右上角 ✕ 删除（\(localPhotos.count)/\(ArtistPhotoLibrary.maxPerArtist)）")
                        grid(localPhotos, isLocal: true)
                        Divider()
                            .opacity(0.5)
                            .padding(.vertical, 4)
                        if !results.isEmpty {
                            sectionTitle("网络搜索", subtitle: "长按多选，选好点右上角「应用」和本地一起轮换")
                        }
                    }

                    if searching {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在搜图并逐张筛选…")
                                .font(BeansFont.appFont(12))
                                .foregroundStyle(Color.beansComment)
                        }
                        .padding(.vertical, 8)
                    } else if results.isEmpty {
                        emptyHint
                    } else {
                        grid(results, isLocal: false)
                    }
                }
                .padding(16)
            }
        }
    }

    private var emptyHint: some View {
        VStack(spacing: 10) {
            Image(systemName: searchedOnce ? "photo.on.rectangle.angled" : "sparkle.magnifyingglass")
                .font(.system(size: 30))
                .foregroundStyle(Color.beansComment.opacity(0.6))
            Text(searchedOnce ? "没搜到合格的写真，换个关键词，或者从相册传一张" : "点搜索开始找写真")
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private func sectionTitle(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(BeansFont.appFont(14, .semibold))
                .foregroundStyle(Color.beansLabel)
            if let subtitle {
                Text(subtitle)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func grid(_ urls: [URL], isLocal: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            ForEach(urls, id: \.absoluteString) { url in
                if isLocal {
                    localCell(url)
                } else {
                    remoteCell(url)
                }
            }
        }
    }

    private func localCell(_ url: URL) -> some View {
        Button {
            onSelect(url)
            dismiss()
        } label: {
            PortraitThumb(url: url)
                .overlay(alignment: .topTrailing) {
                    Button {
                        BeansHaptics.tap()
                        photoLibrary.delete(url)
                        syncAfterDelete()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(.white, Color.black.opacity(0.55))
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.96))
    }

    private func remoteCell(_ url: URL) -> some View {
        Button {
            let isSelected = selected.contains(url.absoluteString)
            if isSelected {
                selected.remove(url.absoluteString)
            } else if selected.isEmpty && localPhotos.isEmpty {
                // 没本地图、也没在挑多张时，点一下直接当成这张写真
                onSelect(url)
                dismiss()
                return
            } else {
                // 有本地图的时候点网络图只是选中，得点右上角「应用」才会一起用
                selected.insert(url.absoluteString)
            }
        } label: {
            PortraitThumb(url: url)
                .overlay(alignment: .topTrailing) {
                    if selected.contains(url.absoluteString) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.white, Color.beansAmber)
                            .padding(6)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            selected.contains(url.absoluteString) ? Color.beansAmber : Color.clear,
                            lineWidth: 2
                        )
                }
                .onLongPressGesture {
                    BeansHaptics.tap()
                    if selected.contains(url.absoluteString) {
                        selected.remove(url.absoluteString)
                    } else {
                        selected.insert(url.absoluteString)
                    }
                }
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.96))
    }

    // MARK: - 数据

    private func reloadLocal() {
        let photos = ArtistPhotoLibrary.shared.photos(for: artistName)
        localPhotos = photos
        let mixed = ArtistPortraitStore.shared.hasMixed(name: artistName)
        appliedMix = mixed
        if photos.isEmpty {
            // 只有一张本地写真都没有、也没应用过组合时才当做空的，别手动清掉用户选过的
            appliedMix = mixed
            return
        }
        // 点过「应用」的不要被本地图覆盖掉
        guard !mixed else { return }
        onApplyRotation(photos)
    }

    private func importPicked(_ items: [PhotosPickerItem]) async {
        importing = true
        var images: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                images.append(image)
            }
        }
        let added = ArtistPhotoLibrary.shared.add(images: images, artist: artistName)
        importing = false
        pickerItems = []
        reloadLocal()
        if added > 0 {
            BeansHaptics.success()
            ToastCenter.shared.show("已存入 \(added) 张本地写真，\(artistName) 的歌都会用这组图")
        } else {
            ToastCenter.shared.show("没读到图片，换几张试试")
        }
    }

    private func search() async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searching = true
        let found = await ArtistPortraitStore.shared.searchPortraits(keyword: trimmed, source: source)
        results = found
        searchedOnce = true
        searching = false
    }

    /// 本地照片 + 选中的网络图合成一组（网络图先下到本机，断网也能用）
    private func applySelection() async {
        let remote = results.filter { selected.contains($0.absoluteString) }
        guard !remote.isEmpty else {
            ToastCenter.shared.show("先点选想要的写真")
            return
        }
        applying = true
        let downloaded = await ArtistPortraitStore.shared.downloadPortraits(remote, name: artistName)
        // 网络图也进本地写真库：以后在「本地写真」里能看到、能单张删
        ArtistPhotoLibrary.shared.add(fileURLs: downloaded, artist: artistName)
        localPhotos = ArtistPhotoLibrary.shared.photos(for: artistName)
        let pool = localPhotos.isEmpty ? downloaded : localPhotos
        ArtistPortraitStore.shared.setMixed(urls: pool, name: artistName)
        applying = false
        appliedMix = true
        onApplyRotation(pool)
        BeansHaptics.success()
        ToastCenter.shared.show("已给 \(artistName) 用上 \(pool.count) 张写真，会自动轮换")
    }

    private func downloadSelection() async {
        let urls = results.filter { selected.contains($0.absoluteString) }
        guard !urls.isEmpty else {
            ToastCenter.shared.show("先点选想要的写真")
            return
        }
        downloading = true
        let local = await ArtistPortraitStore.shared.downloadPortraits(urls, name: artistName)
        ArtistPhotoLibrary.shared.add(fileURLs: local, artist: artistName)
        localPhotos = ArtistPhotoLibrary.shared.photos(for: artistName)
        let pool = localPhotos.isEmpty ? local : localPhotos
        ArtistPortraitStore.shared.setMixed(urls: pool, name: artistName)
        downloading = false
        appliedMix = true
        onApplyRotation(pool)
        BeansHaptics.success()
        ToastCenter.shared.show("已存下 \(pool.count) 张写真并开始轮换")
        dismiss()
    }

    /// 删掉某张本地写真后，把轮换池同步成剩下的那些，播放页不会再去加载已删的图
    private func syncAfterDelete() {
        let photos = ArtistPhotoLibrary.shared.photos(for: artistName)
        localPhotos = photos
        if photos.isEmpty {
            ArtistPortraitStore.shared.clearMixed(name: artistName)
            appliedMix = false
        } else {
            ArtistPortraitStore.shared.setMixed(urls: photos, name: artistName)
            appliedMix = true
            onApplyRotation(photos)
        }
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
            if url.isFileURL {
                if let data = try? Data(contentsOf: url), let local = UIImage(data: data) {
                    image = local.preparingThumbnail(of: CGSize(width: 260, height: 340)) ?? local
                }
                return
            }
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