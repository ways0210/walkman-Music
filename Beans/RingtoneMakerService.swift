import Foundation
import AVFoundation

/// 一键剪铃声：从完整音频里自动找一段最像副歌的，剪成 10–40 秒的 m4a。
///
/// 只处理「已经有完整文件」的音频（本地歌曲、下载管理里的歌），
/// 边下边播的分片文件不是完整文件，剪出来会断，所以入口只开在这两处。
enum RingtoneMakerService {

    enum RingtoneError: LocalizedError {
        case noAudioTrack
        case readerFailed
        case tooShort
        case exportFailed

        var errorDescription: String? {
            switch self {
            case .noAudioTrack: return "这个文件里没有音频，剪不了"
            case .readerFailed: return "读不了这段音频，可能文件不完整"
            case .tooShort: return "音频太短了，剪不出铃声"
            case .exportFailed: return "剪不出来，换个位置再试一次"
            }
        }
    }

    /// 时长限制：10–50 秒，默认 30 秒。
    /// 注意：iOS 装成系统铃声的硬上限是 40 秒，超过那部分系统会自己截掉；
    /// 但「我的铃声」里存的文件是完整的，库乐队导出、当提示音、剪长一点的闹铃都能用，
    /// 所以编辑上限按用户要求放到 50 秒，40 秒以内那段随时能直接用。
    static let minLength: Double = 10
    static let maxLength: Double = 50
    static let defaultLength: Double = 30
    /// 淡入淡出的默认时长。硬切会有「咔」的爆音，两头糊一下才像铃声。
    /// 但要不要淡、淡多久由用户在面板里自己定，这里只是出厂值。
    static let defaultFadeIn: Double = 0.12
    static let defaultFadeOut: Double = 0.35
    static let minFade: Double = 0.05
    static let maxFade: Double = 2.0

    /// 淡入淡出的设置：一次设定一直有效，所以都存在 UserDefaults 里
    enum FadeKeys {
        static let fadeInEnabled = "beans.ringtone.fadeIn.enabled"
        static let fadeInLength = "beans.ringtone.fadeIn.length"
        static let fadeOutEnabled = "beans.ringtone.fadeOut.enabled"
        static let fadeOutLength = "beans.ringtone.fadeOut.length"
        static let defaultLength = "beans.ringtone.defaultLength"
    }
    /// 响度分析的窗口宽度（秒）
    static let step: Double = 0.5

    // MARK: - 自动挑起点

    /// 猜一个像副歌的起点：全曲按半秒切窗算响度，找「最响、而且是由弱变强」的那一段。
    ///
    /// 只在前 78% 里找，避开尾奏淡出；找不到合适的就从头开始，不会返回一个没法用的位置。
    static func suggestStart(url: URL, length: Double, duration: Double) async -> TimeInterval {
        let limit = max(0, duration - length)
        guard limit > 1 else { return 0 }
        guard let profile = try? await loudnessProfile(url: url), profile.count >= 4 else { return 0 }

        let windowCount = max(1, Int((length / step).rounded()))
        let searchEnd = min(profile.count - windowCount, Int(Double(profile.count) * 0.78))
        guard searchEnd > 0 else { return 0 }

        // 前缀和：窗口平均能量 O(1) 取出来，几百个候选位置不用反复累加
        var prefix = [Double](repeating: 0, count: profile.count + 1)
        for index in 0..<profile.count {
            prefix[index + 1] = prefix[index] + Double(profile[index])
        }
        func average(from start: Int, count: Int) -> Double {
            guard count > 0 else { return 0 }
            let low = min(max(0, start), profile.count)
            let high = min(low + count, profile.count)
            guard high > low else { return 0 }
            return (prefix[high] - prefix[low]) / Double(high - low)
        }

        /// 起唱前的对比窗口：副歌通常是一下子变响，起点前 2 秒相对安静
        let riseWindow = max(1, Int((2.0 / step).rounded()))
        var bestStart = 0
        var bestScore = -Double.infinity

        for start in 0...searchEnd {
            let inside = average(from: start, count: windowCount)
            let before = average(from: start - riseWindow, count: riseWindow)
            let rise = max(0, inside - before)
            // 主体越响越好，「由弱变强」的跃升额外加分，这样更接近副歌的起唱位置
            let score = inside + rise * 0.9
            if score > bestScore {
                bestScore = score
                bestStart = start
            }
        }

        let seconds = Double(bestStart) * step
        return min(max(0, seconds), limit)
    }

    /// 把每半秒的响度（RMS）算成一串数字。分块读 PCM，内存不会因为一首长歌炸掉。
    private static func loudnessProfile(url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw RingtoneError.noAudioTrack
        }

