// language: Swift, file: MobileProvisionParser.swift, target: iOS 17+ / Swift 5.9

import Foundation
import Security
import ZIPFoundation
import OpenSSL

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
    public let passwordCandidates: [String]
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
    private final class OpenSSLProviderHolder {
        static let shared = OpenSSLProviderHolder()
        private let defaultProvider: OpaquePointer?
        private let legacyProvider: OpaquePointer?

        private init() {
            defaultProvider = OSSL_PROVIDER_load(nil, "default")
            legacyProvider = OSSL_PROVIDER_load(nil, "legacy")
        }
    }

    /// Loads both OpenSSL 3 `default` (PBES2/AES-256/SHA-256) and `legacy` (RC2/3DES) providers once.
    public static func ensureOpenSSLProvidersLoaded() {
        _ = OpenSSLProviderHolder.shared
    }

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

    private static func validateP12WithOpenSSL(data: Data, password: String) -> (subject: String?, parsed: Bool) {
        ensureOpenSSLProvidersLoaded()
        guard !data.isEmpty else { return (nil, false) }

        return data.withUnsafeBytes { rawBuffer -> (String?, Bool) in
            guard let baseAddress = rawBuffer.baseAddress,
                  let bio = BIO_new_mem_buf(baseAddress, Int32(rawBuffer.count)) else {
                return (nil, false)
            }
            defer { BIO_free(bio) }

            guard let p12 = d2i_PKCS12_bio(bio, nil) else {
                return (nil, false)
            }
            defer { PKCS12_free(p12) }

            var pkey: OpaquePointer?
            var cert: OpaquePointer?
            let parseOK = password.withCString { cPassword in
                PKCS12_parse(p12, cPassword, &pkey, &cert, nil)
            }
            defer {
                if let pkey { EVP_PKEY_free(pkey) }
                if let cert { X509_free(cert) }
            }

            guard parseOK == 1, pkey != nil, let x509 = cert else {
                return (nil, false)
            }

            if let subjectName = X509_get_subject_name(x509) {
                var buffer = [CChar](repeating: 0, count: 512)
                if X509_NAME_get_text_by_NID(subjectName, NID_commonName, &buffer, Int32(buffer.count)) > 0 {
                    let cn = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cn.isEmpty { return (cn, true) }
                }
                buffer = [CChar](repeating: 0, count: 512)
                if X509_NAME_get_text_by_NID(subjectName, NID_organizationName, &buffer, Int32(buffer.count)) > 0 {
                    let org = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !org.isEmpty { return (org, true) }
                }
            }
            return ("Certificate", true)
        }
    }

    public static func validateP12(data: Data, password: String) throws -> String {
        let openSSLResult = validateP12WithOpenSSL(data: data, password: password)
        if openSSLResult.parsed {
            return openSSLResult.subject ?? "Certificate"
        }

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

    /// Extracts likely password candidates from a password text file (handles `Password: 1`, `pw = "123"`, or plain values).
    public static func extractPasswordCandidates(from rawText: String) -> [String] {
        var result: [String] = []
        let quoteSet = CharacterSet(charactersIn: "\"'` ")
        let lines = rawText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for line in lines {
            if let sepIdx = line.firstIndex(where: { $0 == ":" || $0 == "：" || $0 == "=" }) {
                let afterSep = String(line[line.index(after: sepIdx)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: quoteSet)
                if !afterSep.isEmpty && !result.contains(afterSep) {
                    result.append(afterSep)
                }
            }
            let unquoted = line.trimmingCharacters(in: quoteSet)
            if !unquoted.isEmpty && !result.contains(unquoted) {
                result.append(unquoted)
            }
            if !result.contains(line) {
                result.append(line)
            }
        }
        return result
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

        let priorityNames = ["password.txt", "pass.txt", "pw.txt", "cert_password.txt", "mật khẩu.txt"]
        let sortedTextFiles = textFiles.sorted { a, b in
            let aIdx = priorityNames.firstIndex(of: a.lastPathComponent.lowercased()) ?? Int.max
            let bIdx = priorityNames.firstIndex(of: b.lastPathComponent.lowercased()) ?? Int.max
            return aIdx < bIdx
        }

        var candidates: [String] = []
        for passFile in sortedTextFiles {
            if let rawText = try? String(contentsOf: passFile, encoding: .utf8) {
                for pwd in extractPasswordCandidates(from: rawText) where !candidates.contains(pwd) {
                    candidates.append(pwd)
                }
            }
        }
        if let fallbackPassword, !fallbackPassword.isEmpty, !candidates.contains(fallbackPassword) {
            candidates.append(fallbackPassword)
        }

        let discoveredPassword = candidates.first ?? (fallbackPassword ?? "")
        return DiscoveredCertPack(
            p12URL: foundP12,
            provisionURL: foundProv,
            discoveredPassword: discoveredPassword,
            passwordCandidates: candidates
        )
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
        for candidate in pack.passwordCandidates + [fallbackPassword ?? "", "", "1", "123456", "applep12.com", "applep12"] {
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

        var effectivePassword = password
        let p12Subject: String
        do {
            p12Subject = try validateP12(data: p12Data, password: password)
        } catch let certErr as CertImportError {
            if case .invalidP12PasswordOrFormat = certErr {
                let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != password {
                    p12Subject = try validateP12(data: p12Data, password: trimmed)
                    effectivePassword = trimmed
                } else {
                    throw certErr
                }
            } else {
                throw certErr
            }
        }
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
            password: effectivePassword,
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

    #if DEBUG
    static func _createPBES2PKCS12ForTesting(commonName: String, password: String) -> Data? {
        ensureOpenSSLProvidersLoaded()
        guard let ctx = EVP_PKEY_CTX_new_id(EVP_PKEY_RSA, nil) else { return nil }
        defer { EVP_PKEY_CTX_free(ctx) }
        guard EVP_PKEY_keygen_init(ctx) > 0 else { return nil }
        var pkeyOpt: OpaquePointer?
        guard EVP_PKEY_keygen(ctx, &pkeyOpt) > 0, let pkey = pkeyOpt else { return nil }
        defer { EVP_PKEY_free(pkey) }

        guard let x509 = X509_new() else { return nil }
        defer { X509_free(x509) }

        X509_set_version(x509, 2)
        ASN1_INTEGER_set(X509_get_serialNumber(x509), 1)
        X509_gmtime_adj(X509_getm_notBefore(x509), 0)
        X509_gmtime_adj(X509_getm_notAfter(x509), 60 * 60 * 24 * 365)
        X509_set_pubkey(x509, pkey)

        if let name = X509_get_subject_name(x509) {
            commonName.withCString { cName in
                _ = cName.withMemoryRebound(to: UInt8.self, capacity: commonName.utf8.count) { uPtr in
                    X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_UTF8, uPtr, -1, -1, 0)
                }
            }
            X509_set_issuer_name(x509, name)
        }

        guard X509_sign(x509, pkey, EVP_sha256()) > 0 else { return nil }

        let p12: OpaquePointer? = password.withCString { cPass in
            commonName.withCString { cFriendly in
                PKCS12_create(
                    cPass,
                    cFriendly,
                    pkey,
                    x509,
                    nil,
                    NID_aes_256_cbc,
                    NID_aes_256_cbc,
                    2048,
                    1,
                    0
                )
            }
        }
        guard let p12 else { return nil }
        defer { PKCS12_free(p12) }

        _ = password.withCString { cPass in
            PKCS12_set_mac(p12, cPass, -1, nil, 0, 2048, EVP_sha256())
        }

        guard let bio = BIO_new(BIO_s_mem()) else { return nil }
        defer { BIO_free(bio) }
        guard i2d_PKCS12_bio(bio, p12) == 1 else { return nil }

        let pending = BIO_ctrl(bio, BIO_CTRL_PENDING, 0, nil)
        guard pending > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(pending))
        let readCount = BIO_read(bio, &buffer, Int32(pending))
        guard readCount > 0 else { return nil }
        return Data(buffer.prefix(Int(readCount)))
    }
    #endif
}
