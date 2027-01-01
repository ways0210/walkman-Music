import AVKit
import CoreImage
import SwiftUI
import UIKit

/// 网盘入口：授权、选文件夹、浏览、筛选、搜索、播放、下载
struct NetdiskHomeView: View {
    @ObservedObject private var store = NetdiskStore.shared
    @ObservedObject private var player = NetdiskPlayer.shared
    @ObservedObject private var downloader = NetdiskDownloader.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var showPlayerSheet = false
    @State private var showLogin = false
    @State private var showWeiyun = false
    @State private var pickedRoots: Set<String> = []

    var body: some View {
        NavigationStack {
            Group {
                if !store.authorized {
                    authView
                } else if store.pickingRoots {
                    pickRootsView
                } else {
                    browserView
                }
            }
            .navigationTitle("网盘")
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        BeansHaptics.tap()
                        showWeiyun = true
                    } label: {
                        Image(systemName: "link")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
                if store.authorized && !store.pickingRoots {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                store.refresh()
                            } label: {
                                Label("刷新这一层", systemImage: "arrow.clockwise")
                            }
                            Button {
                                pickedRoots = Set(store.roots.map(\.id))
                                store.beginPickRoots()
                            } label: {
                                Label("重新选文件夹", systemImage: "folder.badge.gearshape")
                            }
                            Button(role: .destructive) {
                                store.signOut()
                            } label: {
                                Label("退出网盘授权", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 16, weight: .semibold))
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showPlayerSheet) {
            NetdiskPlayerSheet()
        }
        .sheet(isPresented: $showWeiyun) {
            WeiyunShareSheet()
        }
        .sheet(isPresented: $showLogin) {
            NetdiskXunleiLoginSheet {
                store.webLoginSucceeded()
            }
        }
        .onAppear {
            if store.authorized && store.files.isEmpty && !store.pickingRoots {
                store.loadCurrent()
            }
        }
    }

    // MARK: - 未授权

    private var authView: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(.tint)
                    .padding(.top, 40)

                Text("接上你的网盘")
                    .font(BeansFont.appFont(22, .bold))