        let reader = try AVAssetReader(asset: asset)
        let sampleRate = 22050.0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw RingtoneError.readerFailed }
        reader.add(output)
        guard reader.startReading() else { throw RingtoneError.readerFailed }

        let samplesPerWindow = max(1, Int(sampleRate * step))
        var profile: [Float] = []
        var sumSquares = 0.0
        var count = 0

        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }

            var raw = Data(count: length)
            let status = raw.withUnsafeMutableBytes { destination -> OSStatus in
                guard let base = destination.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
            }
            guard status == noErr else { continue }

            raw.withUnsafeBytes { bytes in
                let floats = bytes.bindMemory(to: Float.self)
                for value in floats {
                    let v = Double(value)
                    sumSquares += v * v
                    count += 1
                    if count >= samplesPerWindow {
                        profile.append(Float((sumSquares / Double(count)).squareRoot()))
                        sumSquares = 0
                        count = 0
                    }
                }
            }
        }

        if count > samplesPerWindow / 2 {
            profile.append(Float((sumSquares / Double(count)).squareRoot()))
        }
        return profile
    }

    // MARK: - 剪出来

    /// 淡入淡出参数：nil 表示这一头不做淡化
    struct Fade {
        var fadeIn: Double?
        var fadeOut: Double?

        static let none = Fade(fadeIn: nil, fadeOut: nil)
    }

    /// 按选好的起点和时长剪成 m4a，先落在临时目录，交给调用方入库。
    static func export(
        source: URL,
        start: TimeInterval,
        length: Double,
        title: String,
        fade: Fade = .none
    ) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let safeStart = max(0, start)
        let safeLength = max(1, length)
        let range = CMTimeRange(
            start: CMTime(seconds: safeStart, preferredTimescale: 600),
            duration: CMTime(seconds: safeLength, preferredTimescale: 600)
        )
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringtone-\(UUID().uuidString)-\(sanitize(title)).m4a")
        try? FileManager.default.removeItem(at: destination)

        var lastError: Error = RingtoneError.exportFailed
        // 先走重编码（AppleM4A）：只有这条路能把淡入淡出的混音吃进去，
        // 输出的就是标准 AAC 的 m4a，不是 mp3，苹果全线都认。
        // 直接封装（passthrough）虽然快、无损，但 audioMix 会被忽略、做不出淡入淡出，
        // 所以只在重编码失败时兜底，出来的文件也不带淡入淡出。
        for preset in [AVAssetExportPresetAppleM4A, AVAssetExportPresetPassthrough] {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            session.timeRange = range
            if preset == AVAssetExportPresetAppleM4A,
               let mix = await fadeMix(asset: asset, start: safeStart, length: safeLength, fade: fade) {
                session.audioMix = mix
            }
            do {
                try await session.export(to: destination, as: .m4a)
                return destination
            } catch {
                lastError = error
                try? FileManager.default.removeItem(at: destination)
            }
        }
        throw lastError
    }

    // MARK: - 另存一份系统能直接用的 m4r

    /// 把一个剪好的 m4a 复制成 `.m4r` 放进 `Documents/铃声/`。
    ///
    /// m4r 不是另一种编码，就是 AAC 的 m4a 换了个扩展名，所以**不用任何转码**：
    /// 文件 App 里能直接看到这份，Finder / iTunes 拖进手机就是系统铃声。
    static func writeRingtoneFile(from audio: URL, title: String) -> URL? {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("铃声", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        let base = sanitize(title)
        var target = folder.appendingPathComponent("\(base).m4r")
        var index = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(base) (\(index)).m4r")
            index += 1
        }
        do {
            try FileManager.default.copyItem(at: audio, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// 按用户设置的两头淡入淡出。两头都不需要就不挂混音，直接剪。
    ///
    /// 注意音量斜坡的时间是**原曲时间轴**上的绝对位置，不是剪辑段内的相对位置：
    /// 导出时 session.timeRange 只截一段，混音却仍然按整首来算，所以两头都得加上起点偏移。
    private static func fadeMix(
        asset: AVURLAsset,
        start: Double,
        length: Double,
        fade: Fade
    ) async -> AVAudioMix? {
        let fadeIn = fade.fadeIn.map { min(max(minFade, $0), min(maxFade, length / 2)) }
        let fadeOut = fade.fadeOut.map { min(max(minFade, $0), min(maxFade, length / 2)) }
        guard fadeIn != nil || fadeOut != nil else { return nil }
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let params = AVMutableAudioMixInputParameters(track: track)
        if let fadeIn {
            // 开头从 0 拉到 1
            params.setVolumeRamp(
                fromStartVolume: 0,
                toEndVolume: 1,
                timeRange: CMTimeRange(
                    start: CMTime(seconds: start, preferredTimescale: 600),
                    duration: CMTime(seconds: fadeIn, preferredTimescale: 600)
                )
            )
        }
        if let fadeOut {
            // 结尾从 1 压到 0
            let tail = max(start, start + length - fadeOut)
            params.setVolumeRamp(
                fromStartVolume: 1,
                toEndVolume: 0,
                timeRange: CMTimeRange(
                    start: CMTime(seconds: tail, preferredTimescale: 600),
                    duration: CMTime(seconds: fadeOut, preferredTimescale: 600)
                )
            )
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }

    /// 文件名里不能有路径符号，太长也给个上限
    private static func sanitize(_ text: String) -> String {
        let cleaned = text
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "铃声" : String(cleaned.prefix(40))
    }

    /// 这个文件能不能拿来剪铃声：有音频轨就行
    static func isUsableAudio(url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return false }
        return !tracks.isEmpty
    }
}
