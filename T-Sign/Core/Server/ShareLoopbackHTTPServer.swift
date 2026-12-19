// language: Swift, file: ShareLoopbackHTTPServer.swift, target: iOS 17+ / Swift 5.9 (App + ShareExtension)

import Foundation
import Network

public enum IncomingShareMode: String, Codable, Sendable {
    case confirm
    case install
    case studio
    case `import`
}

/// Safely invokes Objective-C `-[UIApplication openURL:options:completionHandler:]` using exact
/// `NSURL` and `@convention(block)` ABI so Share Extensions never crash on `_Block_copy`.
public enum ShareOpenURLDispatcher {
    @discardableResult
    public static func invokeOpenURL(
        on target: AnyObject,
        url: URL,
        options: [String: Any] = [:],
        completion: @escaping @Sendable (Bool) -> Void
    ) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        guard let obj = target as? NSObject, obj.responds(to: selector) else {
            return false
        }
        let imp = obj.method(for: selector)
        typealias OpenURLIMP = @convention(c) (
            AnyObject,
            Selector,
            NSURL,
            NSDictionary,
            (@convention(block) (Bool) -> Void)?
        ) -> Void
        let fn = unsafeBitCast(imp, to: OpenURLIMP.self)
        let block: @convention(block) (Bool) -> Void = { success in
            completion(success)
        }
        fn(obj, selector, url as NSURL, options as NSDictionary, block)
        return true
    }
}

public enum IncomingDeepLink: Equatable, Sendable {
    case shareImport(port: UInt16, token: String, mode: IncomingShareMode, expectedCount: Int)
    case openURL(targetURL: URL, mode: IncomingShareMode)
    case addSource(rawSourceURL: String)
    case importSources(rawData: String)
}

public enum ShareDeepLinkParser {
    public static func parse(_ url: URL) -> IncomingDeepLink? {
        guard !url.isFileURL,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let host = (comps.host ?? "").lowercased()
        let queryItems = comps.queryItems ?? []

        func query(_ name: String) -> String? {
            queryItems.first(where: { $0.name == name })?.value
        }

        if host == "share-import" {
            guard let portStr = query("port"),
                  let port = UInt16(portStr),
                  port > 0,
                  let token = query("token"),
                  !token.isEmpty else {
                return nil
            }
            let mode = query("mode").flatMap { IncomingShareMode(rawValue: $0.lowercased()) } ?? .confirm
            let count = query("count").flatMap(Int.init) ?? 1
            return .shareImport(port: port, token: token, mode: mode, expectedCount: max(1, count))
        }

        if host == "open-url" {
            guard let raw = query("url"),
                  let targetURL = URL(string: raw) else {
                return nil
            }
            let mode = query("mode").flatMap { IncomingShareMode(rawValue: $0.lowercased()) } ?? .confirm
            return .openURL(targetURL: targetURL, mode: mode)
        }

        if host == "import-sources" {
            if let dataParam = query("data"), !dataParam.isEmpty {
                return .importSources(rawData: dataParam)
            }
            if let urlsParam = query("urls"), !urlsParam.isEmpty {
                return .importSources(rawData: urlsParam)
            }
            return nil
        }

        if let sourceParam = query("url"), !sourceParam.isEmpty {
            return .addSource(rawSourceURL: sourceParam)
        }

        return nil
    }
}

public struct ShareTransferFileDescriptor: Codable, Equatable, Sendable {
    public let index: Int
    public let name: String
    public let size: Int64

    public init(index: Int, name: String, size: Int64) {
        self.index = index
        self.name = name
        self.size = size
    }
}

/// Streams local files over `127.0.0.1` with chunked `FileHandle` IO so Share Extensions stay well below iOS memory limits.
public final class ShareLoopbackHTTPServer: @unchecked Sendable {
    public let token: String
    public let fileURLs: [URL]
    public private(set) var port: UInt16 = 0

    private let queue = DispatchQueue(label: "com.tsign.share.loopback", qos: .userInitiated)
    private var listener: NWListener?
    private let descriptors: [ShareTransferFileDescriptor]
    private var onTransferDone: (() -> Void)?

