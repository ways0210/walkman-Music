import Foundation
import SwiftUI

/// 下载和「本地歌曲」之间的接口。
///
/// 两件事：
/// 1. 本地歌曲里点下载换音质：下完直接把音频替换进本地那首歌，不产生第二首，也不进「下载列表」。
/// 2. 别的地方下载时勾了「同时导入本地歌曲」：下完顺手丢进本地歌曲（同款同音质不重复，音质更高就替换）。
@MainActor
enum LocalSongDownloadBridge {
    /// 所有下载入口共用的开关，勾一次就一直生效
    static let autoImportKey = "beans.download.autoImportLocalSongs"

    static var autoImportEnabled: Bool {
        UserDefaults.standard.bool(forKey: autoImportKey)
    }

    private struct ReplaceRequest {
        let title: String
        let artist: String
    }

    private static var replaceRequests: [String: ReplaceRequest] = [:]

    /// 本地歌曲点下载时先挂个标记，下载完成后按标记走「替换」流程
    static func requestReplace(title: String, artist: String) {
        let key = LocalSongStore.dedupeKey(title: title, artist: artist)
        replaceRequests[key] = ReplaceRequest(title: title, artist: artist)
    }

    static func hasReplaceRequest(title: String, artist: String) -> Bool {
        let key = LocalSongStore.dedupeKey(title: title, artist: artist)
        if replaceRequests[key] != nil { return true }
        return replaceRequests.values.contains { $0.title == title }
    }

    private static func takeRequest(for song: Song) -> ReplaceRequest? {
        let key = LocalSongStore.dedupeKey(title: song.name, artist: song.artists)
        if let request = replaceRequests.removeValue(forKey: key) { return request }
        if let pair = replaceRequests.first(where: { $0.value.title == song.name }) {
            replaceRequests.removeValue(forKey: pair.key)
            return pair.value
        }
        return nil
    }

    /// 下载完成后调用。返回 true 表示这份文件已经被本地歌曲接管（别留下载列表、别留临时文件）。
    static func handleDownloadFinished(
        song: Song,
        quality: ThirdPartyAudioQuality,
        fileURL: URL
    ) async -> Bool {
        let store = LocalSongStore.shared

        if takeRequest(for: song) != nil {
            do {
                let outcome = try await store.importOrReplace(source: fileURL, incomingQuality: quality)
                switch outcome {
                case .replaced:
                    ToastCenter.shared.show("已把本地这首换成 \(quality.displayName)")
                case .added:
                    ToastCenter.shared.show("已导入本地歌曲（\(quality.displayName)）")
                case .skipped:
                    ToastCenter.shared.show("本地这首音质已经不低了，没有再替换")
                }
            } catch {
                ToastCenter.shared.show("替换本地歌曲失败：\(error.localizedDescription)")
            }
            return true
        }

        guard autoImportEnabled else { return false }
        do {
            let outcome = try await store.importOrReplace(source: fileURL, incomingQuality: quality)
            switch outcome {
            case .added:
                ToastCenter.shared.show("已同时导入本地歌曲")
            case .replaced:
                ToastCenter.shared.show("已同时替换本地歌曲（\(quality.displayName)）")
            case .skipped:
                break
            }
        } catch {
            BeansLogger.shared.log("同时导入本地歌曲失败：\(error.localizedDescription)", level: .error)
        }
        return false
    }
}

// MARK: - 下载面板里共用的小开关

/// 下载窗口底部那行「同时导入本地歌曲」，所有下载入口共享同一个开关。
struct LocalSongAutoImportToggle: View {
    @AppStorage(LocalSongDownloadBridge.autoImportKey) private var enabled = false

    var body: some View {
        Toggle(isOn: $enabled) {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("同时导入本地歌曲")
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansLabel)
                    Text("勾一次所有下载入口都生效，下完直接能在本地歌曲里离线听")
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.beansComment)
                }
            }
        }
        .tint(Color.beansAmber)
    }
}

// MARK: - 把本地歌曲换成可下载的在线版本

enum LocalSongUpgradeService {
    /// 本地歌曲只有文件没有平台 ID，升级音质时按「歌名 + 歌手」去网易云找一条同款回来下载。
    static func resolveOnlineSong(for localSong: Song) async -> Song? {
        let keyword = "\(localSong.name) \(primaryArtist(localSong.artists))"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return nil }
        guard let results = try? await NetEaseAPI.shared.search(keyword: keyword, limit: 20) else { return nil }
        let targetName = normalized(localSong.name)
        let targetArtist = normalized(primaryArtist(localSong.artists))

        func score(_ candidate: Song) -> Int {
            var value = 0
            if normalized(candidate.name) == targetName { value += 6 }
            else if normalized(candidate.name).contains(targetName) || targetName.contains(normalized(candidate.name)) { value += 3 }
            if normalized(primaryArtist(candidate.artists)) == targetArtist { value += 4 }
            if abs(candidate.duration - localSong.duration) < 3 { value += 2 }
            return value
        }

        let best = results.max { score($0) < score($1) }
        guard let best, score(best) >= 4 else { return nil }
        return best
    }

    private static func primaryArtist(_ raw: String) -> String {
        DownloadedLibraryIndex.primaryArtist(raw)
    }

    private static func normalized(_ raw: String) -> String {
        DownloadedLibraryIndex.normalize(raw)
    }
}