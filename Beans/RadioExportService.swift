import Foundation
import AVFoundation

/// 把下载下来的节目整理成「别人也能打开」的文件。
///
/// 蜻蜓的录音本身是 ADTS 裸 AAC（.aac），直接甩出去很多播放器不认，
/// 所以导出时先封装成标准 m4a；实在封装不了，就把原文件原样给出去，至少能听。
enum RadioExportService {

    static func prepare(_ item: RadioDownloadItem) async -> URL? {
        guard let local = RadioDownloadStore.localURL(for: item.id) else { return nil }
        let base = fileName(for: item)

        // 直播录下来的是正经 mp3，直接给出去就行，不用再封装
        if local.pathExtension.lowercased() == "mp3" {
            let direct = FileManager.default.temporaryDirectory.appendingPathComponent(base + ".mp3")
            try? FileManager.default.removeItem(at: direct)
            if (try? FileManager.default.copyItem(at: local, to: direct)) != nil {
                return direct
            }
            return local
        }

        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(base + ".m4a")
        try? FileManager.default.removeItem(at: dest)

        let asset = AVURLAsset(url: local)
        for preset in [AVAssetExportPresetAppleM4A, AVAssetExportPresetPassthrough] {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            do {
                try await session.export(to: dest, as: .m4a)
                return dest
            } catch {
                try? FileManager.default.removeItem(at: dest)
            }
        }

        // 转不了就按原样给一份，名字带上 .aac 让系统按音频处理
        let fallback = FileManager.default.temporaryDirectory.appendingPathComponent(base + ".aac")
        try? FileManager.default.removeItem(at: fallback)
        if (try? FileManager.default.copyItem(at: local, to: fallback)) != nil {
            return fallback
        }
        return local
    }

    /// 下载完就地封装成 App 能播的 m4a。
    ///
    /// 蜻蜓给的是 ADTS 裸 AAC，AVPlayer 认不了这个壳，
    /// 所以下完马上转一遍，不然点了播放只会弹「放不了」。
    static func makePlayable(id: String) async -> Bool {
        guard let local = RadioDownloadStore.localURL(for: id) else { return false }
        if local.pathExtension.lowercased() == "mp3" { return true }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("fix-\(UUID().uuidString).m4a")
        let asset = AVURLAsset(url: local)
        var done = false

        for preset in [AVAssetExportPresetAppleM4A, AVAssetExportPresetPassthrough] {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            do {
                try await session.export(to: tmp, as: .m4a)
                done = true
                break
            } catch {
                try? FileManager.default.removeItem(at: tmp)
            }
        }

        guard done else { return false }

        let dest = RadioDownloadStore.directory.appendingPathComponent("\(id).m4a")
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tmp, to: dest)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// 导出用的文件名：节目名-台名-日期
    static func fileName(for item: RadioDownloadItem) -> String {
        let raw = "\(item.title)-\(item.stationName)-\(item.date)"
        let cleaned = raw.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: " ")
        return cleaned.isEmpty ? "电台节目" : cleaned
    }
}
