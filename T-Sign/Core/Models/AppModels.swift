// language: Swift, file: AppModels.swift, target: iOS 17+ / Swift 5.9

import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Native Haptics Helper

public enum TSignHaptics {
    @MainActor
    public static func light() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    @MainActor
    public static func medium() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }

    @MainActor
    public static func selection() {
        #if canImport(UIKit)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    @MainActor
    public static func success() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    @MainActor
    public static func warning() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
    }

    @MainActor
    public static func error() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
}

// MARK: - SemVer Utility

public enum SemVer {
    public static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        return s
    }

    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let aClean = clean(lhs).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true)
        let bClean = clean(rhs).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true)
        let aParts = (aClean.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        let bParts = (bClean.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        let count = max(aParts.count, bParts.count)
        for i in 0..<count {
            let av = i < aParts.count ? aParts[i] : 0
            let bv = i < bParts.count ? bParts[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        let aPre = aClean.count > 1 ? String(aClean[1]) : ""
        let bPre = bClean.count > 1 ? String(bClean[1]) : ""
        if aPre.isEmpty && !bPre.isEmpty { return .orderedDescending }
        if !aPre.isEmpty && bPre.isEmpty { return .orderedAscending }
        return aPre.compare(bPre)
    }

    public static func isNewer(remote: String, than local: String) -> Bool {
        compare(remote, local) == .orderedDescending
    }
}

// MARK: - Sources & AltStore / Feather / ESign JSON Models

public struct RepoSource: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var url: String
    public var subtitle: String?
    public var iconURL: String?
    public var category: String
    public var isEnabled: Bool
    public var appCount: Int
    public var lastRefreshedAt: Date?
    public var lastError: String?
    public var latencyMs: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        url: String,
        subtitle: String? = nil,
        iconURL: String? = nil,
        category: String = "Community",
        isEnabled: Bool = true,
        appCount: Int = 0,
        lastRefreshedAt: Date? = nil,
        lastError: String? = nil,
        latencyMs: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.subtitle = subtitle
        self.iconURL = iconURL
        self.category = category
        self.isEnabled = isEnabled
        self.appCount = appCount
        self.lastRefreshedAt = lastRefreshedAt
        self.lastError = lastError
        self.latencyMs = latencyMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        url = try c.decode(String.self, forKey: .url)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        iconURL = try c.decodeIfPresent(String.self, forKey: .iconURL)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? "Community"
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        appCount = try c.decodeIfPresent(Int.self, forKey: .appCount) ?? 0
        lastRefreshedAt = try c.decodeIfPresent(Date.self, forKey: .lastRefreshedAt)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs)
    }
}

public struct StoreAppVersion: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(version)-\(downloadURL ?? "")" }
    public let version: String
    public let date: String?
    public let localizedDescription: String?
    public let downloadURL: String?
    public let size: Int64?
    public let minOSVersion: String?
    public let sha256: String?
}

public struct StoreAppMirror: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(sourceURL)::\(sourceName)" }
    public let sourceName: String
    public let sourceURL: String
    public let versions: [StoreAppVersion]

    public var latestVersion: StoreAppVersion? {
        versions.first
    }
}

