// language: Swift, file: AntiRevokeDNSGenerator.swift, target: iOS 17+ / Swift 5.9

import Foundation
import Network

public enum AntiRevokeDNSProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case localBlackhole
    case nextdns
    case adguard
    case cloudflare
    case quad9
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .localBlackhole: return "Chặn OCSP cục bộ (Khuyên dùng)"
        case .nextdns: return "NextDNS (Custom ID)"
        case .adguard: return "AdGuard DNS DoH"
        case .cloudflare: return "Cloudflare DoH (1.1.1.1)"
        case .quad9: return "Quad9 Security DoH"
        case .custom: return "Custom DoH URL"
        }
    }

    public var subtitle: String {
        switch self {
        case .localBlackhole: return "Chỉ chặn tên miền OCSP/PPQ cục bộ — không ảnh hưởng tốc độ mạng"
        case .nextdns: return "Mã hóa toàn bộ DNS qua hồ sơ NextDNS cá nhân"
        case .adguard: return "Mã hóa DoH kèm bộ lọc quảng cáo & theo dõi"
        case .cloudflare: return "DNS over HTTPS tốc độ cao 1.1.1.1"
        case .quad9: return "DNS over HTTPS bảo mật 9.9.9.9"
        case .custom: return "Tự nhập máy chủ DoH HTTPS tùy chỉnh"
        }
    }

    public var defaultDoHURL: String {
        switch self {
        case .localBlackhole: return "https://0.0.0.0/dns-query"
        case .nextdns: return "https://dns.nextdns.io/"
        case .adguard: return "https://dns.adguard-dns.com/dns-query"
        case .cloudflare: return "https://cloudflare-dns.com/dns-query"
        case .quad9: return "https://dns.quad9.net/dns-query"
        case .custom: return "https://dns.nextdns.io/"
        }
    }

    public var serverAddresses: [String] {
        switch self {
        case .localBlackhole: return ["0.0.0.0"]
        case .nextdns: return ["45.90.28.0", "45.90.30.0"]
        case .adguard: return ["94.140.14.14", "94.140.15.15"]
        case .cloudflare: return ["1.1.1.1", "1.0.0.1"]
        case .quad9: return ["9.9.9.9", "149.112.112.112"]
        case .custom: return []
        }
    }
}

public enum AntiRevokeDNSGenerator {
    /// Standard Apple OCSP / PPQ / certificate-revocation check endpoints filtered by sideload Anti-Revoke DNS profiles.
    public static let defaultBlockedDomains: [String] = [
        "ocsp.apple.com",
        "ocsp2.apple.com",
        "ppq.apple.com",
        "valid.apple.com",
        "crl.apple.com",
        "crl3.digicert.com",
        "crl4.digicert.com",
        "certs.apple.com",
        "mesu.apple.com"
    ]

