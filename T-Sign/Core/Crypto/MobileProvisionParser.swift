// language: Swift, file: MobileProvisionParser.swift, target: iOS 17+ / Swift 5.9

import Foundation
import Security
import ZIPFoundation

public struct ParsedProvisionProfile: Sendable {
    public let name: String
    public let teamName: String
    public let teamID: String
    public let appIDName: String
    public let profileType: String
    public let creationDate: Date?
    public let expirationDate: Date
    public let isWildcard: Bool
    public let provisionedDevices: [String]
    public let entitlementsText: String
    public let entitlementsSummary: [String: String]
    public let developerCertificateHashes: [Data]
}

public struct DiscoveredCertPack: Sendable {
    public let p12URL: URL
    public let provisionURL: URL
    public let discoveredPassword: String
}

public enum CertImportError: LocalizedError {
    case invalidProvisioningProfile
    case invalidP12PasswordOrFormat(OSStatus)
    case p12MissingIdentity
    case missingFilesInZipPack
    case passwordRequiredForPack(p12URL: URL, provisionURL: URL)

    public var errorDescription: String? {
        switch self {
        case .invalidProvisioningProfile:
            return "File .mobileprovision không hợp lệ hoặc không chứa plist."
        case .invalidP12PasswordOrFormat(let status):
            return "Không thể mở file .p12 (sai mật khẩu hoặc định dạng không hỗ trợ, mã \(status))."
        case .p12MissingIdentity:
            return "File .p12 không chứa chứng chỉ ký hợp lệ."
        case .missingFilesInZipPack:
            return "Gói nén .zip/.ksign phải chứa cả tệp .p12 và .mobileprovision."
        case .passwordRequiredForPack:
            return "Gói chứng chỉ .zip cần nhập mật khẩu để mở khóa file .p12."
        }
    }
}

public enum MobileProvisionParser {
    /// Extracts embedded XML plist from a CMS/DER `.mobileprovision` file.
    public static func parse(data: Data) throws -> ParsedProvisionProfile {
        guard let xmlStart = data.range(of: Data("<?xml".utf8)) ?? data.range(of: Data("<plist".utf8)),
              let xmlEnd = data.range(of: Data("</plist>".utf8), options: [], in: xmlStart.lowerBound..<data.endIndex) else {
            throw CertImportError.invalidProvisioningProfile
        }

        let plistData = data[xmlStart.lowerBound..<xmlEnd.upperBound]
        guard let dict = try PropertyListSerialization.propertyList(from: Data(plistData), options: [], format: nil) as? [String: Any] else {
            throw CertImportError.invalidProvisioningProfile
        }

        let name = (dict["Name"] as? String) ?? "Unknown Profile"
        let teamName = (dict["TeamName"] as? String) ?? "Unknown Team"
        let teamIDs = (dict["TeamIdentifier"] as? [String]) ?? []
        let teamID = teamIDs.first ?? ""
        let appIDName = (dict["AppIDName"] as? String) ?? "*"
        let creationDate = dict["CreationDate"] as? Date
        let expirationDate = (dict["ExpirationDate"] as? Date) ?? Date()
        let devices = (dict["ProvisionedDevices"] as? [String]) ?? []
        let entitlements = (dict["Entitlements"] as? [String: Any]) ?? [:]
        let appIdentifier = (entitlements["application-identifier"] as? String) ?? ""
        let isWildcard = appIdentifier.hasSuffix(".*") || appIDName.contains("*")
        let devCerts = (dict["DeveloperCertificates"] as? [Data]) ?? []

        let profileType: String
        if (dict["ProvisionsAllDevices"] as? Bool) == true {
            profileType = "Enterprise"
        } else if (entitlements["get-task-allow"] as? Bool) == true {
            profileType = "Development"
        } else if !devices.isEmpty {
            profileType = "Ad-Hoc"
        } else {
            profileType = "Distribution"
        }

        var summary: [String: String] = [:]
        for (k, v) in entitlements {
            if let s = v as? String {
                summary[k] = s
            } else if let b = v as? Bool {
                summary[k] = b ? "true" : "false"
            } else if let arr = v as? [Any] {
                summary[k] = arr.map { "\($0)" }.joined(separator: ", ")
            } else {
                summary[k] = "\(v)"
            }
        }

        var entitlementsText = ""
        if let entData = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0),
           let entStr = String(data: entData, encoding: .utf8) {
            entitlementsText = entStr
        }

