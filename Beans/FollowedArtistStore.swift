import Foundation
import SwiftUI

// MARK: - 关注的歌手（本地存储）

struct FollowedArtist: Codable, Hashable, Identifiable {
    let name: String
    let sourceRaw: String
    var avatar: String?
    var followedAt: Date

    var id: String { "\(sourceRaw):\(name.lowercased())" }
    var source: SongSource { SongSource(rawValue: sourceRaw) ?? .netease }
    var avatarURL: URL? {
        guard let avatar, let url = URL(string: avatar) else { return nil }
        return url
    }
}

final class FollowedArtistStore: ObservableObject {
    static let shared = FollowedArtistStore()

    private static let storageKey = "beans.followedArtists.v1"

    @Published private(set) var artists: [FollowedArtist]
    /// 关注数量变化时给界面刷新用。
    @Published private(set) var revision = 0

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([FollowedArtist].self, from: data) {
            artists = decoded
        } else {
            artists = []
        }
    }

    func isFollowing(name: String, source: SongSource) -> Bool {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        return artists.contains { $0.name.lowercased() == key && $0.sourceRaw == source.rawValue }
    }

    /// 返回操作后是否处于「已关注」状态。
    @discardableResult
    func toggle(name: String, source: SongSource, avatar: URL?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if isFollowing(name: trimmed, source: source) {
            unfollow(name: trimmed, source: source)
            return false
        }
        follow(name: trimmed, source: source, avatar: avatar)
        return true
    }

    func follow(name: String, source: SongSource, avatar: URL?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isFollowing(name: trimmed, source: source) else { return }
        artists.insert(
            FollowedArtist(name: trimmed, sourceRaw: source.rawValue, avatar: avatar?.absoluteString, followedAt: Date()),
            at: 0
        )
        persist()
    }

    func unfollow(name: String, source: SongSource) {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let before = artists.count
        artists.removeAll { $0.name.lowercased() == key && $0.sourceRaw == source.rawValue }
        if artists.count != before { persist() }
    }

    func remove(_ artist: FollowedArtist) {
        artists.removeAll { $0.id == artist.id }
        persist()
    }

    /// 恢复备份后立即从 UserDefaults 重新读一遍。
    func reloadFromDefaults() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([FollowedArtist].self, from: data) {
            artists = decoded
        } else {
            artists = []
        }
        revision &+= 1
    }

    private func persist() {
        revision &+= 1
        if let data = try? JSONEncoder().encode(artists) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - 全部关注歌手

struct FollowedArtistsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = FollowedArtistStore.shared
    @State private var selected: FollowedArtist?

    var body: some View {
        BeansNavigationStack {
            Group {
                if store.artists.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(Color.beansComment)
                        Text("还没有关注的歌手")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansSecondary)
                        Text("在歌手主页点「关注」，就会出现在这里")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(store.artists) { artist in
                                row(artist)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .background {
                GlassBackdrop(customColor: theme.customBackground, homeMode: true)
            }
            .navigationTitle("关注的歌手 \(store.artists.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(BeansFont.appFont(14, .semibold))
                }
            }
        }
        .modifier(BeansSheetModifier(detents: [.large], dragIndicator: true))
        .sheet(item: $selected) { artist in
            ArtistHomeSheet(artistName: artist.name, artistSource: artist.source)
        }
    }

    private func row(_ artist: FollowedArtist) -> some View {
        Button {
            BeansHaptics.tap()
            selected = artist
        } label: {
            HStack(spacing: 12) {
                BeansAvatarView(remoteURL: artist.avatarURL, size: 44)
                    .background(Color.beansGlassFill, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(artist.name)
                        .font(BeansFont.appFont(15, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(sourceTitle(artist.source))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer(minLength: 8)
                Button {
                    BeansHaptics.tap()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.remove(artist)
                    }
                    ToastCenter.shared.show("已取消关注")
                } label: {
                    Image(systemName: "heart.slash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.beansComment.opacity(0.7))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.beansGlassFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(GlassPressButtonStyle(scale: 0.985))
    }

    private func sourceTitle(_ source: SongSource) -> String {
        switch source {
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .kuwo: return "酷我音乐"
        case .migu: return "咪咕音乐"
        case .qishui: return "汽水音乐"
        case .bilibili: return "哔哩哔哩"
        case .webdav: return "本地 / WebDAV"
        }
    }
}