    /// Generates an Apple `.mobileconfig` XML Configuration Profile (`com.apple.dnsSettings.managed`).
    /// Uses `PropertyListSerialization` so XML entities and Unicode descriptions are always valid.
    public static func generateProfileData(
        provider: AntiRevokeDNSProvider,
        customEndpointOrID: String = "",
        blockedDomains: [String] = defaultBlockedDomains,
        profileDisplayName: String = "T-Sign Anti-Revoke DNS"
    ) throws -> Data {
        let resolvedDoHURL: String = {
            let trimmed = customEndpointOrID.trimmingCharacters(in: .whitespacesAndNewlines)
            switch provider {
            case .localBlackhole:
                return provider.defaultDoHURL
            case .nextdns:
                if trimmed.lowercased().hasPrefix("https://") {
                    return trimmed
                }
                let cleanID = trimmed.filter { $0.isLetter || $0.isNumber || $0 == "-" }
                return cleanID.isEmpty ? "https://dns.nextdns.io/" : "https://dns.nextdns.io/\(cleanID)"
            case .custom:
                return trimmed.lowercased().hasPrefix("https://") ? trimmed : provider.defaultDoHURL
            default:
                return provider.defaultDoHURL
            }
        }()

        let cleanBlocked = blockedDomains
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let effectiveBlocked = cleanBlocked.isEmpty ? defaultBlockedDomains : cleanBlocked

        var dnsSettings: [String: Any] = [
            "DNSProtocol": "HTTPS",
            "ServerURL": resolvedDoHURL
        ]
        if !provider.serverAddresses.isEmpty {
            dnsSettings["ServerAddresses"] = provider.serverAddresses
        }

        // Local Blackhole mode intercepts ONLY Apple OCSP/PPQ domains (`ConnectIfNeeded` → sinkhole `0.0.0.0`)
        // and leaves all other traffic on the device's native Wi-Fi/5G DNS (`Disconnect`).
        // Upstream DoH providers route all queries through the encrypted resolver (`Connect`).
        let onDemandRules: [[String: Any]]
        if provider == .localBlackhole {
            onDemandRules = [
                [
                    "Action": "EvaluateConnection",
                    "ActionParameters": [
                        [
                            "DomainAction": "ConnectIfNeeded",
                            "Domains": effectiveBlocked
                        ]
                    ]
                ],
                [
                    "Action": "Disconnect"
                ]
            ]
        } else {
            onDemandRules = [
                [
                    "Action": "Connect"
                ]
            ]
        }

        let dnsPayloadUUID = UUID().uuidString
        let rootUUID = UUID().uuidString

        let dnsPayload: [String: Any] = [
            "PayloadType": "com.apple.dnsSettings.managed",
            "PayloadVersion": 1,
            "PayloadIdentifier": "com.tsign.ios.antirevoke.dns.\(dnsPayloadUUID.prefix(8))",
            "PayloadUUID": dnsPayloadUUID,
            "PayloadDisplayName": "T-Sign DNS (\(provider.displayName))",
            "PayloadDescription": "Managed DNS profile protecting Enterprise/Developer sideload certificates against Apple OCSP/PPQ checks.",
            "DNSSettings": dnsSettings,
            "OnDemandRules": onDemandRules
        ]

        let root: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": "com.tsign.ios.antirevoke.profile",
            "PayloadUUID": rootUUID,
            "PayloadDisplayName": profileDisplayName,
            "PayloadOrganization": "T-Sign iOS",
            "PayloadDescription": "Cài hồ sơ DNS bảo vệ chứng chỉ khỏi kiểm tra thu hồi Apple OCSP/PPQ (\(effectiveBlocked.count) tên miền). Vào Cài đặt → Đã tải về hồ sơ → Cài đặt.",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [dnsPayload]
        ]

        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }
}

/// Lightweight loopback HTTP server serving a `.mobileconfig` profile with `application/x-apple-aspen-config`
/// so Safari immediately prompts iOS Settings to install the DNS configuration profile.
@MainActor
public final class MobileConfigInstallServer: ObservableObject {
    public static let shared = MobileConfigInstallServer()

    @Published public var isServing: Bool = false
    @Published public var installURL: URL?

    private var listener: NWListener?
    private var profileData: Data = Data()
    private var fileName: String = "T-Sign-AntiRevoke-DNS.mobileconfig"
    private let queue = DispatchQueue(label: "com.tsign.mobileconfig.server", qos: .userInitiated)
    private var autoStopTask: Task<Void, Never>?

    public func serve(profileData: Data, fileName: String = "T-Sign-AntiRevoke-DNS.mobileconfig") async throws -> URL {
        stop()
        self.profileData = profileData
        self.fileName = fileName

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let loopback = IPv4Address("127.0.0.1") {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(loopback), port: .any)
        }
        let nwListener = try NWListener(using: params)
        self.listener = nwListener

        let payload = profileData
        let safeFile = fileName
        let url: URL = try await withCheckedThrowingContinuation { cont in
            var resumed = false
            nwListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard !resumed else { return }
                    switch state {
                    case .ready:
                        if let port = self?.listener?.port?.rawValue, port > 0,
                           let u = URL(string: "http://127.0.0.1:\(port)/profile.mobileconfig") {
                            resumed = true
                            self?.isServing = true
                            self?.installURL = u
                            cont.resume(returning: u)
                        }
                    case .failed(let err):
                        resumed = true
                        self?.stop()
                        cont.resume(throwing: err)
                    default:
                        break
                    }
                }
            }
            nwListener.newConnectionHandler = { [weak self] conn in
                self?.handle(conn, payload: payload, fileName: safeFile)
            }
            nwListener.start(queue: queue)
        }

        autoStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.stop()
        }
        return url
    }

    public func stop() {
        autoStopTask?.cancel()
        autoStopTask = nil
        listener?.cancel()
        listener = nil
        isServing = false
        installURL = nil
    }

    nonisolated private func handle(_ connection: NWConnection, payload: Data, fileName: String) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/x-apple-aspen-config\r\nContent-Disposition: attachment; filename=\"\(fileName)\"\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
            var response = Data(header.utf8)
            response.append(payload)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