public struct StoreApp: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(sourceURL)::\(bundleIdentifier)::\(name)" }
    public let name: String
    public let bundleIdentifier: String
    public let developerName: String?
    public let subtitle: String?
    public let localizedDescription: String?
    public let iconURL: String?
    public let tintColor: String?
    public let category: String?
    public let screenshotURLs: [String]
    public let versions: [StoreAppVersion]
    public let sourceName: String
    public let sourceURL: String
    public let mirrors: [StoreAppMirror]

    public init(
        name: String,
        bundleIdentifier: String,
        developerName: String?,
        subtitle: String?,
        localizedDescription: String?,
        iconURL: String?,
        tintColor: String?,
        category: String?,
        screenshotURLs: [String],
        versions: [StoreAppVersion],
        sourceName: String,
        sourceURL: String,
        mirrors: [StoreAppMirror] = []
    ) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.developerName = developerName
        self.subtitle = subtitle
        self.localizedDescription = localizedDescription
        self.iconURL = iconURL
        self.tintColor = tintColor
        self.category = category
        self.screenshotURLs = screenshotURLs
        self.versions = versions
        self.sourceName = sourceName
        self.sourceURL = sourceURL
        self.mirrors = mirrors.isEmpty
            ? [StoreAppMirror(sourceName: sourceName, sourceURL: sourceURL, versions: versions)]
            : mirrors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        bundleIdentifier = try c.decode(String.self, forKey: .bundleIdentifier)
        developerName = try c.decodeIfPresent(String.self, forKey: .developerName)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        localizedDescription = try c.decodeIfPresent(String.self, forKey: .localizedDescription)
        iconURL = try c.decodeIfPresent(String.self, forKey: .iconURL)
        tintColor = try c.decodeIfPresent(String.self, forKey: .tintColor)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        screenshotURLs = try c.decodeIfPresent([String].self, forKey: .screenshotURLs) ?? []
        versions = try c.decodeIfPresent([StoreAppVersion].self, forKey: .versions) ?? []
        sourceName = try c.decode(String.self, forKey: .sourceName)
        sourceURL = try c.decode(String.self, forKey: .sourceURL)
        let decodedMirrors = try c.decodeIfPresent([StoreAppMirror].self, forKey: .mirrors) ?? []
        mirrors = decodedMirrors.isEmpty
            ? [StoreAppMirror(sourceName: sourceName, sourceURL: sourceURL, versions: versions)]
            : decodedMirrors
    }

    public var latestVersion: StoreAppVersion? {
        versions.first
    }

    public var primaryDownloadURL: String? {
        latestVersion?.downloadURL
    }

    public var shortVersionLabel: String {
        guard let raw = latestVersion?.version, !raw.isEmpty else { return "—" }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 14 { return cleaned }
        return String(cleaned.prefix(12)) + "…"
    }

    public var formattedSize: String {
        guard let bytes = latestVersion?.size, bytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

public struct StoreNewsItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(sourceName)::\(identifier)" }
    public let identifier: String
    public let title: String
    public let caption: String?
    public let date: String?
    public let imageURL: String?
    public let url: String?
    public let appID: String?
    public let sourceName: String
}

public struct InstalledAppUpdate: Identifiable, Sendable {
    public var id: String { "\(localIPA.id.uuidString)->\(remoteApp.id)" }
    public let localIPA: LocalIPAItem
    public let remoteApp: StoreApp
    public let latestVersion: String
    public let downloadURL: String
}

// MARK: - Self-OTA Auto-Updater Models

public struct AppReleaseUpdate: Identifiable, Codable, Equatable, Sendable {
    public var id: String { tagName }
    public let version: String
    public let tagName: String
    public let title: String
    public let releaseNotes: String
    public let downloadURL: URL
    public let publishedAt: String?
    public let fileSize: Int64?
    public let htmlURL: URL?
    public let sha256: String?

    public init(
        version: String,
        tagName: String,
        title: String,
        releaseNotes: String,
        downloadURL: URL,
        publishedAt: String? = nil,
        fileSize: Int64? = nil,
        htmlURL: URL? = nil,
        sha256: String? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.releaseNotes = releaseNotes
        self.downloadURL = downloadURL
        self.publishedAt = publishedAt
        self.fileSize = fileSize
        self.htmlURL = htmlURL
        self.sha256 = sha256
    }

