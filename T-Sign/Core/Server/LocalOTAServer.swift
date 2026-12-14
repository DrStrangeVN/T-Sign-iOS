// language: Swift, file: LocalOTAServer.swift, target: iOS 17+ / Swift 5.9

import Foundation
import Network
import Security
import UIKit

public enum OTAServerState: Equatable, Sendable {
    case idle
    case starting
    case servingManifest
    case streamingIPA(progress: Double, sentBytes: Int64, totalBytes: Int64)
    case installingPrompted
    case failed(String)
}

@MainActor
public final class LocalOTAServer: ObservableObject {
    public static let shared = LocalOTAServer()

    @Published public var state: OTAServerState = .idle
    @Published public var activePort: UInt16 = 0
    @Published public var itmsURL: URL?
    @Published public var lanInstallURL: URL?

    private var listener: NWListener?
    private var currentItem: LocalIPAItem?
    private var currentIPAURL: URL?
    private var currentIconData: Data?
    private let serverQueue = DispatchQueue(label: "com.tsign.ota.server", qos: .userInitiated)

    public static func buildManifestPlist(
        ipaURLString: String,
        smallIconURLString: String,
        largeIconURLString: String,
        bundleIdentifier: String,
        version: String,
        title: String
    ) -> Data {
        let escapedTitle = title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let escapedBundle = bundleIdentifier
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>items</key>
            <array>
                <dict>
                    <key>assets</key>
                    <array>
                        <dict>
                            <key>kind</key>
                            <string>software-package</string>
                            <key>url</key>
                            <string>\(ipaURLString)</string>
                        </dict>
                        <dict>
                            <key>kind</key>
                            <string>display-image</string>
                            <key>url</key>
                            <string>\(smallIconURLString)</string>
                        </dict>
                        <dict>
                            <key>kind</key>
                            <string>full-size-image</string>
                            <key>url</key>
                            <string>\(largeIconURLString)</string>
                        </dict>
                    </array>
                    <key>metadata</key>
                    <dict>
                        <key>bundle-identifier</key>
                        <string>\(escapedBundle)</string>
                        <key>bundle-version</key>
                        <string>\(version)</string>
                        <key>kind</key>
                        <string>software</string>
                        <key>title</key>
                        <string>\(escapedTitle)</string>
                    </dict>
                </dict>
            </array>
        </dict>
        </plist>
        """
        return Data(xml.utf8)
    }

    public static func loadBackloopIdentity(customP12URL: URL? = nil, password: String = "tsign") -> sec_identity_t? {
        let url = customP12URL ?? Bundle.main.url(forResource: "backloop", withExtension: "p12")
        guard let url, let p12Data = try? Data(contentsOf: url) else {
            return nil
        }
        var items: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items)
        guard status == errSecSuccess,
              let array = items as? [[String: Any]],
              let first = array.first,
              let rawIdentity = first[kSecImportItemIdentity as String] else {
            return nil
        }
        let secIdentity = rawIdentity as! SecIdentity
        return sec_identity_create(secIdentity)
    }

    public func start(for item: LocalIPAItem, store: WorkspaceStore = .shared) throws {
        stop()
        state = .starting

        let ipaURL = store.ipaURL(for: item)
        guard FileManager.default.fileExists(atPath: ipaURL.path) else {
            state = .failed("Không tìm thấy file IPA tại đường dẫn lưu trữ.")
            return
        }
        currentItem = item
        currentIPAURL = ipaURL

        if let iconURL = store.iconURL(for: item), let d = try? Data(contentsOf: iconURL) {
            currentIconData = d
        } else {
            currentIconData = UIImage(systemName: "app.fill")?.pngData() ?? Data()
        }

        guard let secIdentity = Self.loadBackloopIdentity(customP12URL: store.customBackloopP12URL) ?? Self.loadBackloopIdentity() else {
            state = .failed("Không tải được chứng chỉ TLS nội bộ backloop.p12.")
            return
        }

        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)

        let params = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        params.allowLocalEndpointReuse = true

        let customPort = store.signingDefaults.customOTAPort
        let nwListener: NWListener
        if customPort > 1024, let nwPort = NWEndpoint.Port(rawValue: customPort), let preferred = try? NWListener(using: params, on: nwPort) {
            nwListener = preferred
        } else {
            nwListener = try NWListener(using: params)
        }
        self.listener = nwListener

        BackgroundKeepAlive.shared.retain(reason: "ota-server", enabled: store.keepAliveEnabled)

        let backloopHost: String = {
            if let custom = store.customBackloopDomain?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return custom
            }
            if let domainURL = Bundle.main.url(forResource: "backloop_domain", withExtension: "txt"),
               let txt = try? String(contentsOf: domainURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               !txt.isEmpty {
                return "127-0-0-1.\(txt)"
            }
            return "127-0-0-1.backloop.dev"
        }()

        nwListener.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor in
                guard let self else { return }
                switch newState {
                case .ready:
                    if let port = self.listener?.port?.rawValue {
                        self.activePort = port
                        let manifestURL = "https://\(backloopHost):\(port)/manifest.plist"
                        var comps = URLComponents(string: "itms-services://")!
                        comps.queryItems = [
                            URLQueryItem(name: "action", value: "download-manifest"),
                            URLQueryItem(name: "url", value: manifestURL)
                        ]
                        self.itmsURL = comps.url

                        if let lanIP = WiFiUploaderServer.localWiFiAddress() {
                            let domainSuffix = backloopHost.split(separator: ".", maxSplits: 1).dropFirst().first.map(String.init) ?? "backloop.dev"
                            let lanHost = lanIP.replacingOccurrences(of: ".", with: "-") + "." + domainSuffix
                            self.lanInstallURL = URL(string: "https://\(lanHost):\(port)/install")
                        }
                        self.state = .servingManifest
                        WorkspaceStore.shared.appendLog("OTA", "Máy chủ HTTPS sẵn sàng tại \(backloopHost):\(port) cho \(item.displayName)", level: .info)
                    }
                case .failed(let err):
                    self.state = .failed(err.localizedDescription)
                    BackgroundKeepAlive.shared.release(reason: "ota-server")
                default:
                    break
                }
            }
        }

        nwListener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        nwListener.start(queue: serverQueue)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        activePort = 0
        itmsURL = nil
        lanInstallURL = nil
        state = .idle
        BackgroundKeepAlive.shared.release(reason: "ota-server")
    }

    nonisolated private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: serverQueue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, error in
            guard let self, let data, error == nil,
                  let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let firstLine = requestText.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let path = parts.count >= 2 ? String(parts[1]).components(separatedBy: "?").first ?? "/" : "/"
            let hostHeader = requestText
                .components(separatedBy: "\r\n")
                .first(where: { $0.lowercased().hasPrefix("host:") })?
                .dropFirst(5)
                .trimmingCharacters(in: .whitespaces) ?? "127-0-0-1.backloop.dev:\(0)"

            let rangeHeader = requestText
                .components(separatedBy: "\r\n")
                .first(where: { $0.lowercased().hasPrefix("range:") })

            Task { @MainActor in
                self.routeRequest(path: path, hostHeader: hostHeader, rangeHeader: rangeHeader, connection: connection)
            }
        }
    }

    private func routeRequest(path: String, hostHeader: String, rangeHeader: String?, connection: NWConnection) {
        let host = hostHeader.isEmpty ? "127-0-0-1.backloop.dev:\(activePort)" : hostHeader
        let baseURL = "https://\(host)"

        switch path {
        case "/manifest.plist":
            guard let item = currentItem else {
                sendSimpleResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Missing app".utf8))
                return
            }
            state = .servingManifest
            let plistData = Self.buildManifestPlist(
                ipaURLString: "\(baseURL)/app.ipa",
                smallIconURLString: "\(baseURL)/icon-57.png",
                largeIconURLString: "\(baseURL)/icon-512.png",
                bundleIdentifier: item.bundleIdentifier,
                version: item.version,
                title: item.displayName
            )
            sendSimpleResponse(connection: connection, status: "200 OK", contentType: "text/xml; charset=utf-8", body: plistData)

        case "/icon-57.png", "/icon-512.png":
            let data = currentIconData ?? Data()
            sendSimpleResponse(connection: connection, status: "200 OK", contentType: "image/png", body: data)

        case "/install":
            let appName = currentItem?.displayName ?? "App"
            let itms = "itms-services://?action=download-manifest&url=\(baseURL)/manifest.plist"
            let html = """
            <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
            <title>Cài đặt \(appName) - T-Sign</title>
            <style>body{font-family:-apple-system,sans-serif;background:#12121D;color:#fff;display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0}
            .card{background:#1E1E2C;padding:28px;border-radius:18px;text-align:center;max-width:340px}
            a{display:inline-block;margin-top:16px;padding:12px 24px;background:#06B6D4;color:#fff;text-decoration:none;border-radius:12px;font-weight:600}</style>
            </head><body><div class="card"><h2>\(appName)</h2><p>Chạm nút bên dưới để cài đặt trực tiếp qua T-Sign OTA.</p>
            <a href="\(itms)">Cài đặt trên iPhone / iPad</a></div></body></html>
            """
            sendSimpleResponse(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))

        case "/app.ipa":
            guard let ipaURL = currentIPAURL else {
                sendSimpleResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            streamIPAFile(ipaURL: ipaURL, rangeHeader: rangeHeader, connection: connection)

        default:
            sendSimpleResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
        }
    }

    nonisolated private func sendSimpleResponse(connection: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func streamIPAFile(ipaURL: URL, rangeHeader: String?, connection: NWConnection) {
        let totalSize = Int64((try? FileManager.default.attributesOfItem(atPath: ipaURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
        var startByte: Int64 = 0
        var endByte: Int64 = max(0, totalSize - 1)
        var isPartial = false

        if let rangeHeader, let eqIdx = rangeHeader.firstIndex(of: "=") {
            let spec = rangeHeader[rangeHeader.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count == 2, let s = Int64(bounds[0]) {
                startByte = s
                if let e = Int64(bounds[1]), e < totalSize {
                    endByte = e
                }
                isPartial = true
            }
        }

        let contentLength = max(0, endByte - startByte + 1)
        var header = isPartial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: application/octet-stream\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "Content-Length: \(contentLength)\r\n"
        if isPartial {
            header += "Content-Range: bytes \(startByte)-\(endByte)/\(totalSize)\r\n"
        }
        header += "Connection: close\r\n\r\n"

        guard let handle = try? FileHandle(forReadingFrom: ipaURL) else {
            connection.cancel()
            return
        }
        try? handle.seek(toOffset: UInt64(startByte))

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] err in
            if err != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.sendNextChunk(handle: handle, remaining: contentLength, totalSize: totalSize, sentSoFar: 0, connection: connection)
        })
    }

    nonisolated private func sendNextChunk(
        handle: FileHandle,
        remaining: Int64,
        totalSize: Int64,
        sentSoFar: Int64,
        connection: NWConnection
    ) {
        if remaining <= 0 {
            try? handle.close()
            connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            Task { @MainActor in
                self.state = .installingPrompted
            }
            return
        }

        let toRead = Int(min(remaining, 262_144))
        let chunk = handle.readData(ofLength: toRead)
        if chunk.isEmpty {
            try? handle.close()
            connection.cancel()
            return
        }

        let newSent = sentSoFar + Int64(chunk.count)
        let newRemaining = remaining - Int64(chunk.count)
        let pct = totalSize > 0 ? min(1.0, Double(newSent) / Double(totalSize)) : 0

        Task { @MainActor in
            self.state = .streamingIPA(progress: pct, sentBytes: newSent, totalBytes: totalSize)
        }

        connection.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.sendNextChunk(handle: handle, remaining: newRemaining, totalSize: totalSize, sentSoFar: newSent, connection: connection)
        })
    }
}