        return ParsedProvisionProfile(
            name: name,
            teamName: teamName,
            teamID: teamID,
            appIDName: appIDName,
            profileType: profileType,
            creationDate: creationDate,
            expirationDate: expirationDate,
            isWildcard: isWildcard,
            provisionedDevices: devices,
            entitlementsText: entitlementsText,
            entitlementsSummary: summary,
            developerCertificateHashes: devCerts
        )
    }

    public static func validateP12(data: Data, password: String) throws -> String {
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: password] as CFDictionary
        let status = SecPKCS12Import(data as CFData, options, &items)
        guard status == errSecSuccess else {
            throw CertImportError.invalidP12PasswordOrFormat(status)
        }
        guard let array = items as? [[String: Any]], let first = array.first else {
            throw CertImportError.p12MissingIdentity
        }
        if let identityRef = first[kSecImportItemIdentity as String] {
            let identity = identityRef as! SecIdentity
            var certRef: SecCertificate?
            SecIdentityCopyCertificate(identity, &certRef)
            if let cert = certRef, let summary = SecCertificateCopySubjectSummary(cert) as String? {
                return summary
            }
        }
        return "Certificate"
    }

    /// Scans an extracted folder for `.p12`/`.pfx`, `.mobileprovision`, and password text file.
    public static func discoverCertPackFiles(in folderURL: URL, fallbackPassword: String? = nil) throws -> DiscoveredCertPack {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: folderURL, includingPropertiesForKeys: nil) else {
            throw CertImportError.missingFilesInZipPack
        }

        var p12URL: URL?
        var provURL: URL?
        var textFiles: [URL] = []

        for case let url as URL in enumerator {
            let pathComponents = url.pathComponents
            if pathComponents.contains("__MACOSX") || url.lastPathComponent.hasPrefix(".") {
                continue
            }
            let ext = url.pathExtension.lowercased()
            if (ext == "p12" || ext == "pfx") && p12URL == nil {
                p12URL = url
            } else if ext == "mobileprovision" && provURL == nil {
                provURL = url
            } else if ext == "txt" {
                textFiles.append(url)
            }
        }

        guard let foundP12 = p12URL, let foundProv = provURL else {
            throw CertImportError.missingFilesInZipPack
        }

        var discoveredPassword = fallbackPassword ?? ""
        let priorityNames = ["password.txt", "pass.txt", "pw.txt", "cert_password.txt", "mật khẩu.txt"]
        let sortedTextFiles = textFiles.sorted { a, b in
            let aIdx = priorityNames.firstIndex(of: a.lastPathComponent.lowercased()) ?? Int.max
            let bIdx = priorityNames.firstIndex(of: b.lastPathComponent.lowercased()) ?? Int.max
            return aIdx < bIdx
        }

        if let passFile = sortedTextFiles.first,
           let rawText = try? String(contentsOf: passFile, encoding: .utf8) {
            let cleaned = rawText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty })
            if let cleaned {
                discoveredPassword = cleaned
            }
        }

        return DiscoveredCertPack(p12URL: foundP12, provisionURL: foundProv, discoveredPassword: discoveredPassword)
    }

    @MainActor
    public static func extractCertificatePackToStaging(
        from archiveURL: URL,
        fallbackPassword: String? = nil,
        into store: WorkspaceStore
    ) throws -> (stagingDir: URL, pack: DiscoveredCertPack) {
        let fm = FileManager.default
        let staging = store.tempDir.appendingPathComponent("certpack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fm.unzipItem(at: archiveURL, to: staging)
        let pack = try discoverCertPackFiles(in: staging, fallbackPassword: fallbackPassword)
        return (staging, pack)
    }

    @MainActor
    public static func importCertificatePack(
        from archiveURL: URL,
        fallbackPassword: String? = nil,
        into store: WorkspaceStore
    ) throws -> CertificateRecord {
        let fm = FileManager.default
        let extracted = try extractCertificatePackToStaging(from: archiveURL, fallbackPassword: fallbackPassword, into: store)
        let staging = extracted.stagingDir
        let pack = extracted.pack
        defer { try? fm.removeItem(at: staging) }

        var candidates: [String] = []
        for candidate in [pack.discoveredPassword, fallbackPassword ?? "", "", "1", "123456", "applep12.com", "applep12"] {
            if !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }

        var lastError: Error?
        for pwd in candidates {
            do {
                return try importCertificate(
                    p12URL: pack.p12URL,
                    provisionURL: pack.provisionURL,
                    password: pwd,
                    into: store
                )
            } catch let certErr as CertImportError {
                lastError = certErr
                if case .invalidP12PasswordOrFormat = certErr {
                    continue
                }
                throw certErr
            }
        }

        if let certErr = lastError as? CertImportError, case .invalidP12PasswordOrFormat = certErr {
            let pendingID = UUID().uuidString
            let savedP12 = store.tempDir.appendingPathComponent("pack-\(pendingID)-\(pack.p12URL.lastPathComponent)")
            let savedProv = store.tempDir.appendingPathComponent("pack-\(pendingID)-\(pack.provisionURL.lastPathComponent)")
            try? fm.removeItem(at: savedP12)
            try? fm.removeItem(at: savedProv)
            try fm.copyItem(at: pack.p12URL, to: savedP12)
            try fm.copyItem(at: pack.provisionURL, to: savedProv)
            throw CertImportError.passwordRequiredForPack(p12URL: savedP12, provisionURL: savedProv)
        }
        throw lastError ?? CertImportError.missingFilesInZipPack
    }

    @MainActor
    public static func importCertificate(
        p12URL: URL,
        provisionURL: URL,
        password: String,
        into store: WorkspaceStore
    ) throws -> CertificateRecord {
        let p12Data = try Data(contentsOf: p12URL)
        let provData = try Data(contentsOf: provisionURL)

        let p12Subject = try validateP12(data: p12Data, password: password)
        let profile = try parse(data: provData)

        let id = UUID()
        let p12Name = "\(id.uuidString).p12"
        let provName = "\(id.uuidString).mobileprovision"

        try p12Data.write(to: store.certsDir.appendingPathComponent(p12Name), options: .atomic)
        try provData.write(to: store.certsDir.appendingPathComponent(provName), options: .atomic)

        let displayName = p12Subject.isEmpty ? profile.name : p12Subject
        let record = CertificateRecord(
            id: id,
            name: displayName,
            teamName: profile.teamName,
            teamID: profile.teamID,
            appIDName: profile.appIDName,
            profileType: profile.profileType,
            creationDate: profile.creationDate,
            expirationDate: profile.expirationDate,
            isWildcard: profile.isWildcard,
            provisionedDevices: profile.provisionedDevices,
            p12FileName: p12Name,
            provisionFileName: provName,
            password: password,
            entitlementsText: profile.entitlementsText,
            entitlementsSummary: profile.entitlementsSummary,
            ocspStatus: profile.expirationDate < Date() ? .expired : .unknown
        )

        store.certificates.insert(record, at: 0)
        if store.selectedCertificateID == nil {
            store.selectedCertificateID = record.id
        }
        store.saveCertificates()
        store.appendLog("Certs", "Đã nhập chứng chỉ: \(displayName) (\(profile.teamID) • \(profile.profileType))", level: .success)
        AppUpdateManager.shared.scheduleCertExpiryNotification(for: record, lang: store.language)
        return record
    }
}