    public var formattedSize: String {
        guard let fileSize, fileSize > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

// MARK: - Local IPA Library & Certificates

public struct LocalIPAItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var displayName: String
    public var bundleIdentifier: String
    public var version: String
    public var minOSVersion: String?
    public var fileSize: Int64
    public var iconFileName: String?
    public var ipaFileName: String
    public var importedAt: Date
    public var isSigned: Bool
    public var signedWithCertName: String?
    public var injectedTweaks: [String]
    public var dylibs: [String]
    public var entitlementsSummary: String?
    public var hasWatchApp: Bool
    public var pluginCount: Int
    public var sha256: String?

    public init(
        id: UUID = UUID(),
        displayName: String,
        bundleIdentifier: String,
        version: String,
        minOSVersion: String? = nil,
        fileSize: Int64,
        iconFileName: String? = nil,
        ipaFileName: String,
        importedAt: Date = Date(),
        isSigned: Bool = false,
        signedWithCertName: String? = nil,
        injectedTweaks: [String] = [],
        dylibs: [String] = [],
        entitlementsSummary: String? = nil,
        hasWatchApp: Bool = false,
        pluginCount: Int = 0,
        sha256: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.minOSVersion = minOSVersion
        self.fileSize = fileSize
        self.iconFileName = iconFileName
        self.ipaFileName = ipaFileName
        self.importedAt = importedAt
        self.isSigned = isSigned
        self.signedWithCertName = signedWithCertName
        self.injectedTweaks = injectedTweaks
        self.dylibs = dylibs
        self.entitlementsSummary = entitlementsSummary
        self.hasWatchApp = hasWatchApp
        self.pluginCount = pluginCount
        self.sha256 = sha256
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

public enum OCSPStatus: String, Codable, Sendable {
    case unknown
    case valid
    case revoked
    case expired
    case error

    public func label(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.unknown, .vi): return "Chưa kiểm tra"
        case (.unknown, .en): return "Unchecked"
        case (.valid, .vi): return "Hợp lệ"
        case (.valid, .en): return "Active"
        case (.revoked, .vi): return "Đã thu hồi"
        case (.revoked, .en): return "Revoked"
        case (.expired, .vi): return "Hết hạn"
        case (.expired, .en): return "Expired"
        case (.error, .vi): return "Lỗi OCSP"
        case (.error, .en): return "Error"
        }
    }
}

public struct CertificateRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var teamName: String
    public var teamID: String
    public var appIDName: String
    public var applicationIdentifier: String?
    public var profileType: String
    public var creationDate: Date?
    public var expirationDate: Date
    public var isWildcard: Bool
    public var provisionedDevices: [String]
    public var p12FileName: String
    public var provisionFileName: String
    public var password: String
    public var entitlementsText: String
    public var entitlementsSummary: [String: String]
    public var ocspStatus: OCSPStatus
    public var lastCheckedAt: Date?
    public var lastCheckMessage: String?
    public var matchesProvisionProfile: Bool?

    public init(
        id: UUID = UUID(),
        name: String,
        teamName: String,
        teamID: String,
        appIDName: String,
        applicationIdentifier: String? = nil,
        profileType: String = "Distribution",
        creationDate: Date? = nil,
        expirationDate: Date,
        isWildcard: Bool,
        provisionedDevices: [String] = [],
        p12FileName: String,
        provisionFileName: String,
        password: String,
        entitlementsText: String = "",
        entitlementsSummary: [String: String] = [:],
        ocspStatus: OCSPStatus = .unknown,
        lastCheckedAt: Date? = nil,
        lastCheckMessage: String? = nil,
        matchesProvisionProfile: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.teamName = teamName
        self.teamID = teamID
        self.appIDName = appIDName
        self.applicationIdentifier = applicationIdentifier
        self.profileType = profileType
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.isWildcard = isWildcard
        self.provisionedDevices = provisionedDevices
        self.p12FileName = p12FileName
        self.provisionFileName = provisionFileName
        self.password = password
        self.entitlementsText = entitlementsText
        self.entitlementsSummary = entitlementsSummary
        self.ocspStatus = ocspStatus
        self.lastCheckedAt = lastCheckedAt
        self.lastCheckMessage = lastCheckMessage
        self.matchesProvisionProfile = matchesProvisionProfile
    }

