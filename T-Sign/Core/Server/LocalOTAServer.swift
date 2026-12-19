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

    public var isActivelyServing: Bool {
        switch self {
        case .starting, .servingManifest, .streamingIPA:
            return true
        default:
            return false
        }
    }

    public var isStreaming: Bool {
        if case .streamingIPA = self { return true }
        return false
    }
}

public struct HTTPByteRange: Equatable, Sendable {
    public let start: Int64
    public let end: Int64
    public var length: Int64 { max(0, end - start + 1) }
}

public enum HTTPByteRangeParseResult: Equatable, Sendable {
    case full
    case partial(HTTPByteRange)
    case unsatisfiable
}

public struct LocalTLSCertStatus: Equatable, Sendable {
    public let commonName: String
    public let issuer: String?
    public let expiresAt: Date?
    public let isExpired: Bool
    public let isCustom: Bool
}

@MainActor
public final class LocalOTAServer: ObservableObject {
    public static let shared = LocalOTAServer()

    public static let defaultSemiLocalManifestAPI = "https://api.palera.in/genPlist"

    @Published public var state: OTAServerState = .idle
    @Published public var activeMode: OTAServerMode = .semiLocal
    @Published public var activePort: UInt16 = 0
    @Published public var activeAppName: String = ""
    @Published public var itmsURL: URL?
    @Published public var installPageURL: URL?
    @Published public var lanInstallURL: URL?
    @Published public var requestEvents: [String] = []
    @Published public var tlsWarningMessage: String?

    private var listener: NWListener?
    private var currentItem: LocalIPAItem?
    private var currentIPAURL: URL?
    private var currentIconData: Data?
    private var sessionToken: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private var activeResolvedHost: String = "127.0.0.1"
    private var activeTransferCount: Int = 0
    private var cumulativeIPABytesSent: Int64 = 0
    private var autoStopTask: Task<Void, Never>?
    private let serverQueue = DispatchQueue(label: "com.tsign.ota.server", qos: .userInitiated)
    private static let traceDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    // MARK: - Pure Testable Helpers

    /// Strips any leading wildcard (`*.`) and whitespace from a loopback domain so hostnames never contain `*`.
    nonisolated public static func sanitizeLoopbackDomain(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("*.") {
            cleaned = String(cleaned.dropFirst(2))
        }
        while cleaned.hasPrefix(".") {
            cleaned = String(cleaned.dropFirst())
        }
        if cleaned.contains("*") {
            cleaned = cleaned.replacingOccurrences(of: "*", with: "")
        }
        return cleaned.isEmpty ? "backloop.dev" : cleaned
    }

    /// Builds a valid DNS loopback host (e.g. `127-0-0-1.backloop.dev`) from a domain or custom host.
    nonisolated public static func buildLoopbackHost(from rawDomain: String, ipAddress: String = "127.0.0.1") -> String {
        let trimmed = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        let ipPrefix = ipAddress.replacingOccurrences(of: ".", with: "-")
        if !trimmed.isEmpty && !trimmed.contains("*") && trimmed.hasPrefix("\(ipPrefix).") {
            return trimmed
        }
        let cleanDomain = sanitizeLoopbackDomain(trimmed)
        if cleanDomain.hasPrefix("127-0-0-1.") {
            let suffix = String(cleanDomain.dropFirst("127-0-0-1.".count))
            return "\(ipPrefix).\(suffix)"
        }
        return "\(ipPrefix).\(cleanDomain)"
    }

    /// Strictly encodes a manifest URL inside `itms-services://?action=download-manifest&url=...`
    /// so `&`, `=`, `?`, and `/` inside query-based manifest endpoints (like `genPlist`) are never truncated by iOS.
    nonisolated public static func buildITMSURL(manifestURLString: String) -> URL? {
        let encoded = manifestURLString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? manifestURLString
        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")
    }

