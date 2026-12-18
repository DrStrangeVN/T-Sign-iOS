// language: Swift, file: WiFiUploaderServer.swift, target: iOS 17+ / Swift 5.9

import Foundation
import Network

@MainActor
public final class WiFiUploaderServer: ObservableObject {
    public static let shared = WiFiUploaderServer()

    @Published public var isRunning: Bool = false
    @Published public var activePort: UInt16 = 0
    @Published public var serverURLString: String = ""
    @Published public var recentUploads: [String] = []
    @Published public var errorMessage: String?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.tsign.wifi.uploader", qos: .userInitiated)
    private var tempDirectoryURL: URL = FileManager.default.temporaryDirectory

    public func toggle() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    public func start(port preferredPort: UInt16 = 8088, store: WorkspaceStore = .shared) {
        stop()
        errorMessage = nil
        tempDirectoryURL = store.tempDir

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwListener: NWListener
            if preferredPort > 0, let nwPort = NWEndpoint.Port(rawValue: preferredPort) {
                nwListener = try NWListener(using: params, on: nwPort)
            } else {
                nwListener = try NWListener(using: params)
            }
            self.listener = nwListener

            nwListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let port = self.listener?.port?.rawValue ?? preferredPort
                        let ip = Self.localWiFiAddress() ?? "127.0.0.1"
                        self.activePort = port
                        self.serverURLString = "http://\(ip):\(port)"
                        self.isRunning = true
                        store.appendLog("WiFi", "Bật Wi-Fi Uploader tại \(self.serverURLString)", level: .info)
                    case .failed(let err):
                        self.errorMessage = err.localizedDescription
                        self.activePort = 0
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            let stagingRoot = tempDirectoryURL
            nwListener.newConnectionHandler = { [weak self] conn in
                self?.receiveHTTPRequest(connection: conn, stagingRoot: stagingRoot, store: store)
            }
            nwListener.start(queue: queue)
        } catch {
            errorMessage = error.localizedDescription
            activePort = 0
            isRunning = false
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        activePort = 0
        isRunning = false
        serverURLString = ""
    }

    /// Sanitizes untrusted `X-File-Name` headers against path traversal (`..`, `/`, `\`, control chars).
    nonisolated public static func sanitizeUploadFileName(_ raw: String?) -> String {
        let decoded = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .removingPercentEncoding ?? (raw ?? "")
        let normalized = decoded.replacingOccurrences(of: "\\", with: "/")
        var last = URL(fileURLWithPath: normalized).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        last = last.replacingOccurrences(of: "\0", with: "")
        if last.isEmpty || last == "." || last == ".." || last == "/" {
            return "uploaded-\(UUID().uuidString.prefix(6)).ipa"
        }
        return last
    }