    public var daysRemaining: Int {
        Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day ?? 0
    }

    public var isExpired: Bool {
        expirationDate < Date()
    }

    /// Concrete Bundle ID locked to an Explicit provisioning profile (e.g. `app.pisces9618.dusk5616`
    /// from `HH34UVC32L.app.pisces9618.dusk5616`), or `nil` for Wildcard (`TEAMID.*`) profiles.
    /// Falls back to `entitlementsSummary["application-identifier"]` for certificates imported prior to v2.4.1.
    public var explicitBundleID: String? {
        guard !isWildcard else { return nil }
        let rawSource: String? = {
            if let direct = applicationIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
                return direct
            }
            return entitlementsSummary["application-identifier"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        guard let raw = rawSource, !raw.isEmpty, raw != "*", !raw.hasSuffix(".*") else {
            return nil
        }
        if !teamID.isEmpty && raw.hasPrefix("\(teamID).") {
            let stripped = String(raw.dropFirst(teamID.count + 1))
            return stripped.isEmpty ? nil : stripped
        }
        if let dotIdx = raw.firstIndex(of: ".") {
            let prefix = raw[..<dotIdx]
            if prefix.count == 10 && prefix.allSatisfy({ $0.isUppercase || $0.isNumber }) {
                let stripped = String(raw[raw.index(after: dotIdx)...])
                return stripped.isEmpty ? nil : stripped
            }
        }
        return raw
    }
}

// MARK: - Signing Power Options, Defaults & Custom Plist

public enum InstallMethod: String, Codable, CaseIterable, Sendable {
    case localOTA
    case lanWiFi
    case shareExport

    public func label(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.localOTA, .vi): return "OTA Trực tiếp (Backloop)"
        case (.localOTA, .en): return "Local HTTPS OTA"
        case (.lanWiFi, .vi): return "OTA Qua Mạng LAN (QR)"
        case (.lanWiFi, .en): return "LAN Wi-Fi OTA"
        case (.shareExport, .vi): return "Xuất / Chia sẻ IPA"
        case (.shareExport, .en): return "Share / Export IPA"
        }
    }
}

public enum ZipCompressionLevel: Int, Codable, CaseIterable, Sendable {
    case none = 0
    case fast = 1
    case balanced = 6
    case maximum = 9

    public func label(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.none, .vi): return "Không nén (Siêu tốc)"
        case (.none, .en): return "None (Fastest)"
        case (.fast, .vi): return "Nhanh"
        case (.fast, .en): return "Fast"
        case (.balanced, .vi): return "Cân bằng"
        case (.balanced, .en): return "Balanced"
        case (.maximum, .vi): return "Tối đa (Nhỏ nhất)"
        case (.maximum, .en): return "Maximum"
        }
    }
}

public enum AppAppearanceOverride: String, Codable, CaseIterable, Sendable {
    case automatic
    case light
    case dark

    public func label(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.automatic, .vi): return "Tự động"
        case (.automatic, .en): return "System"
        case (.light, .vi): return "Luôn Sáng"
        case (.light, .en): return "Always Light"
        case (.dark, .vi): return "Luôn Tối"
        case (.dark, .en): return "Always Dark"
        }
    }
}

public enum PlistValueType: String, Codable, CaseIterable, Sendable {
    case string
    case bool
    case int
}

public struct PlistCustomEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var key: String
    public var valueType: PlistValueType
    public var stringValue: String
    public var boolValue: Bool
    public var intValue: Int

    public init(
        id: UUID = UUID(),
        key: String,
        valueType: PlistValueType = .string,
        stringValue: String = "",
        boolValue: Bool = true,
        intValue: Int = 0
    ) {
        self.id = id
        self.key = key
        self.valueType = valueType
        self.stringValue = stringValue
        self.boolValue = boolValue
        self.intValue = intValue
    }
}

