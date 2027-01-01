import AVFoundation
import Foundation
import Network

/// 网盘的直链带签名、认特定 UA，直接丢给播放器经常被拒。
/// 这里在本机起一个极小的 HTTP 服务（127.0.0.1），播放器向它要数据，
/// 它按播放器要的字节区间转去问迅雷，边取边给，不落盘、不占空间。
final class NetdiskStreamProxy {
    static let shared = NetdiskStreamProxy()

    private let queue = DispatchQueue(label: "beans.netdisk.proxy")
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var sources: [String: Entry] = [:]
    private var keepAlive: [String: Forwarder] = [:]

    private struct Entry {
        let url: URL
        let headers: [String: String]
        let contentType: String?
    }

    /// 直连：把真实地址和请求头直接交给播放器
    func makeDirectAsset(url: URL, headers: [String: String]) -> AVURLAsset {
        let options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
        return AVURLAsset(url: url, options: options)
    }

    /// 走本机转发：播放器拿到的是 http://127.0.0.1:端口/play/xxx
    func makeAsset(
        url: URL,
        fileExtension: String = "mp4",
        headers: [String: String],
        contentTypeHint: String? = nil
    ) -> AVURLAsset {
        guard let proxyURL = register(url: url, fileExtension: fileExtension, headers: headers, contentType: contentTypeHint) else {
            return makeDirectAsset(url: url, headers: headers)
        }
        BeansLogger.shared.log("网盘转发：播放地址 \(proxyURL.absoluteString)", level: .info)
        return AVURLAsset(url: proxyURL)
    }

    // MARK: - 注册

    private func register(url: URL, fileExtension: String, headers: [String: String], contentType: String?) -> URL? {
        guard let readyPort = ensureStarted() else { return nil }
        let token = UUID().uuidString.lowercased()
        lock.lock()
        if sources.count > 40 { sources.removeAll() }
        sources[token] = Entry(url: url, headers: headers, contentType: contentType)
        lock.unlock()

        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = Int(readyPort)
        let suffix = fileExtension.isEmpty ? "mp4" : fileExtension.lowercased()
        comps.path = "/play/\(token)/media.\(suffix)"
        return comps.url
    }

    private func ensureStarted() -> UInt16? {
        lock.lock()
        if port > 0 { let current = port; lock.unlock(); return current }
        lock.unlock()

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let fresh = try? NWListener(using: parameters, on: .any) else { return nil }

        let semaphore = DispatchSemaphore(value: 0)
        var resolved: UInt16?
        fresh.stateUpdateHandler = { state in
            switch state {
            case .ready:
                resolved = fresh.port?.rawValue
                semaphore.signal()
            case .failed, .cancelled:
                semaphore.signal()
            default:
                break
            }
        }
        fresh.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        fresh.start(queue: queue)
        _ = semaphore.wait(timeout: .now() + 3)

        guard let readyPort = resolved else {
            fresh.cancel()
            BeansLogger.shared.log("网盘转发：本机服务没起来", level: .warn)
            return nil
        }
        listener = fresh
        lock.lock()
        port = readyPort
        lock.unlock()
        BeansLogger.shared.log("网盘转发：本机服务就绪，端口 \(readyPort)", level: .info)
        return readyPort
    }

    // MARK: - 收请求

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        var buffer = Data()

        func readMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, error in
                if let data { buffer.append(data) }
                if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
                    self.serve(connection, head: head)
                    return
                }
                if isComplete || error != nil || buffer.count > 128 * 1024 {
                    connection.cancel()
                    return
                }
                readMore()
            }
        }
        readMore()
    }

    private func serve(_ connection: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            connection.cancel()
            return
        }
        let pieces = requestLine.components(separatedBy: " ")
        guard pieces.count >= 2 else {
            connection.cancel()
            return
        }
        let path = pieces[1]
        // 路径是 /play/<token>/media.mp4，取第二段才是 token
        let segments = path.components(separatedBy: "/").filter { !$0.isEmpty }
        let token = segments.count >= 2 && segments[0] == "play" ? segments[1] : ""

        var rangeValue: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "range" { rangeValue = value }
        }

        lock.lock()
        let entry = sources[token]
        lock.unlock()

        guard let entry else {
            replyText(connection, status: "404 Not Found", body: "not found")
            return
        }

        var request = URLRequest(url: entry.url)
        request.timeoutInterval = 30
        for (field, value) in entry.headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let rangeValue, !rangeValue.isEmpty {
            request.setValue(rangeValue, forHTTPHeaderField: "Range")
        }

        let forwarder = Forwarder(
            connection: connection,
            fallbackType: entry.contentType ?? guessType(entry.url),
            key: token,
            onFinish: { [weak self] finishedKey in
                guard let self else { return }
                self.lock.lock()
                self.keepAlive.removeValue(forKey: finishedKey)
                self.lock.unlock()
            }
        )
        let session = URLSession(configuration: .default, delegate: forwarder, delegateQueue: nil)
        forwarder.session = session
        lock.lock()
        keepAlive[token] = forwarder
        lock.unlock()
        session.dataTask(with: request).resume()
    }

    private func replyText(_ connection: NWConnection, status: String, body: String) {
        let payloadData = Data(body.utf8)
        var text = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nContent-Length: \(payloadData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(text.utf8)
        text = ""
        payload.append(payloadData)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func guessType(_ url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "m4a", "m4b", "aac": return "audio/mp4"
        case "wav": return "audio/wav"
        case "flac": return "audio/flac"
        default: return nil
        }
    }
}

/// 把一个播放请求转给迅雷，再把字节流原样喂回给播放器
private final class Forwarder: NSObject, URLSessionDataDelegate {
    private let connection: NWConnection
    private let fallbackType: String?
    private let key: String
    private let onFinish: (String) -> Void
    var session: URLSession?
    private var closed = false

    init(connection: NWConnection, fallbackType: String?, key: String, onFinish: @escaping (String) -> Void) {
        self.connection = connection
        self.fallbackType = fallbackType
        self.key = key
        self.onFinish = onFinish
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish()
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            BeansLogger.shared.log("网盘转发：上游返回 \(http.statusCode)", level: .warn)
            var text = "HTTP/1.1 502 Upstream\r\nContent-Type: text/plain\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            let payload = Data(text.utf8)
            text = ""
            connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
                self?.finish()
            })
            completionHandler(.cancel)
            return
        }

        let status = http.statusCode == 206 ? "206 Partial Content" : "200 OK"
        var head = "HTTP/1.1 \(status)\r\n"
        for field in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
            if let value = http.value(forHTTPHeaderField: field), !value.isEmpty {
                head += "\(field): \(value)\r\n"
            }
        }
        if http.value(forHTTPHeaderField: "Content-Type") == nil, let fallback = fallbackType {
            head += "Content-Type: \(fallback)\r\n"
        }
        if http.value(forHTTPHeaderField: "Accept-Ranges") == nil {
            head += "Accept-Ranges: bytes\r\n"
        }
        head += "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !closed else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            BeansLogger.shared.log("网盘转发中断：\(error.localizedDescription)", level: .warn)
        }
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.connection.cancel()
            self.session?.finishTasksAndInvalidate()
            self.onFinish(self.key)
        })
    }
}