    /// Streams incoming HTTP POST bodies directly to disk via `FileHandle` so 1GB+ IPAs never blow iOS RAM limits.
    nonisolated private func receiveHTTPRequest(connection: NWConnection, stagingRoot: URL, store: WorkspaceStore) {
        connection.start(queue: queue)

        var headerBuffer = Data()
        var headersParsed = false
        var method = "GET"
        var path = "/"
        var safeFileName = "uploaded-\(UUID().uuidString.prefix(6)).ipa"
        var expectedBodyLength: Int64 = -1
        var receivedBodyBytes: Int64 = 0
        var tempFileURL: URL?
        var fileHandle: FileHandle?
        var diskWriteFailed = false
        let headerDelimiter = Data("\r\n\r\n".utf8)

        func cleanupHandleAndTemp(removeFile: Bool) {
            try? fileHandle?.close()
            fileHandle = nil
            if removeFile, let url = tempFileURL {
                try? FileManager.default.removeItem(at: url)
                tempFileURL = nil
            }
        }

        func writeBodySlice(_ rawChunk: Data) -> Bool {
            guard !rawChunk.isEmpty else { return true }
            let dataToWrite: Data
            if expectedBodyLength >= 0 {
                let remaining = max(0, expectedBodyLength - receivedBodyBytes)
                guard remaining > 0 else { return true }
                if Int64(rawChunk.count) > remaining {
                    dataToWrite = rawChunk.prefix(Int(remaining))
                } else {
                    dataToWrite = rawChunk
                }
            } else {
                dataToWrite = rawChunk
            }
            guard let handle = fileHandle else {
                diskWriteFailed = true
                return false
            }
            do {
                try handle.write(contentsOf: dataToWrite)
                receivedBodyBytes += Int64(dataToWrite.count)
                return true
            } catch {
                diskWriteFailed = true
                return false
            }
        }

        func finishRequest(aborted: Bool) {
            try? fileHandle?.close()
            fileHandle = nil

            if method == "GET" && (path == "/" || path.hasPrefix("/?")) {
                sendResponse(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(Self.webUploaderHTML.utf8))
                return
            }

            if method == "POST" && path.hasPrefix("/upload") {
                if diskWriteFailed {
                    cleanupHandleAndTemp(removeFile: true)
                    sendResponse(connection: connection, status: "500 Internal Server Error", contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"disk_write_failed\"}".utf8))
                    return
                }
                if aborted || (expectedBodyLength > 0 && receivedBodyBytes < expectedBodyLength) {
                    cleanupHandleAndTemp(removeFile: true)
                    connection.cancel()
                    return
                }
                guard receivedBodyBytes > 0, let uploadedURL = tempFileURL else {
                    cleanupHandleAndTemp(removeFile: true)
                    sendResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"empty_body\"}".utf8))
                    return
                }
                let targetName = safeFileName
                let uploadedBytes = receivedBodyBytes
                handleCompletedUpload(tempFile: uploadedURL, safeName: targetName, byteCount: uploadedBytes, store: store, connection: connection)
                return
            }

            cleanupHandleAndTemp(removeFile: true)
            sendResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
        }

        func readLoop() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] chunk, _, isComplete, err in
                guard let self else {
                    cleanupHandleAndTemp(removeFile: true)
                    connection.cancel()
                    return
                }

                if !headersParsed {
                    if let chunk { headerBuffer.append(chunk) }
                    if headerBuffer.count > 65_536 && headerBuffer.range(of: headerDelimiter) == nil {
                        cleanupHandleAndTemp(removeFile: true)
                        self.sendResponse(connection: connection, status: "431 Request Header Fields Too Large", contentType: "text/plain", body: Data())
                        return
                    }

                    if let range = headerBuffer.range(of: headerDelimiter) {
                        headersParsed = true
                        let headerStr = String(data: headerBuffer[..<range.lowerBound], encoding: .utf8) ?? ""
                        let lines = headerStr.components(separatedBy: "\r\n")
                        let firstLine = lines.first ?? ""
                        let parts = firstLine.split(separator: " ")
                        method = parts.first.map { String($0).uppercased() } ?? "GET"
                        path = parts.count >= 2 ? String(parts[1]) : "/"

                        if let clLine = lines.first(where: { $0.lowercased().hasPrefix("content-length:") }),
                           let len = Int64(clLine.dropFirst(15).trimmingCharacters(in: .whitespaces)) {
                            expectedBodyLength = max(0, len)
                        }

                        if method == "POST" && path.hasPrefix("/upload") {
                            let rawFileName = lines
                                .first(where: { $0.lowercased().hasPrefix("x-file-name:") })?
                                .dropFirst(12)
                                .trimmingCharacters(in: .whitespaces)
                            safeFileName = Self.sanitizeUploadFileName(rawFileName)

                            try? FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
                            let tempURL = stagingRoot.appendingPathComponent("wifi-\(UUID().uuidString.prefix(8))-\(safeFileName)")
                            try? FileManager.default.removeItem(at: tempURL)
                            FileManager.default.createFile(atPath: tempURL.path, contents: nil)
                            tempFileURL = tempURL
                            fileHandle = try? FileHandle(forWritingTo: tempURL)
                            if fileHandle == nil {
                                diskWriteFailed = true
                            }

                            let expectsContinue = lines.contains {
                                let l = $0.lowercased()
                                return l.hasPrefix("expect:") && l.contains("100-continue")
                            }
                            if expectsContinue && !diskWriteFailed {
                                connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                            }

                            let initialBody = Data(headerBuffer[range.upperBound...])
                            if !initialBody.isEmpty && !writeBodySlice(initialBody) {
                                finishRequest(aborted: false)
                                return
                            }
                        }
                        headerBuffer.removeAll(keepingCapacity: false)
                    } else if isComplete || err != nil {
                        cleanupHandleAndTemp(removeFile: true)
                        connection.cancel()
                        return
                    } else {
                        readLoop()
                        return
                    }
                } else if let chunk, !chunk.isEmpty {
                    if !writeBodySlice(chunk) {
                        finishRequest(aborted: false)
                        return
                    }
                }

                let bodySatisfied = (method != "POST")
                    || (expectedBodyLength >= 0 && receivedBodyBytes >= expectedBodyLength)
                    || (expectedBodyLength < 0 && isComplete && err == nil)

                if bodySatisfied {
                    finishRequest(aborted: false)
                } else if isComplete || err != nil {
                    finishRequest(aborted: true)
                } else {
                    readLoop()
                }
            }
        }

        readLoop()
    }

    nonisolated private func handleCompletedUpload(
        tempFile: URL,
        safeName: String,
        byteCount: Int64,
        store: WorkspaceStore,
        connection: NWConnection
    ) {
        let ext = URL(fileURLWithPath: safeName).pathExtension.lowercased()
        Task { @MainActor in
            do {
                if ext == "ipa" || ext == "tipa" {
                    let item = try await ArchiveAndDebTool.importIPAAsync(from: tempFile, into: store)
                    try? FileManager.default.removeItem(at: tempFile)
                    self.recentUploads.insert("IPA: \(item.displayName)", at: 0)
                } else if ext == "zip" || ext == "ksign" || ext == "esigncert" {
                    do {
                        let cert = try await MobileProvisionParser.importCertificatePackAsync(from: tempFile, into: store)
                        try? FileManager.default.removeItem(at: tempFile)
                        self.recentUploads.insert("Cert: \(cert.name)", at: 0)
                    } catch CertImportError.passwordRequiredForPack(let p12URL, let provURL) {
                        try? FileManager.default.removeItem(at: p12URL)
                        try? FileManager.default.removeItem(at: provURL)
                        let dest = store.downloadsDir.appendingPathComponent(safeName)
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: tempFile, to: dest)
                        self.recentUploads.insert("Cert (Locked): \(safeName)", at: 0)
                        store.appendLog("WiFi", "Gói chứng chỉ \(safeName) cần mật khẩu P12 — lưu vào Downloads để nhập từ tab Tệp", level: .warning)
                    } catch {
                        let dest = store.downloadsDir.appendingPathComponent(safeName)
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: tempFile, to: dest)
                        self.recentUploads.insert("Archive: \(safeName)", at: 0)
                    }
                } else if ext == "dylib" || ext == "deb" {
                    let dest = store.tweaksDir.appendingPathComponent(safeName)
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tempFile, to: dest)
                    let kind: TweakKind = ext == "deb" ? .deb : .dylib
                    store.upsertTweak(name: safeName, fileName: safeName, kind: kind, fileSize: byteCount)
                    self.recentUploads.insert("Tweak: \(safeName)", at: 0)
                } else {
                    let dest = store.downloadsDir.appendingPathComponent(safeName)
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tempFile, to: dest)
                    self.recentUploads.insert("File: \(safeName)", at: 0)
                }
                store.appendLog("WiFi", "Đã nhận qua Wi-Fi: \(safeName) (\(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)))", level: .success)
                self.sendResponse(connection: connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
            } catch {
                try? FileManager.default.removeItem(at: tempFile)
                self.sendResponse(connection: connection, status: "500 Internal Server Error", contentType: "application/json", body: Data("{\"ok\":false}".utf8))
            }
        }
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
            guard let ifaAddr = ptr.pointee.ifa_addr else { continue }
            let addr = ifaAddr.pointee
            if (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING),
               addr.sa_family == UInt8(AF_INET) {
                let name = String(cString: ptr.pointee.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(ifaAddr, socklen_t(addr.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
                    address = String(cString: hostname)
                    break
                }
            }
        }
        return address
    }

    nonisolated private static let webUploaderHTML = """
    <!doctype html>
    <html lang="vi">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width,initial-scale=1" />
      <title>T-Sign Wi-Fi Uploader</title>
      <style>
        body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #0E1017; color: #fff; margin: 0; display: flex; min-height: 100vh; align-items: center; justify-content: center; padding: 16px; box-sizing: border-box; }
        .wrap { width: 100%; max-width: 480px; background: #191C26; border-radius: 20px; padding: 28px; box-sizing: border-box; }
        h1 { margin: 0 0 6px; font-size: 22px; }
        p { margin: 0 0 20px; color: #949AB3; font-size: 14px; line-height: 1.5; }
        .drop { background: #242836; border-radius: 16px; padding: 36px 20px; text-align: center; cursor: pointer; }
        .btn { display: inline-block; margin-top: 12px; padding: 10px 20px; background: #06B6D4; color: #fff; border-radius: 12px; font-weight: 700; }
        .bar { width: 100%; height: 6px; background: #242836; border-radius: 99px; overflow: hidden; margin-top: 14px; display: none; }
        .fill { height: 100%; width: 0%; background: #06B6D4; transition: width 0.12s ease; }
        #status { margin-top: 12px; font-size: 13px; color: #2FD16B; }
      </style>
    </head>
    <body>
      <div class="wrap">
        <h1>T-Sign Wi-Fi Uploader</h1>
        <p>Kéo thả file .ipa, .tipa, .zip/.ksign (chứng chỉ), .dylib hoặc .deb từ máy tính sang iPhone/iPad (streaming tốc độ cao, hỗ trợ file >1GB).</p>
        <div class="drop" id="drop" onclick="document.getElementById('picker').click()">
          <div>Thả tệp vào đây</div>
          <div class="btn">Chọn tệp</div>
          <input id="picker" type="file" multiple style="display:none" />
        </div>
        <div class="bar" id="bar"><div class="fill" id="fill"></div></div>
        <div id="status"></div>
      </div>
      <script>
        const status = document.getElementById('status');
        const bar = document.getElementById('bar');
        const fill = document.getElementById('fill');
        function uploadOne(f) {
          return new Promise((resolve) => {
            const xhr = new XMLHttpRequest();
            xhr.open('POST', '/upload');
            xhr.setRequestHeader('X-File-Name', encodeURIComponent(f.name));
            bar.style.display = 'block';
            xhr.upload.onprogress = (e) => {
              if (e.lengthComputable) {
                const pct = Math.round((e.loaded / e.total) * 100);
                fill.style.width = pct + '%';
                status.textContent = 'Đang gửi ' + f.name + ' (' + pct + '%)...';
              }
            };
            xhr.onload = () => {
              status.textContent = xhr.status === 200 ? ('Đã tải lên: ' + f.name) : ('Lỗi gửi: ' + f.name);
              resolve();
            };
            xhr.onerror = () => { status.textContent = 'Mất kết nối khi gửi ' + f.name; resolve(); };
            xhr.send(f);
          });
        }
        async function uploadFiles(files) {
          for (const f of files) { await uploadOne(f); }
          setTimeout(() => { bar.style.display = 'none'; fill.style.width = '0%'; }, 1200);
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