public enum OTAServerMode: String, Codable, CaseIterable, Sendable {
    case semiLocal
    case fullyLocal

    public func label(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.semiLocal, .vi): return "Semi-Local HTTP (Khuyên dùng)"
        case (.semiLocal, .en): return "Semi-Local HTTP (Recommended)"
        case (.fullyLocal, .vi): return "Fully Local HTTPS (TLS)"
        case (.fullyLocal, .en): return "Fully Local HTTPS (TLS)"
        }
    }

    public func shortLabel(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.semiLocal, .vi): return "Semi-Local"
        case (.semiLocal, .en): return "Semi-Local"
        case (.fullyLocal, .vi): return "Local HTTPS"
        case (.fullyLocal, .en): return "Local HTTPS"
        }
    }
}

public enum TweakInjectPath: String, Codable, CaseIterable, Sendable {
    case executablePath = "@executable_path"
    case rpath = "@rpath"
}

public enum TweakInjectFolder: String, Codable, CaseIterable, Sendable {
    case frameworks = "/Frameworks/"
    case root = "/"

    public func label(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.frameworks, _): return "Frameworks/"
        case (.root, .vi): return "Thư mục gốc (/)"
        case (.root, .en): return "Bundle Root (/)"
        }
    }
}

public enum SigningExecutionMode: String, Codable, CaseIterable, Sendable {
    case certificate
    case adHoc
    case onlyModify

    public func label(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.certificate, .vi): return "Ký chứng chỉ (.p12)"
        case (.certificate, .en): return "Certificate (.p12)"
        case (.adHoc, .vi): return "Ad-Hoc (TrollStore)"
        case (.adHoc, .en): return "Ad-Hoc (TrollStore)"
        case (.onlyModify, .vi): return "Chỉ sửa IPA (Không ký)"
        case (.onlyModify, .en): return "Modify Only (No Sign)"
        }
    }
}

public struct SigningDefaults: Codable, Hashable, Sendable {
    public var ppqProtection: Bool = false
    public var ppqSuffix: String = ""
    public var defaultCompression: ZipCompressionLevel = .balanced
    public var defaultAppearance: AppAppearanceOverride = .automatic
    public var removeProvisioningDefault: Bool = false
    public var forceFileSharingDefault: Bool = true
    public var liquidGlassCompatDefault: Bool = false
    public var gameModeDefault: Bool = false
    public var mergeEntitlementsDefault: Bool = false
    public var fixupARM64eDefault: Bool = true
    public var defaultInjectPath: TweakInjectPath = .executablePath
    public var defaultInjectFolder: TweakInjectFolder = .frameworks
    public var injectIntoExtensionsDefault: Bool = false
    public var keepOriginalIPA: Bool = true
    public var installMethod: InstallMethod = .localOTA
    public var otaServerMode: OTAServerMode = .semiLocal
    public var onlyUseLocalhost: Bool = true
    public var customOTAPort: UInt16 = 0
    public var bundleIDReplacements: [String: String] = [:]
    public var displayNameReplacements: [String: String] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ppqProtection = try c.decodeIfPresent(Bool.self, forKey: .ppqProtection) ?? false
        ppqSuffix = try c.decodeIfPresent(String.self, forKey: .ppqSuffix) ?? ""
        defaultCompression = try c.decodeIfPresent(ZipCompressionLevel.self, forKey: .defaultCompression) ?? .balanced
        defaultAppearance = try c.decodeIfPresent(AppAppearanceOverride.self, forKey: .defaultAppearance) ?? .automatic
        removeProvisioningDefault = try c.decodeIfPresent(Bool.self, forKey: .removeProvisioningDefault) ?? false
        forceFileSharingDefault = try c.decodeIfPresent(Bool.self, forKey: .forceFileSharingDefault) ?? true
        liquidGlassCompatDefault = try c.decodeIfPresent(Bool.self, forKey: .liquidGlassCompatDefault) ?? false
        gameModeDefault = try c.decodeIfPresent(Bool.self, forKey: .gameModeDefault) ?? false
        mergeEntitlementsDefault = try c.decodeIfPresent(Bool.self, forKey: .mergeEntitlementsDefault) ?? false
        fixupARM64eDefault = try c.decodeIfPresent(Bool.self, forKey: .fixupARM64eDefault) ?? true
        defaultInjectPath = try c.decodeIfPresent(TweakInjectPath.self, forKey: .defaultInjectPath) ?? .executablePath
        defaultInjectFolder = try c.decodeIfPresent(TweakInjectFolder.self, forKey: .defaultInjectFolder) ?? .frameworks
        injectIntoExtensionsDefault = try c.decodeIfPresent(Bool.self, forKey: .injectIntoExtensionsDefault) ?? false
        keepOriginalIPA = try c.decodeIfPresent(Bool.self, forKey: .keepOriginalIPA) ?? true
        installMethod = try c.decodeIfPresent(InstallMethod.self, forKey: .installMethod) ?? .localOTA
        otaServerMode = try c.decodeIfPresent(OTAServerMode.self, forKey: .otaServerMode) ?? .semiLocal
        onlyUseLocalhost = try c.decodeIfPresent(Bool.self, forKey: .onlyUseLocalhost) ?? true
        customOTAPort = try c.decodeIfPresent(UInt16.self, forKey: .customOTAPort) ?? 0
        bundleIDReplacements = try c.decodeIfPresent([String: String].self, forKey: .bundleIDReplacements) ?? [:]
        displayNameReplacements = try c.decodeIfPresent([String: String].self, forKey: .displayNameReplacements) ?? [:]
    }
}

