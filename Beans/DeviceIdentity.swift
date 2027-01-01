import Foundation
import Security
import UIKit
import Darwin
import CryptoKit

enum DeviceIdentity {
    private static let service = "com.beans.music.device"
    private static let account = "anonymous-user-id"
    private static let publicIDAccount = "public-user-id"
    private static let originalPublicIDAccount = "original-public-user-id"
    /// 显示用的 UID 换代标记：老版本存的是 6 位数 / 开发机的 5201314，
    /// 升到 2 之后统一重算成 5 位（10000 起）
    private static let publicIDFormatKey = "beans.publicID.format"
    private static let publicIDFormat = 3
    private static let developerIdentifierHash = "f6073926d77dd0947338f5f27f133201a484a2d2b28f68f7fbd95cb168526d36"

    static let userID: String = {
        if let value = loadFromKeychain(), !value.isEmpty {
            return value
        }
        let generated = UUID().uuidString.lowercased()
        saveToKeychain(generated)
        return generated
    }()

    /// 机型代号，比如 iPhone15,2。只发给自己的卡密服务，用来在管理端看清是哪台机器
    static let modelCode: String = {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }()

    /// 设备指纹：只看机型、容量、屏幕、系统、设备名这些硬件和系统特征，
    /// 卸载重装、换签名证书都不会变；只把哈希发给服务器，原文不出本机。
    static let fingerprint: String = {
        var parts: [String] = []

        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: size)
            sysctlbyname("hw.machine", &buffer, &size, nil, 0)
            parts.append(String(cString: buffer))
        }

        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
           let total = attrs[.systemSize] as? NSNumber {
            parts.append("disk\(total.int64Value / 1_000_000_000)")
        }

        let bounds = UIScreen.main.nativeBounds
        parts.append("screen\(Int(bounds.width))x\(Int(bounds.height))")
        parts.append("ios\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)")
        parts.append(UIDevice.current.name)
        parts.append(Locale.preferredLanguages.first ?? "zh")

        let digest = SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(32))
    }()

    /// A user-facing identifier that survives app updates and reinstalls
    /// through the device keychain. The developer device starts with its
    /// familiar ID, but it can be changed through developer tools as well.
    static var publicID: String {
        migratePublicIDIfNeeded()
        // Prefer the app's current persisted value during this install.
        // Keychain can retain an older value if an update races or fails; using
        // it first made some devices keep showing the previous ID indefinitely.
        if let value = UserDefaults.standard.string(forKey: "beans.stablePublicID"),
           isValidPublicID(value) {
            // This property is read while rendering profile rows. Do not do
            // synchronous Keychain writes on every SwiftUI body evaluation.
            return value
        }
        if let value = loadFromKeychain(account: publicIDAccount),
           isValidPublicID(value) {
            if loadFromKeychain(account: originalPublicIDAccount) == nil {
                saveToKeychain(value, account: originalPublicIDAccount)
            }
            UserDefaults.standard.set(value, forKey: "beans.stablePublicID")
            return value
        }
        let generated = makePublicID()
        saveToKeychain(generated, account: publicIDAccount)
        saveToKeychain(generated, account: originalPublicIDAccount)
        UserDefaults.standard.set(generated, forKey: "beans.stablePublicID")
        return generated
    }

    /// The first public ID assigned to this installation, retained when the
    /// developer later renames the visible ID.
    static var originalPublicID: String {
        if let value = loadFromKeychain(account: originalPublicIDAccount),
           isValidPublicID(value) {
            return value
        }
        let value = publicID
        saveToKeychain(value, account: originalPublicIDAccount)
        return value
    }

    /// The backend may assign a new public ID from the developer tools. Public
    /// IDs are labels and are intentionally allowed to repeat.
    static func updatePublicID(_ value: String) {
        guard isValidPublicID(value) else {
            return
        }
        guard publicID != value else { return }
        _ = originalPublicID
        UserDefaults.standard.set(value, forKey: "beans.stablePublicID")
        saveToKeychain(value, account: publicIDAccount)
    }

    /// 5 位数字，从 12345 起：
    /// 拿设备码算一个固定编号，同一台设备永远是同一个号，重装也不变；
    /// 不同设备算出来各不相同，值域 12345–99999。
    private static func makePublicID() -> String {
        let digest = SHA256.hash(data: Data(userID.lowercased().utf8))
        var number: UInt64 = 0
        for byte in digest.prefix(8) {
            number = number &* 256 &+ UInt64(byte)
        }
        let offset = Int(number % 87_655)
        return String(12_345 + offset)
    }

    /// 换代：把老的 UID 一次性换成按设备码算出来的新编号
    private static func migratePublicIDIfNeeded() {
        guard UserDefaults.standard.integer(forKey: publicIDFormatKey) < publicIDFormat else { return }
        let generated = makePublicID()
        UserDefaults.standard.set(generated, forKey: "beans.stablePublicID")
        saveToKeychain(generated, account: publicIDAccount)
        saveToKeychain(generated, account: originalPublicIDAccount)
        UserDefaults.standard.set(publicIDFormat, forKey: publicIDFormatKey)
    }

    static func isValidPublicID(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= 24 else { return false }
        return scalars.allSatisfy {
            !CharacterSet.whitespacesAndNewlines.contains($0)
                && !CharacterSet.controlCharacters.contains($0)
        }
    }

    static var isDeveloperInstallation: Bool {
        let data = Data(userID.lowercased().utf8)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == developerIdentifierHash
    }

    static var hardwareModel: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }

    static func mimeType(for url: URL) -> String {
        let extensionType = url.pathExtension.lowercased()
        switch extensionType {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic", "heif": return "image/heic"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "mov": return "video/quicktime"
        case "mp4", "m4v": return "video/mp4"
        case "js", "mjs", "cjs": return "application/javascript"
        case "ts", "tsx": return "text/typescript"
        case "json": return "application/json"
        case "txt", "log", "md", "swift": return "text/plain"
        case "pdf": return "application/pdf"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }

    private static func loadFromKeychain(account: String = account) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    private static func saveToKeychain(_ value: String, account: String = account) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        guard updateStatus == errSecItemNotFound else { return }

        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            SecItemUpdate(
                query as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
        }
    }
}
