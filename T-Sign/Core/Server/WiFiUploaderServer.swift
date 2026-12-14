// language: Swift, file: WiFiUploaderServer.swift, target: iOS 17+ / Swift 5.9

import Foundation
import Network

@MainActor
public final class WiFiUploaderServer: ObservableObject {
    public static let shared = WiFiUploaderServer()

    @Published public var isRunning: Bool = false
    @Published public var serverURLString: String = ""
    @Published public var recentUploads: [String] = []
    @Published public var errorMessage: String?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.tsign.wifi.uploader", qos: .userInitiated)

    public func toggle() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    public func start(port preferredPort: UInt16 = 8088) {
        stop()
        errorMessage = nil

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwPort = NWEndpoint.Port(rawValue: preferredPort)
            let nwListener = try NWListener(using: params, on: nwPort ?? .any)
            self.listener = nwListener

            nwListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let port = self.listener?.port?.rawValue ?? preferredPort
                        let ip = Self.localWiFiAddress() ?? "127.0.0.1"
                        self.serverURLString = "http://\(ip):\(port)"
                        self.isRunning = true
                        WorkspaceStore.shared.appendLog("WiFi", "Bật Wi-Fi Uploader tại \(self.serverURLString)", level: .info)
                    case .failed(let err):
                        self.errorMessage = err.localizedDescription
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            nwListener.newConnectionHandler = { [weak self] conn in
                self?.receiveHTTPRequest(connection: conn)
            }
            nwListener.start(queue: queue)
        } catch {
            errorMessage = error.localizedDescription
            isRunning = false
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        serverURLString = ""
    }