// MARK: - Tweaks, Signing Options, Presets, Downloads & Logs

public enum TweakKind: String, Codable, Sendable {
    case dylib
    case framework
    case deb
    case bundle
}

public struct TweakItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var fileName: String
    public var kind: TweakKind
    public var fileSize: Int64
    public var addedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        fileName: String,
        kind: TweakKind,
        fileSize: Int64,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.kind = kind
        self.fileSize = fileSize
        self.addedAt = addedAt
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

public struct SigningOptions: Codable, Hashable, Sendable {
    public var displayName: String = ""
    public var bundleIdentifier: String = ""
    public var version: String = ""
    public var minOSVersion: String = ""
    public var customIconData: Data? = nil
    public var iconBadgeText: String? = nil

    public var enableFileSharing: Bool = true
    public var enableiPadSupport: Bool = false
    public var forceFullscreen: Bool = false
    public var removeSupportedDevices: Bool = true
    public var removeWatchApp: Bool = true
    public var removePlugIns: Bool = false
    public var removeProvisioningAfterSign: Bool = false
    public var disableMinFrameDuration: Bool = false
    public var enableGameMode: Bool = false
    public var supportsDocumentBrowser: Bool = false
    public var allowArbitraryLoads: Bool = false
    public var removeMinimumOSVersion: Bool = false
    public var removeURLSchemes: Bool = false
    public var liquidGlassCompat: Bool = false
    public var forceEnableLiquidGlass: Bool = false
    public var updateLocalizedDisplayNames: Bool = true
    public var appearanceOverride: AppAppearanceOverride = .automatic

    public var signingMode: SigningExecutionMode = .certificate
    public var adHocSign: Bool = false
    public var ppqProtection: Bool = false
    public var ppqSuffix: String = ""
    public var ppqRandomSuffix: Bool = false
    public var weakInject: Bool = true
    public var rewriteSubstratePaths: Bool = true
    public var fixupARM64eSlices: Bool = true
    public var mergeEntitlements: Bool = false
    public var injectPath: TweakInjectPath = .executablePath
    public var injectFolder: TweakInjectFolder = .frameworks
    public var injectIntoExtensions: Bool = false
    public var compressionLevel: ZipCompressionLevel = .balanced