    public init(fileURLs: [URL], token: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")) {
        self.fileURLs = fileURLs
        self.token = token
        let fm = FileManager.default
        self.descriptors = fileURLs.enumerated().map { idx, url in
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return ShareTransferFileDescriptor(index: idx, name: url.lastPathComponent, size: size)
        }
    }

    public func start(onReady: @escaping @Sendable (Result<UInt16, Error>) -> Void, onDone: @escaping @Sendable () -> Void) {
        self.onTransferDone = onDone
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            if let loopback = IPv4Address("127.0.0.1") {
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(loopback), port: .any)
            }
            let listener = try NWListener(using: params)
            self.listener = listener

            var deliveredReady = false
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if !deliveredReady, let boundPort = self.listener?.port?.rawValue, boundPort > 0 {
                        deliveredReady = true
                        self.port = boundPort
                        onReady(.success(boundPort))
                    }
                case .failed(let error):
                    if !deliveredReady {
                        deliveredReady = true
                        onReady(.failure(error))
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
        } catch {
            onReady(.failure(error))
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }

            guard let firstLine = requestText.components(separatedBy: "\r\n").first else {
                self.sendText("Bad Request", status: "400 Bad Request", on: connection)
                return
            }

            let parts = firstLine.split(separator: " ", maxSplits: 2)
            guard parts.count >= 2 else {
                self.sendText("Bad Request", status: "400 Bad Request", on: connection)
                return
            }

            let rawTarget = String(parts[1])
            guard let comps = URLComponents(string: "http://127.0.0.1" + rawTarget) else {
                self.sendText("Bad Request", status: "400 Bad Request", on: connection)
                return
            }

            let reqToken = comps.queryItems?.first(where: { $0.name == "token" })?.value
            guard reqToken == self.token else {
                self.sendText("Forbidden", status: "403 Forbidden", on: connection)
                return
            }

            let path = comps.path
            if path == "/manifest" {
                let jsonData = (try? JSONEncoder().encode(self.descriptors)) ?? Data("[]".utf8)
                self.sendResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: jsonData, on: connection)
            } else if path.hasPrefix("/file/") {
                let idxString = String(path.dropFirst("/file/".count))
                guard let idx = Int(idxString), idx >= 0, idx < self.fileURLs.count else {
                    self.sendText("Not Found", status: "404 Not Found", on: connection)
                    return
                }
                self.streamFile(at: self.fileURLs[idx], size: self.descriptors[idx].size, on: connection)
            } else if path == "/done" {
                self.sendText("OK", status: "200 OK", on: connection) { [weak self] in
                    self?.queue.asyncAfter(deadline: .now() + 0.25) {
                        self?.onTransferDone?()
                    }
                }
            } else {
                self.sendText("Not Found", status: "404 Not Found", on: connection)
            }
        }
    }

    private func sendText(_ text: String, status: String, on connection: NWConnection, completion: (() -> Void)? = nil) {
        sendResponse(status: status, contentType: "text/plain; charset=utf-8", body: Data(text.utf8), on: connection, completion: completion)
    }

    private func sendResponse(status: String, contentType: String, body: Data, on connection: NWConnection, completion: (() -> Void)? = nil) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
            completion?()
        })
    }

    private func streamFile(at url: URL, size: Int64, on connection: NWConnection) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            sendText("File Unavailable", status: "404 Not Found", on: connection)
            return
        }

        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.sendNextChunk(handle: handle, on: connection)
        })
    }

    private func sendNextChunk(handle: FileHandle, on connection: NWConnection) {
        let chunkSize = 262_144
        do {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                try? handle.close()
                connection.send(content: nil, contentContext: .defaultMessage, isComplete: true, completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }
            connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    try? handle.close()
                    connection.cancel()
                    return
                }
                self?.sendNextChunk(handle: handle, on: connection)
            })
        } catch {
            try? handle.close()
            connection.cancel()
        }
    }
}
