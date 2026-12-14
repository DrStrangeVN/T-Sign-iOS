// language: Swift, file: AppModels.swift, target: iOS 17+ / Swift 5.9

import Foundation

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
        lastError: String? = nil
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

    public var latestVersion: StoreAppVersion? {
        versions.first
    }

    public var primaryDownloadURL: String? {
        latestVersion?.downloadURL
    }

    public var formattedSize: String {
        guard let bytes = latestVersion?.size, bytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

public struct StoreNewsItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String { identifier }
    public let identifier: String
    public let title: String
    public let caption: String?
    public let date: String?
    public let imageURL: String?
    public let url: String?
    public let appID: String?
    public let sourceName: String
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
    public var creationDate: Date?
    public var expirationDate: Date
    public var isWildcard: Bool
    public var provisionedDevices: [String]
    public var p12FileName: String
    public var provisionFileName: String
    public var password: String
    public var entitlementsText: String
    public var ocspStatus: OCSPStatus
    public var lastCheckedAt: Date?
    public var lastCheckMessage: String?

    public init(
        id: UUID = UUID(),
        name: String,
        teamName: String,
        teamID: String,
        appIDName: String,
        creationDate: Date? = nil,
        expirationDate: Date,
        isWildcard: Bool,
        provisionedDevices: [String] = [],
        p12FileName: String,
        provisionFileName: String,
        password: String,
        entitlementsText: String = "",
        ocspStatus: OCSPStatus = .unknown,
        lastCheckedAt: Date? = nil,
        lastCheckMessage: String? = nil
    ) {
        self.id = id
        self.name = name
        self.teamName = teamName
        self.teamID = teamID
        self.appIDName = appIDName
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.isWildcard = isWildcard
        self.provisionedDevices = provisionedDevices
        self.p12FileName = p12FileName
        self.provisionFileName = provisionFileName
        self.password = password
        self.entitlementsText = entitlementsText
        self.ocspStatus = ocspStatus
        self.lastCheckedAt = lastCheckedAt
        self.lastCheckMessage = lastCheckMessage
    }

    public var daysRemaining: Int {
        Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day ?? 0
    }

    public var isExpired: Bool {
        expirationDate < Date()
    }
}

// MARK: - Tweaks, Signing Options, Presets, Downloads & Logs

public enum TweakKind: String, Codable, Sendable {
    case dylib
    case framework
    case deb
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
    public var enableFileSharing: Bool = true
    public var enableiPadSupport: Bool = false
    public var forceFullscreen: Bool = false
    public var removeSupportedDevices: Bool = true
    public var removeWatchApp: Bool = true
    public var removePlugIns: Bool = false
    public var removeProvisioningAfterSign: Bool = false
    public var disableMinFrameDuration: Bool = false
    public var adHocSign: Bool = false
    public var ppqRandomSuffix: Bool = false
    public var weakInject: Bool = true
    public var rewriteSubstratePaths: Bool = true
    public var selectedTweakIDs: [UUID] = []
    public var dylibsToRemove: [String] = []

    public init() {}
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