    public var selectedTweakIDs: [UUID] = []
    public var dylibsToRemove: [String] = []
    public var dylibPathReplacements: [String: String] = [:]
    public var removedPlugInNames: Set<String> = []
    public var customURLSchemes: [String] = []
    public var customPlistEntries: [PlistCustomEntry] = []
    public var customEntitlementsXML: String? = nil

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        minOSVersion = try c.decodeIfPresent(String.self, forKey: .minOSVersion) ?? ""
        customIconData = try c.decodeIfPresent(Data.self, forKey: .customIconData)
        iconBadgeText = try c.decodeIfPresent(String.self, forKey: .iconBadgeText)
        enableFileSharing = try c.decodeIfPresent(Bool.self, forKey: .enableFileSharing) ?? true
        enableiPadSupport = try c.decodeIfPresent(Bool.self, forKey: .enableiPadSupport) ?? false
        forceFullscreen = try c.decodeIfPresent(Bool.self, forKey: .forceFullscreen) ?? false
        removeSupportedDevices = try c.decodeIfPresent(Bool.self, forKey: .removeSupportedDevices) ?? true
        removeWatchApp = try c.decodeIfPresent(Bool.self, forKey: .removeWatchApp) ?? true
        removePlugIns = try c.decodeIfPresent(Bool.self, forKey: .removePlugIns) ?? false
        removeProvisioningAfterSign = try c.decodeIfPresent(Bool.self, forKey: .removeProvisioningAfterSign) ?? false
        disableMinFrameDuration = try c.decodeIfPresent(Bool.self, forKey: .disableMinFrameDuration) ?? false
        enableGameMode = try c.decodeIfPresent(Bool.self, forKey: .enableGameMode) ?? false
        supportsDocumentBrowser = try c.decodeIfPresent(Bool.self, forKey: .supportsDocumentBrowser) ?? false
        allowArbitraryLoads = try c.decodeIfPresent(Bool.self, forKey: .allowArbitraryLoads) ?? false
        removeMinimumOSVersion = try c.decodeIfPresent(Bool.self, forKey: .removeMinimumOSVersion) ?? false
        removeURLSchemes = try c.decodeIfPresent(Bool.self, forKey: .removeURLSchemes) ?? false
        liquidGlassCompat = try c.decodeIfPresent(Bool.self, forKey: .liquidGlassCompat) ?? false
        forceEnableLiquidGlass = try c.decodeIfPresent(Bool.self, forKey: .forceEnableLiquidGlass) ?? false
        updateLocalizedDisplayNames = try c.decodeIfPresent(Bool.self, forKey: .updateLocalizedDisplayNames) ?? true
        appearanceOverride = try c.decodeIfPresent(AppAppearanceOverride.self, forKey: .appearanceOverride) ?? .automatic
        adHocSign = try c.decodeIfPresent(Bool.self, forKey: .adHocSign) ?? false
        signingMode = try c.decodeIfPresent(SigningExecutionMode.self, forKey: .signingMode) ?? (adHocSign ? .adHoc : .certificate)
        ppqProtection = try c.decodeIfPresent(Bool.self, forKey: .ppqProtection) ?? false
        ppqSuffix = try c.decodeIfPresent(String.self, forKey: .ppqSuffix) ?? ""
        ppqRandomSuffix = try c.decodeIfPresent(Bool.self, forKey: .ppqRandomSuffix) ?? false
        weakInject = try c.decodeIfPresent(Bool.self, forKey: .weakInject) ?? true
        rewriteSubstratePaths = try c.decodeIfPresent(Bool.self, forKey: .rewriteSubstratePaths) ?? true
        fixupARM64eSlices = try c.decodeIfPresent(Bool.self, forKey: .fixupARM64eSlices) ?? true
        mergeEntitlements = try c.decodeIfPresent(Bool.self, forKey: .mergeEntitlements) ?? false
        injectPath = try c.decodeIfPresent(TweakInjectPath.self, forKey: .injectPath) ?? .executablePath
        injectFolder = try c.decodeIfPresent(TweakInjectFolder.self, forKey: .injectFolder) ?? .frameworks
        injectIntoExtensions = try c.decodeIfPresent(Bool.self, forKey: .injectIntoExtensions) ?? false
        compressionLevel = try c.decodeIfPresent(ZipCompressionLevel.self, forKey: .compressionLevel) ?? .balanced
        selectedTweakIDs = try c.decodeIfPresent([UUID].self, forKey: .selectedTweakIDs) ?? []
        dylibsToRemove = try c.decodeIfPresent([String].self, forKey: .dylibsToRemove) ?? []
        dylibPathReplacements = try c.decodeIfPresent([String: String].self, forKey: .dylibPathReplacements) ?? [:]
        removedPlugInNames = try c.decodeIfPresent(Set<String>.self, forKey: .removedPlugInNames) ?? []
        customURLSchemes = try c.decodeIfPresent([String].self, forKey: .customURLSchemes) ?? []
        customPlistEntries = try c.decodeIfPresent([PlistCustomEntry].self, forKey: .customPlistEntries) ?? []
        customEntitlementsXML = try c.decodeIfPresent(String.self, forKey: .customEntitlementsXML)
    }

    public var effectiveExecutionMode: SigningExecutionMode {
        if signingMode == .onlyModify { return .onlyModify }
        if adHocSign || signingMode == .adHoc { return .adHoc }
        return .certificate
    }

    public static func fromDefaults(_ defaults: SigningDefaults) -> SigningOptions {
        var opts = SigningOptions()
        opts.enableFileSharing = defaults.forceFileSharingDefault
        opts.removeProvisioningAfterSign = defaults.removeProvisioningDefault
        opts.liquidGlassCompat = defaults.liquidGlassCompatDefault
        opts.enableGameMode = defaults.gameModeDefault
        opts.mergeEntitlements = defaults.mergeEntitlementsDefault
        opts.fixupARM64eSlices = defaults.fixupARM64eDefault
        opts.injectPath = defaults.defaultInjectPath
        opts.injectFolder = defaults.defaultInjectFolder
        opts.injectIntoExtensions = defaults.injectIntoExtensionsDefault
        opts.appearanceOverride = defaults.defaultAppearance
        opts.compressionLevel = defaults.defaultCompression
        opts.ppqProtection = defaults.ppqProtection
        opts.ppqSuffix = defaults.ppqSuffix
        return opts
    }
}