                Text("接上以后，网盘里的歌和视频能在这里直接看、直接听，音视频都按苹果能播的格式筛好，跟着下面几步走就行。")
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)

                Button {
                    BeansHaptics.tap()
                    showLogin = true
                } label: {
                    Text("用迅雷网页版登录")
                        .font(BeansFont.appFont(16, .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 26)

                Text("会打开迅雷网页版，你正常登录就行，不用扫码")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(.secondary)

                if !store.authHint.isEmpty && !store.authorizing {
                    Text(store.authHint)
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 26)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label("只读，不会改动网盘里的东西", systemImage: "lock.shield")
                    Label("只列音频和视频，别的文件自动藏起来", systemImage: "line.3.horizontal.decrease")
                    Label("看的时候边下边播，不占手机空间", systemImage: "play.circle")
                }
                .font(BeansFont.appFont(13))
                .foregroundStyle(.secondary)
                .padding(.top, 6)
                .padding(.horizontal, 26)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - 选文件夹

    private var pickRootsView: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("挑几个你放歌和视频的文件夹")
                    .font(BeansFont.appFont(17, .bold))
                Text("只列你勾的这几个，其他一律不碰，翻起来也不会碰到杂物。")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 10)

            if store.loading {
                Spacer()
                ProgressView("正在读你的网盘…")
                Spacer()
            } else if let error = store.errorText {
                Spacer()
                VStack(spacing: 12) {
                    Text(error)
                        .font(BeansFont.appFont(14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                    Button("再试一次") { store.beginPickRoots() }
                        .font(BeansFont.appFont(15, .semibold))
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.rootCandidates) { file in
                            Button {
                                BeansHaptics.tap()
                                if pickedRoots.contains(file.id) {
                                    pickedRoots.remove(file.id)
                                } else {
                                    pickedRoots.insert(file.id)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: file.isFolder ? "folder.fill" : file.iconName)
                                        .font(.system(size: 17))
                                        .foregroundStyle(file.isFolder ? Color.accentColor : .secondary)
                                        .frame(width: 26)
                                    Text(file.name)
                                        .font(BeansFont.appFont(15))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Image(systemName: pickedRoots.contains(file.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 19))
                                        .foregroundStyle(pickedRoots.contains(file.id) ? Color.accentColor : Color.secondary.opacity(0.5))
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 56)
                        }
                    }
                }
            }

            Button {
                let chosen = store.rootCandidates.filter { pickedRoots.contains($0.id) }
                guard !chosen.isEmpty else {
                    ToastCenter.shared.show("至少勾一个文件夹")
                    return
                }
                store.confirmRoots(chosen)
            } label: {
                Text(pickedRoots.isEmpty ? "先勾一个文件夹" : "只看这 \(pickedRoots.count) 个")
                    .font(BeansFont.appFont(16, .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        (pickedRoots.isEmpty ? Color.secondary.opacity(0.25) : Color.accentColor),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(pickedRoots.isEmpty)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
    }

    // MARK: - 浏览

    private var browserView: some View {
        VStack(spacing: 0) {
            header
            filters
            content
            miniBar
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if !store.atRoot {
                    Button {
                        BeansHaptics.tap()
                        store.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(7)
                            .background(Color(.secondarySystemBackground), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                Text(store.atRoot ? "我选的文件夹" : (store.path.last?.name ?? ""))
                    .font(BeansFont.appFont(17, .bold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if store.loading {
                    ProgressView().scaleEffect(0.7)
                }
            }
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("在这一层里找名字", text: $store.searchText)
                    .font(BeansFont.appFont(14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !store.searchText.isEmpty {
                    Button {
                        store.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .padding(.horizontal, 16)
        }
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NetdiskFilter.allCases) { item in
                    Button {
                        BeansHaptics.tap()
                        store.filter = item
                    } label: {
                        Text(item.title)
                            .font(BeansFont.appFont(13, .semibold))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(
                                store.filter == item ? Color.accentColor : Color(.secondarySystemBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(store.filter == item ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    BeansHaptics.tap()
                    store.showUnplayable.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: store.showUnplayable ? "eye" : "eye.slash")
                            .font(.system(size: 11, weight: .semibold))
                        Text(store.showUnplayable ? "含播不了的" : "只看能播的")
                            .font(BeansFont.appFont(13, .semibold))
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(Color(.secondarySystemBackground), in: Capsule())
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private var content: some View {
        Group {
            if let error = store.errorText {
                VStack(spacing: 12) {
                    Text(error)
                        .font(BeansFont.appFont(14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                    Button("再试一次") { store.refresh() }
                        .font(BeansFont.appFont(15, .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.visibleFiles.isEmpty {
                VStack(spacing: 10) {
                    if store.atRoot {
                        Image(systemName: "folder")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("这里还没有文件夹")
                            .font(BeansFont.appFont(15, .semibold))
                        Button("去勾几个文件夹") {
                            pickedRoots = Set(store.roots.map(\.id))
                            store.beginPickRoots()
                        }
                        .font(BeansFont.appFont(14))
                    } else if store.loading {
                        ProgressView("正在读…")
                            .font(BeansFont.appFont(14))
                    } else {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(.secondary)
                        Text(store.searchText.isEmpty ? "这一层没有能播的" : "没找到这个名字")
                            .font(BeansFont.appFont(15, .semibold))
                        Text(store.searchText.isEmpty ? "换个标签看看，或者打开「含播不了的」" : "换个词试试")
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.visibleFiles) { file in
                            row(file)
                            Divider().padding(.leading, 54)
                        }
                    }
                    .padding(.bottom, 90)
                }
            }
        }
    }

    private func row(_ file: NetdiskFile) -> some View {
        Button {
            BeansHaptics.tap()
            openFile(file)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(.tertiarySystemBackground))
                        .frame(width: 38, height: 38)
                    Image(systemName: file.iconName)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(file.isFolder ? Color.accentColor : Color.secondary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name)
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if !file.isFolder {
                        HStack(spacing: 8) {
                            if !file.sizeText.isEmpty {
                                Text(file.sizeText)
                            }
                            if file.isUnplayableMedia {
                                Text("机内播不了")
                            }
                            if downloader.isDownloading(file) {
                                Text("下载中…")
                            }
                        }
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                if file.isFolder {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                } else if file.isPlayable {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if file.isFolder {
                Button {
                    store.enter(file)
                } label: {
                    Label("打开", systemImage: "folder")
                }
            } else {
                Button {
                    if downloader.isDownloading(file) {
                        downloader.cancel(file)
                    } else {
                        downloader.download(file)
                    }
                } label: {
                    Label(
                        downloader.isDownloading(file) ? "取消下载" : "下载到本机",
                        systemImage: downloader.isDownloading(file) ? "xmark.circle" : "arrow.down.circle"
                    )
                }
            }
            Button {
                store.refresh()
            } label: {
                Label("刷新这一层", systemImage: "arrow.clockwise")
            }
        }
    }

    private func openFile(_ file: NetdiskFile) {
        if file.isFolder {
            store.enter(file)
            return
        }
        guard file.isPlayable else {
            ToastCenter.shared.show("这个格式机内播不了，先下载到本机吧")
            return
        }
        player.play(files: store.visibleFiles, startAt: file.id)
        showPlayerSheet = true
    }

    @ViewBuilder
    private var miniBar: some View {
        if player.isActive {
            Button {
                showPlayerSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: player.isVideo ? "film" : "music.note")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.current?.name ?? "")
                            .font(BeansFont.appFont(13, .semibold))
                            .lineLimit(1)
                        Text(player.loading ? "正在取地址…" : player.progressText)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        BeansHaptics.tap()
                        player.toggle()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)

                    Button {
                        BeansHaptics.tap()
                        player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6)
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .buttonStyle(.plain)
        }
    }
}

/// 网盘播放页：视频直接出画面，音频出一块封面区
struct NetdiskPlayerSheet: View {
    @ObservedObject private var player = NetdiskPlayer.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if player.isVideo, let av = player.avPlayer {
                    VideoPlayer(player: av)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                        Image(systemName: "music.note")
                            .font(.system(size: 62, weight: .light))
                            .foregroundStyle(.secondary)
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .padding(.horizontal, 52)
                    .padding(.top, 10)
                }

                VStack(spacing: 5) {
                    Text(player.current?.name ?? "没有在放")
                        .font(BeansFont.appFont(17, .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 20)
                    if let error = player.errorText {
                        Text(error)
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    } else if player.loading {
                        Text("正在取播放地址…")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(.secondary)
                    }
                }

                if !player.isVideo {
                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { min(max(player.progress, 0), max(player.duration, 1)) },
                                set: { player.seek(to: $0) }
                            ),
                            in: 0...max(player.duration, 1)
                        )
                        .padding(.horizontal, 22)
                        HStack {
                            Text(NetdiskPlayer.timeText(player.progress))
                            Spacer()
                            Text(NetdiskPlayer.timeText(player.duration))
                        }
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 26)
                    }
                }

                HStack(spacing: 40) {
                    Button {
                        BeansHaptics.tap()
                        player.previous()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 22))
                    }
                    .buttonStyle(.plain)

                    Button {
                        BeansHaptics.tap()
                        player.toggle()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 56))
                    }
                    .buttonStyle(.plain)

                    Button {
                        BeansHaptics.tap()
                        player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 22))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)

                Spacer(minLength: 0)
            }
            .navigationTitle("网盘播放")
            .navigationBarTitleDisplayMode(.inline)
            // 下滑关窗、或者被别的地方关掉，也一并停下，别留个声音在后台
            .onDisappear {
                if player.current != nil { player.stop() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        // 关窗就停：网盘音频没有底部小条，关掉还继续响就找不回来了
                        player.stop()
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        player.stop()
                        dismiss()
                    } label: {
                        Text("停止")
                            .font(BeansFont.appFont(14, .semibold))
                    }
                }
            }
        }
    }
}