    nonisolated private func receiveHTTPRequest(connection: NWConnection) {
        connection.start(queue: queue)
        var buffer = Data()
        var expectedBodyLength: Int?
        var headerEndIndex: Int?

        func readLoop() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] chunk, _, isComplete, err in
                guard let self else {
                    connection.cancel()
                    return
                }
                if let chunk {
                    buffer.append(chunk)
                }
                if headerEndIndex == nil, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    headerEndIndex = range.upperBound
                    let headerStr = String(data: buffer[..<range.lowerBound], encoding: .utf8) ?? ""
                    if let clLine = headerStr.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
                       let len = Int(clLine.dropFirst(15).trimmingCharacters(in: .whitespaces)) {
                        expectedBodyLength = len
                    } else {
                        expectedBodyLength = 0
                    }
                }

                let bodyReady: Bool
                if let hEnd = headerEndIndex, let exp = expectedBodyLength {
                    bodyReady = (buffer.count - hEnd) >= exp
                } else {
                    bodyReady = false
                }

                if bodyReady || isComplete || err != nil {
                    self.processRequestBuffer(buffer, headerEndIndex: headerEndIndex, connection: connection)
                } else {
                    readLoop()
                }
            }
        }

        readLoop()
    }

    nonisolated private func processRequestBuffer(_ buffer: Data, headerEndIndex: Int?, connection: NWConnection) {
        guard let hEnd = headerEndIndex else {
            connection.cancel()
            return
        }
        let headerStr = String(data: buffer[..<hEnd], encoding: .utf8) ?? ""
        let firstLine = headerStr.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        let path = parts.count >= 2 ? String(parts[1]) : "/"

        if method == "GET" && path == "/" {
            let body = Data(Self.webUploaderHTML.utf8)
            sendResponse(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: body)
            return
        }

        if method == "POST" && path.hasPrefix("/upload") {
            let bodyData = buffer[hEnd...]
            let fileNameHeader = headerStr
                .components(separatedBy: "\r\n")
                .first(where: { $0.lowercased().hasPrefix("x-file-name:") })?
                .dropFirst(12)
                .trimmingCharacters(in: .whitespaces)
                .removingPercentEncoding ?? "uploaded-\(UUID().uuidString.prefix(6)).ipa"

            let safeName = URL(fileURLWithPath: fileNameHeader).lastPathComponent
            let ext = URL(fileURLWithPath: safeName).pathExtension.lowercased()

            Task { @MainActor in
                let store = WorkspaceStore.shared
                let tempFile = store.tempDir.appendingPathComponent(safeName)
                do {
                    try Data(bodyData).write(to: tempFile, options: .atomic)
                    if ext == "ipa" || ext == "tipa" {
                        let item = try ArchiveAndDebTool.importIPA(from: tempFile, into: store)
                        try? FileManager.default.removeItem(at: tempFile)
                        self.recentUploads.insert("IPA: \(item.displayName)", at: 0)
                    } else if ext == "dylib" || ext == "deb" {
                        let dest = store.tweaksDir.appendingPathComponent(safeName)
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: tempFile, to: dest)
                        let kind: TweakKind = ext == "deb" ? .deb : .dylib
                        let size = Int64(bodyData.count)
                        store.tweaks.insert(TweakItem(name: safeName, fileName: safeName, kind: kind, fileSize: size), at: 0)
                        store.saveTweaks()
                        self.recentUploads.insert("Tweak: \(safeName)", at: 0)
                    } else {
                        let dest = store.downloadsDir.appendingPathComponent(safeName)
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: tempFile, to: dest)
                        self.recentUploads.insert("File: \(safeName)", at: 0)
                    }
                    store.appendLog("WiFi", "Đã nhận qua Wi-Fi: \(safeName)", level: .success)
                    self.sendResponse(connection: connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                } catch {
                    self.sendResponse(connection: connection, status: "500 Internal Server Error", contentType: "application/json", body: Data("{\"ok\":false}".utf8))
                }
            }
            return
        }

        sendResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    nonisolated private func sendResponse(connection: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(body)
        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    public static func localWiFiAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            let addr = ptr.pointee.ifa_addr.pointee
            if (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING),
               addr.sa_family == UInt8(AF_INET) {
                let name = String(cString: ptr.pointee.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(ptr.pointee.ifa_addr, socklen_t(addr.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
                    address = String(cString: hostname)
                    break
                }
            }
        }
        return address
    }

    private static let webUploaderHTML = """
    <!doctype html>
    <html lang="vi">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width,initial-scale=1" />
      <title>T-Sign Wi-Fi Uploader</title>
      <style>
        body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #12121D; color: #fff; margin: 0; display: flex; min-height: 100vh; align-items: center; justify-content: center; }
        .wrap { width: 100%; max-width: 480px; background: #1E1E2C; border-radius: 18px; padding: 28px; box-sizing: border-box; }
        h1 { margin: 0 0 6px; font-size: 22px; }
        p { margin: 0 0 20px; color: #949AB3; font-size: 14px; }
        .drop { background: #292A3D; border-radius: 14px; padding: 36px 20px; text-align: center; cursor: pointer; }
        .btn { display: inline-block; margin-top: 12px; padding: 10px 18px; background: #06B6D4; color: #fff; border-radius: 10px; font-weight: 600; }
        #status { margin-top: 14px; font-size: 13px; color: #2FD16B; }
      </style>
    </head>
    <body>
      <div class="wrap">
        <h1>T-Sign Wi-Fi Uploader</h1>
        <p>Kéo thả hoặc chọn file .ipa, .tipa, .dylib, .deb từ máy tính sang iPhone/iPad.</p>
        <div class="drop" id="drop" onclick="document.getElementById('picker').click()">
          <div>Thả file vào đây</div>
          <div class="btn">Chọn file</div>
          <input id="picker" type="file" multiple style="display:none" />
        </div>
        <div id="status"></div>
      </div>
      <script>
        const status = document.getElementById('status');
        async function uploadFiles(files) {
          for (const f of files) {
            status.textContent = 'Đang gửi ' + f.name + '...';
            const res = await fetch('/upload', {
              method: 'POST',
              headers: { 'X-File-Name': encodeURIComponent(f.name) },
              body: f
            });
            status.textContent = res.ok ? ('Đã tải lên: ' + f.name) : ('Lỗi gửi: ' + f.name);
          }
        }
        document.getElementById('picker').addEventListener('change', e => uploadFiles(e.target.files));
        const drop = document.getElementById('drop');
        drop.addEventListener('dragover', e => e.preventDefault());
        drop.addEventListener('drop', e => { e.preventDefault(); uploadFiles(e.dataTransfer.files); });
      </script>
    </body>
    </html>
    """
}