public struct SigningPreset: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var options: SigningOptions
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, options: SigningOptions, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.options = options
        self.createdAt = createdAt
    }
}

public enum DownloadState: String, Codable, Sendable {
    case queued
    case downloading
    case paused
    case completed
    case failed
}

public struct DownloadTaskItem: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let subtitle: String
    public let sourceURL: URL
    public let iconURL: String?
    public var state: DownloadState
    public var bytesReceived: Int64
    public var totalBytes: Int64
    public var bytesPerSecond: Double
    public var errorMessage: String?
    public var autoSignAfterDownload: Bool
    public var destinationURL: URL?

    public var progress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(bytesReceived) / Double(totalBytes)))
    }

    public var formattedSpeed: String {
        guard bytesPerSecond > 0 else { return "0 KB/s" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    public var formattedProgress: String {
        let recv = ByteCountFormatter.string(fromByteCount: bytesReceived, countStyle: .file)
        if totalBytes > 0 {
            let tot = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(recv) / \(tot)"
        }
        return recv
    }
}

public struct ConsoleLogEntry: Identifiable, Codable, Hashable, Sendable {
    public enum Level: String, Codable, Sendable {
        case info
        case success
        case warning
        case error
    }

    public let id: UUID
    public let timestamp: Date
    public let category: String
    public let message: String
    public let level: Level

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: String,
        message: String,
        level: Level = .info
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.message = message
        self.level = level
    }
}