    /// Builds the Semi-Local HTTPS manifest generator URL pointing to our local HTTP IPA payload endpoint.
    nonisolated public static func buildSemiLocalManifestURLString(
        bundleIdentifier: String,
        title: String,
        version: String,
        payloadHTTPURLString: String,
        apiBase: String = defaultSemiLocalManifestAPI
    ) -> String {
        var comps = URLComponents(string: apiBase)
        comps?.queryItems = [
            URLQueryItem(name: "bundleid", value: bundleIdentifier),
            URLQueryItem(name: "name", value: title),
            URLQueryItem(name: "version", value: version),
            URLQueryItem(name: "fetchurl", value: payloadHTTPURLString)
        ]
        return comps?.url?.absoluteString ?? apiBase
    }

    /// Generates an RFC-compliant XML OTA manifest plist via `PropertyListSerialization` (safe for all Unicode & `&` chars).
    nonisolated public static func buildManifestPlist(
        ipaURLString: String,
        smallIconURLString: String,
        largeIconURLString: String,
        bundleIdentifier: String,
        version: String,
        title: String
    ) -> Data {
        let manifest: [String: Any] = [
            "items": [
                [
                    "assets": [
                        [
                            "kind": "software-package",
                            "url": ipaURLString
                        ],
                        [
                            "kind": "display-image",
                            "url": smallIconURLString
                        ],
                        [
                            "kind": "full-size-image",
                            "url": largeIconURLString
                        ]
                    ],
                    "metadata": [
                        "bundle-identifier": bundleIdentifier,
                        "bundle-version": version,
                        "kind": "software",
                        "title": title
                    ]
                ]
            ]
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)) ?? Data()
    }

    /// RFC 7233 single-range parser supporting `bytes=A-B`, `bytes=A-`, `bytes=-N`, and 416 validation.
    nonisolated public static func parseByteRange(_ rangeHeader: String?, totalSize: Int64) -> HTTPByteRangeParseResult {
        guard totalSize > 0 else { return .full }
        guard let rangeHeader else { return .full }
        let trimmed = rangeHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let eqIdx = trimmed.firstIndex(of: "=") else { return .full }
        let unit = trimmed[..<eqIdx].lowercased()
        guard unit.hasSuffix("bytes") else { return .full }

        // Only handle the first byte-range spec if multiple are comma-separated
        let rawSpec = String(trimmed[trimmed.index(after: eqIdx)...])
            .components(separatedBy: ",")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bounds = rawSpec.split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return .full }

        let startStr = String(bounds[0]).trimmingCharacters(in: .whitespaces)
        let endStr = String(bounds[1]).trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            // Suffix range: bytes=-N
            guard let suffixLen = Int64(endStr), suffixLen > 0 else { return .unsatisfiable }
            let start = max(0, totalSize - suffixLen)
            return .partial(HTTPByteRange(start: start, end: totalSize - 1))
        }

        guard let start = Int64(startStr), start >= 0 else { return .unsatisfiable }
        if start >= totalSize { return .unsatisfiable }

        let end: Int64
        if endStr.isEmpty {
            end = totalSize - 1
        } else if let parsedEnd = Int64(endStr) {
            if parsedEnd < start { return .unsatisfiable }
            end = min(parsedEnd, totalSize - 1)
        } else {
            return .unsatisfiable
        }

        return .partial(HTTPByteRange(start: start, end: end))
    }

    nonisolated private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - TLS Identity & Health Inspection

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
        if let certChain = first[kSecImportItemCertChain as String] as? [SecCertificate], certChain.count > 1 {
            // Preserve intermediate CA chain so iOS NWProtocolTLS presents full trust chain to installd.
            let intermediates = Array(certChain.dropFirst())
            if let chained = sec_identity_create_with_certificates(secIdentity, intermediates as CFArray) {
                return chained
            }
        }
        return sec_identity_create(secIdentity)
    }

    public static func inspectLocalTLSCertificate(store: WorkspaceStore = .shared, password: String = "tsign") -> LocalTLSCertStatus? {
        let customURL = store.customBackloopP12URL
        let url = customURL ?? Bundle.main.url(forResource: "backloop", withExtension: "p12")
        guard let url, let data = try? Data(contentsOf: url),
              let meta = MobileProvisionParser.inspectPKCS12Metadata(data: data, password: password) else {
            return nil
        }
        return LocalTLSCertStatus(
            commonName: meta.subject,
            issuer: meta.issuer,
            expiresAt: meta.notAfter,
            isExpired: meta.isExpired,
            isCustom: customURL != nil
        )
    }

    /// Fetches a live SSL pack JSON (backloop-compatible `{ cert, ca, key1, key2, info.domains.commonName }`) and saves it as a local PKCS#12.
    public static func refreshSSLPack(from urlString: String = "https://backloop.dev/pack.json", store: WorkspaceStore = .shared) async throws -> LocalTLSCertStatus {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let certPEM = obj["cert"] as? String else {
            throw URLError(.cannotDecodeContentData)
        }
        let caPEM = obj["ca"] as? String
        let key1 = (obj["key1"] as? String) ?? ""
        let key2 = (obj["key2"] as? String) ?? ""
        let keyPEM = (key1 + "\n" + key2).trimmingCharacters(in: .whitespacesAndNewlines)
        let info = obj["info"] as? [String: Any]
        let domains = info?["domains"] as? [String: Any]
        let rawDomain = (domains?["commonName"] as? String) ?? "backloop.dev"
        let cleanDomain = sanitizeLoopbackDomain(rawDomain)

        guard let p12Data = MobileProvisionParser.convertPEMToPKCS12(
            certPEM: certPEM,
            caPEM: caPEM,
            keyPEM: keyPEM,
            password: "tsign"
        ) else {
            throw URLError(.cannotParseResponse)
        }

        let fileName = "ota-tls-\(UUID().uuidString.prefix(8)).p12"
        let destURL = store.certsDir.appendingPathComponent(fileName)
        try p12Data.write(to: destURL, options: .atomic)
        store.customBackloopP12FileName = fileName
        store.customBackloopDomain = cleanDomain

        if let status = inspectLocalTLSCertificate(store: store) {
            store.appendLog("OTA", "Đã cập nhật chứng chỉ TLS (\(status.commonName), hết hạn: \(status.expiresAt?.formatted(date: .abbreviated, time: .omitted) ?? "—"))", level: status.isExpired ? .warning : .success)
            return status
        }
        return LocalTLSCertStatus(commonName: cleanDomain, issuer: nil, expiresAt: nil, isExpired: false, isCustom: true)
    }

    // MARK: - Server Lifecycle

    public func start(
        for item: LocalIPAItem,
        mode overrideMode: OTAServerMode? = nil,
        store: WorkspaceStore = .shared
    ) throws {
        stop()
        state = .starting
        requestEvents = []
        tlsWarningMessage = nil
        sessionToken = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

        let ipaURL = store.ipaURL(for: item)
        guard FileManager.default.fileExists(atPath: ipaURL.path) else {
            state = .failed("Không tìm thấy file IPA tại đường dẫn lưu trữ.")
            return
        }

        currentItem = item
        currentIPAURL = ipaURL
        activeAppName = item.displayName

        if let iconURL = store.iconURL(for: item), let d = try? Data(contentsOf: iconURL) {
            currentIconData = d
        } else {
            currentIconData = UIImage(systemName: "app.fill")?.pngData() ?? Data()
        }

        let mode = overrideMode ?? store.signingDefaults.otaServerMode
        activeMode = mode
        activeTransferCount = 0
        cumulativeIPABytesSent = 0

        let params: NWParameters
        let resolvedHost: String
        let domainSuffix: String

        if mode == .fullyLocal {
            if let tlsStatus = Self.inspectLocalTLSCertificate(store: store), tlsStatus.isExpired {
                let expStr = tlsStatus.expiresAt.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .none) } ?? ""
                tlsWarningMessage = store.language == .vi
                    ? "Chứng chỉ TLS cục bộ (\(tlsStatus.commonName)) đã hết hạn \(expStr). Khuyên chuyển sang chế độ Semi-Local HTTP."
                    : "Local TLS certificate (\(tlsStatus.commonName)) expired \(expStr). Switch to Semi-Local HTTP mode."
            }

            guard let secIdentity = Self.loadBackloopIdentity(customP12URL: store.customBackloopP12URL) ?? Self.loadBackloopIdentity() else {
                state = .failed("Không tải được chứng chỉ TLS nội bộ. Hãy chuyển sang chế độ Semi-Local HTTP.")
                return
            }
            let tlsOptions = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
            sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
            params = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())

            let rawDomain: String = {
                if let custom = store.customBackloopDomain?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                    return custom
                }
                if let domainURL = Bundle.main.url(forResource: "backloop_domain", withExtension: "txt"),
                   let txt = try? String(contentsOf: domainURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                   !txt.isEmpty {
                    return txt
                }
                return "backloop.dev"
            }()
            domainSuffix = Self.sanitizeLoopbackDomain(rawDomain)
            resolvedHost = Self.buildLoopbackHost(from: rawDomain, ipAddress: "127.0.0.1")
        } else {
            params = NWParameters.tcp
            domainSuffix = ""
            if store.signingDefaults.onlyUseLocalhost {
                resolvedHost = "127.0.0.1"
            } else {
                resolvedHost = WiFiUploaderServer.localWiFiAddress() ?? "127.0.0.1"
            }
        }

        params.allowLocalEndpointReuse = true
        activeResolvedHost = resolvedHost

        let customPort = store.signingDefaults.customOTAPort
        let nwListener: NWListener
        if customPort > 1024, let nwPort = NWEndpoint.Port(rawValue: customPort), let preferred = try? NWListener(using: params, on: nwPort) {
            nwListener = preferred
        } else {
            nwListener = try NWListener(using: params)
        }
        self.listener = nwListener

        BackgroundKeepAlive.shared.retain(reason: "ota-server", enabled: store.keepAliveEnabled)

        let token = self.sessionToken
        nwListener.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor in
                guard let self else { return }
                switch newState {
                case .ready:
                    if let port = self.listener?.port?.rawValue {
                        self.activePort = port
                        if mode == .semiLocal {
                            let payloadURL = "http://\(resolvedHost):\(port)/\(token).ipa"
                            let manifestURL = Self.buildSemiLocalManifestURLString(
                                bundleIdentifier: item.bundleIdentifier,
                                title: item.displayName,
                                version: item.version,
                                payloadHTTPURLString: payloadURL
                            )
                            self.itmsURL = Self.buildITMSURL(manifestURLString: manifestURL)
                            self.installPageURL = URL(string: "http://\(resolvedHost):\(port)/install")

                            if let lanIP = WiFiUploaderServer.localWiFiAddress() {
                                self.lanInstallURL = URL(string: "http://\(lanIP):\(port)/install")
                            }
                            self.appendTrace("Semi-Local HTTP sẵn sàng tại \(resolvedHost):\(port)")
                            WorkspaceStore.shared.appendLog("OTA", "Semi-Local HTTP sẵn sàng tại \(resolvedHost):\(port) cho \(item.displayName)", level: .info)
                        } else {
                            let manifestURL = "https://\(resolvedHost):\(port)/\(token).plist"
                            self.itmsURL = Self.buildITMSURL(manifestURLString: manifestURL)
                            self.installPageURL = URL(string: "https://\(resolvedHost):\(port)/install")

                            if let lanIP = WiFiUploaderServer.localWiFiAddress() {
                                let lanHost = Self.buildLoopbackHost(from: domainSuffix, ipAddress: lanIP)
                                self.lanInstallURL = URL(string: "https://\(lanHost):\(port)/install")
                            }
                            self.appendTrace("Local HTTPS sẵn sàng tại \(resolvedHost):\(port)")
                            WorkspaceStore.shared.appendLog("OTA", "Máy chủ HTTPS sẵn sàng tại \(resolvedHost):\(port) cho \(item.displayName)", level: .info)
                        }
                        self.state = .servingManifest
                    }
                case .failed(let err):
                    self.state = .failed(err.localizedDescription)
                    self.appendTrace("Lỗi máy chủ: \(err.localizedDescription)")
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

    /// Stops the server only if idle or failed; keeps it alive during `.servingManifest` and active streaming
    /// so dismissing a sheet right after tapping iOS's Install prompt never kills `appstored`'s fetch.
    public func stopIfNotStreaming() {
        if activeTransferCount > 0 || state.isStreaming {
            appendTrace("Giữ máy chủ chạy nền trong khi iOS đang tải IPA...")
            return
        }
        if case .servingManifest = state {
            appendTrace("Giữ máy chủ chờ iOS kết nối tải IPA (tự tắt sau 120s)...")
            scheduleGracefulAutoStop(afterSeconds: 120)
            return
        }
        stop()
    }

    public func stop() {
        autoStopTask?.cancel()
        autoStopTask = nil
        listener?.cancel()
        listener = nil
        activePort = 0
        activeAppName = ""
        activeTransferCount = 0
        cumulativeIPABytesSent = 0
        itmsURL = nil
        installPageURL = nil
        lanInstallURL = nil
        tlsWarningMessage = nil
        state = .idle
        BackgroundKeepAlive.shared.release(reason: "ota-server")
    }

    private func scheduleGracefulAutoStop(afterSeconds: UInt64 = 45) {
        autoStopTask?.cancel()
        autoStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: afterSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.activeTransferCount == 0 {
                switch self.state {
                case .installingPrompted, .servingManifest:
                    self.stop()
                default:
                    break
                }
            }
        }
    }

    private func appendTrace(_ event: String) {
        let line = "[\(Self.traceDateFormatter.string(from: Date()))] \(event)"
        requestEvents.insert(line, at: 0)
        if requestEvents.count > 25 {
            requestEvents = Array(requestEvents.prefix(25))
        }
    }

    // MARK: - HTTP/1.1 Connection & Streaming

    nonisolated private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: serverQueue)
        var headerBuffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)

        func readHeaders() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
                guard let self else {
                    connection.cancel()
                    return
                }
                if let data {
                    headerBuffer.append(data)
                }
                if headerBuffer.count > 65_536 {
                    self.sendSimpleResponse(connection: connection, status: "431 Request Header Fields Too Large", contentType: "text/plain", body: Data(), headOnly: false)
                    return
                }

                if headerBuffer.range(of: delimiter) != nil || isComplete || error != nil {
                    guard let requestText = String(data: headerBuffer, encoding: .utf8), !requestText.isEmpty else {
                        connection.cancel()
                        return
                    }
                    let lines = requestText.components(separatedBy: "\r\n")
                    let firstLine = lines.first ?? ""
                    let parts = firstLine.split(separator: " ")
                    let method = parts.first.map { String($0).uppercased() } ?? "GET"
                    let path = parts.count >= 2 ? (String(parts[1]).components(separatedBy: "?").first ?? "/") : "/"
                    let hostHeader = lines
                        .first(where: { $0.lowercased().hasPrefix("host:") })?
                        .dropFirst(5)
                        .trimmingCharacters(in: .whitespaces) ?? ""
                    let rangeHeader = lines
                        .first(where: { $0.lowercased().hasPrefix("range:") })?
                        .dropFirst(6)
                        .trimmingCharacters(in: .whitespaces)

                    Task { @MainActor in
                        self.routeRequest(
                            method: method,
                            path: path,
                            hostHeader: hostHeader,
                            rangeHeader: rangeHeader,
                            connection: connection
                        )
                    }
                } else {
                    readHeaders()
                }
            }
        }

        readHeaders()
    }

    private func routeRequest(
        method: String,
        path: String,
        hostHeader: String,
        rangeHeader: String?,
        connection: NWConnection
    ) {
        let isHead = (method == "HEAD")
        let scheme = (activeMode == .semiLocal) ? "http" : "https"
        let fallbackHost = "\(activeResolvedHost):\(activePort)"
        let host = hostHeader.isEmpty ? fallbackHost : hostHeader
        let baseURL = "\(scheme)://\(host)"

        if path == "/manifest.plist" || path == "/\(sessionToken).plist" {
            guard let item = currentItem else {
                sendSimpleResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Missing app".utf8), headOnly: isHead)
                return
            }
            appendTrace("\(method) \(path) -> 200 Manifest")
            state = .servingManifest
            let plistData = Self.buildManifestPlist(
                ipaURLString: "\(baseURL)/\(sessionToken).ipa",
                smallIconURLString: "\(baseURL)/icon-57.png",
                largeIconURLString: "\(baseURL)/icon-512.png",
                bundleIdentifier: item.bundleIdentifier,
                version: item.version,
                title: item.displayName
            )
            sendSimpleResponse(connection: connection, status: "200 OK", contentType: "text/xml; charset=utf-8", body: plistData, headOnly: isHead)
            return
        }

        if path == "/icon-57.png" || path == "/icon-512.png" {
            let data = currentIconData ?? Data()
            sendSimpleResponse(connection: connection, status: "200 OK", contentType: "image/png", body: data, headOnly: isHead)
            return
        }

        if path == "/install" || path == "/" {
            let item = currentItem
            let appName = Self.escapeHTML(item?.displayName ?? "App")
            let itmsHref: String
            if activeMode == .semiLocal, let item {
                let payloadURL = "\(baseURL)/\(sessionToken).ipa"
                let manifestURL = Self.buildSemiLocalManifestURLString(
                    bundleIdentifier: item.bundleIdentifier,
                    title: item.displayName,
                    version: item.version,
                    payloadHTTPURLString: payloadURL
                )
                itmsHref = Self.buildITMSURL(manifestURLString: manifestURL)?.absoluteString ?? ""
            } else {
                let manifestURL = "\(baseURL)/\(sessionToken).plist"
                itmsHref = Self.buildITMSURL(manifestURLString: manifestURL)?.absoluteString ?? ""
            }
            appendTrace("\(method) \(path) -> 200 Install Page")
            let html = """
            <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
            <title>Cài đặt \(appName) - T-Sign</title>
            <style>body{font-family:-apple-system,sans-serif;background:#0E1017;color:#fff;display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0;padding:20px;box-sizing:border-box}
            .card{background:#191C26;padding:28px;border-radius:20px;text-align:center;max-width:340px;width:100%}
            h2{margin:0 0 8px;font-size:20px}p{margin:0;color:#949AB3;font-size:14px;line-height:1.5}
            a{display:inline-block;margin-top:18px;padding:13px 26px;background:#06B6D4;color:#fff;text-decoration:none;border-radius:14px;font-weight:700;font-size:15px}</style>
            </head><body><div class="card"><h2>\(appName)</h2><p>Chạm nút bên dưới nếu hộp thoại cài đặt iOS chưa tự hiện lên.</p>
            <a href="\(itmsHref)">Cài đặt trên iPhone / iPad</a></div>
            <script>setTimeout(function(){window.location.href="\(itmsHref)";},180);</script></body></html>
            """
            sendSimpleResponse(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8), headOnly: isHead)
            return
        }

        if path == "/app.ipa" || path == "/\(sessionToken).ipa" {
            guard let ipaURL = currentIPAURL else {
                sendSimpleResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data(), headOnly: isHead)
                return
            }
            streamIPAFile(ipaURL: ipaURL, isHead: isHead, rangeHeader: rangeHeader, connection: connection)
            return
        }

        sendSimpleResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8), headOnly: isHead)
    }

    nonisolated private func sendSimpleResponse(
        connection: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        headOnly: Bool
    ) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var packet = Data(header.utf8)
        if !headOnly {
            packet.append(body)
        }
        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func streamIPAFile(ipaURL: URL, isHead: Bool, rangeHeader: String?, connection: NWConnection) {
        let totalSize = Int64((try? FileManager.default.attributesOfItem(atPath: ipaURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
        guard totalSize > 0 else {
            sendSimpleResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data(), headOnly: isHead)
            return
        }

        let rangeResult = Self.parseByteRange(rangeHeader, totalSize: totalSize)
        switch rangeResult {
        case .unsatisfiable:
            let header = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(totalSize)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
            appendTrace("Range không hợp lệ -> 416")
            return

        case .full:
            if isHead {
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nContent-Length: \(totalSize)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                appendTrace("HEAD /app.ipa -> 200 (\(ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)))")
                connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }
            appendTrace("GET /app.ipa -> 200 (Full)")
            beginStreaming(ipaURL: ipaURL, startByte: 0, endByte: totalSize - 1, totalSize: totalSize, isPartial: false, connection: connection)

        case .partial(let range):
            if isHead {
                let header = "HTTP/1.1 206 Partial Content\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(range.start)-\(range.end)/\(totalSize)\r\nContent-Length: \(range.length)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                appendTrace("HEAD /app.ipa (bytes \(range.start)-\(range.end)) -> 206")
                connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }
            appendTrace("GET /app.ipa (bytes \(range.start)-\(range.end)) -> 206")
            beginStreaming(ipaURL: ipaURL, startByte: range.start, endByte: range.end, totalSize: totalSize, isPartial: true, connection: connection)
        }
    }

    private func beginStreaming(
        ipaURL: URL,
        startByte: Int64,
        endByte: Int64,
        totalSize: Int64,
        isPartial: Bool,
        connection: NWConnection
    ) {
        let contentLength = max(0, endByte - startByte + 1)
        let isTinyProbe = isPartial && contentLength <= 64
        let isFullFileStream = !isPartial || (startByte == 0 && endByte >= totalSize - 1)

        var header = isPartial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: application/octet-stream\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Content-Length: \(contentLength)\r\n"
        if isPartial {
            header += "Content-Range: bytes \(startByte)-\(endByte)/\(totalSize)\r\n"
        }
        header += "Connection: close\r\n\r\n"

        if !isTinyProbe {
            activeTransferCount += 1
            autoStopTask?.cancel()
            autoStopTask = nil
        }

        let headerData = Data(header.utf8)
        let queue = serverQueue
        queue.async { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            guard let handle = try? FileHandle(forReadingFrom: ipaURL) else {
                self.finishTransferAccounting(isTinyProbe: isTinyProbe, deliveredBytes: 0, isFullFileStream: false, totalSize: totalSize, completedCleanly: false)
                connection.cancel()
                return
            }
            do {
                try handle.seek(toOffset: UInt64(startByte))
            } catch {
                try? handle.close()
                self.finishTransferAccounting(isTinyProbe: isTinyProbe, deliveredBytes: 0, isFullFileStream: false, totalSize: totalSize, completedCleanly: false)
                connection.cancel()
                return
            }

            connection.send(content: headerData, completion: .contentProcessed { [weak self] err in
                if err != nil {
                    try? handle.close()
                    self?.finishTransferAccounting(isTinyProbe: isTinyProbe, deliveredBytes: 0, isFullFileStream: false, totalSize: totalSize, completedCleanly: false)
                    connection.cancel()
                    return
                }
                self?.sendNextChunk(
                    handle: handle,
                    remaining: contentLength,
                    startByte: startByte,
                    totalSize: totalSize,
                    sentInRequest: 0,
                    isTinyProbe: isTinyProbe,
                    isFullFileStream: isFullFileStream,
                    lastUIReport: Date.distantPast,
                    connection: connection
                )
            })
        }
    }

    nonisolated private func finishTransferAccounting(
        isTinyProbe: Bool,
        deliveredBytes: Int64,
        isFullFileStream: Bool,
        totalSize: Int64,
        completedCleanly: Bool
    ) {
        guard !isTinyProbe else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activeTransferCount = max(0, self.activeTransferCount - 1)
            if completedCleanly {
                self.cumulativeIPABytesSent = min(totalSize, self.cumulativeIPABytesSent + deliveredBytes)
                let reachedFullThreshold = isFullFileStream || (totalSize > 0 && self.cumulativeIPABytesSent >= Int64(Double(totalSize) * 0.90))
                if self.activeTransferCount == 0 && reachedFullThreshold {
                    self.state = .installingPrompted
                    self.appendTrace("Đã đẩy 100% gói IPA sang iOS — đang cài đặt")
                    self.scheduleGracefulAutoStop(afterSeconds: 45)
                }
            } else if self.activeTransferCount == 0, case .streamingIPA = self.state {
                self.state = .servingManifest
            }
        }
    }

    nonisolated private func sendNextChunk(
        handle: FileHandle,
        remaining: Int64,
        startByte: Int64,
        totalSize: Int64,
        sentInRequest: Int64,
        isTinyProbe: Bool,
        isFullFileStream: Bool,
        lastUIReport: Date,
        connection: NWConnection
    ) {
        if remaining <= 0 {
            try? handle.close()
            connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            finishTransferAccounting(
                isTinyProbe: isTinyProbe,
                deliveredBytes: sentInRequest,
                isFullFileStream: isFullFileStream,
                totalSize: totalSize,
                completedCleanly: true
            )
            return
        }

        let toRead = Int(min(remaining, 262_144))
        let chunk: Data
        do {
            chunk = (try handle.read(upToCount: toRead)) ?? Data()
        } catch {
            try? handle.close()
            finishTransferAccounting(isTinyProbe: isTinyProbe, deliveredBytes: 0, isFullFileStream: false, totalSize: totalSize, completedCleanly: false)
            connection.cancel()
            return
        }
        if chunk.isEmpty {
            try? handle.close()
            finishTransferAccounting(isTinyProbe: isTinyProbe, deliveredBytes: 0, isFullFileStream: false, totalSize: totalSize, completedCleanly: false)
            connection.cancel()
            return
        }

        let newSentInReq = sentInRequest + Int64(chunk.count)
        let newRemaining = remaining - Int64(chunk.count)
        let now = Date()
        let shouldReportUI = (newRemaining <= 0) || (now.timeIntervalSince(lastUIReport) >= 0.08)
        let nextReportTime = shouldReportUI ? now : lastUIReport

        if shouldReportUI && !isTinyProbe {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let reportedSent = isFullFileStream
                    ? min(totalSize, startByte + newSentInReq)
                    : min(totalSize, self.cumulativeIPABytesSent + newSentInReq)
                let pct = totalSize > 0 ? min(1.0, Double(reportedSent) / Double(totalSize)) : 0
                self.state = .streamingIPA(progress: pct, sentBytes: reportedSent, totalBytes: totalSize)
            }
        }

        connection.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil {
                try? handle.close()
                self?.finishTransferAccounting(isTinyProbe: isTinyProbe, deliveredBytes: 0, isFullFileStream: false, totalSize: totalSize, completedCleanly: false)
                connection.cancel()
                return
            }
            self?.sendNextChunk(
                handle: handle,
                remaining: newRemaining,
                startByte: startByte,
                totalSize: totalSize,
                sentInRequest: newSentInReq,
                isTinyProbe: isTinyProbe,
                isFullFileStream: isFullFileStream,
                lastUIReport: nextReportTime,
                connection: connection
            )
        })
    }
}
