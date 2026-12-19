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
    public let applicationIdentifier: String
    public let profileType: String
    public let creationDate: Date?
    public let expirationDate: Date
    public let isWildcard: Bool
    public let provisionedDevices: [String]
    public let entitlementsText: String
    public let entitlementsSummary: [String: String]
    public let developerCertificateHashes: [Data]

    public init(
        name: String,
        teamName: String,
        teamID: String,
        appIDName: String,
        applicationIdentifier: String = "",
        profileType: String,
        creationDate: Date?,
        expirationDate: Date,
        isWildcard: Bool,
        provisionedDevices: [String],
        entitlementsText: String,
        entitlementsSummary: [String: String],
        developerCertificateHashes: [Data]
    ) {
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
        self.entitlementsText = entitlementsText
        self.entitlementsSummary = entitlementsSummary
        self.developerCertificateHashes = developerCertificateHashes
    }
}

public struct DiscoveredCertPack: Sendable {
    public let p12URL: URL
    public let provisionURL: URL
    public let discoveredPassword: String
    public let passwordCandidates: [String]
}

public enum CertImportError: LocalizedError, Sendable {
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
            applicationIdentifier: appIdentifier,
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

    public struct PKCS12Metadata: Sendable, Equatable {
        public let subject: String
        public let issuer: String?
        public let notBefore: Date?
        public let notAfter: Date?
        public let leafCertificateDER: Data?

        public var isExpired: Bool {
            guard let notAfter else { return false }
            return notAfter < Date()
        }
    }

    private static func asn1TimeToDate(_ asn1Time: UnsafePointer<ASN1_TIME>?) -> Date? {
        guard let asn1Time else { return nil }
        var tmVal = tm()
        guard ASN1_TIME_to_tm(asn1Time, &tmVal) == 1 else { return nil }
        var comps = DateComponents()
        comps.year = Int(tmVal.tm_year) + 1900
        comps.month = Int(tmVal.tm_mon) + 1
        comps.day = Int(tmVal.tm_mday)
        comps.hour = Int(tmVal.tm_hour)
        comps.minute = Int(tmVal.tm_min)
        comps.second = Int(tmVal.tm_sec)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return cal.date(from: comps)
    }

    private static func extractX509CommonOrOrg(_ name: OpaquePointer?) -> String? {
        guard let name else { return nil }
        var buffer = [CChar](repeating: 0, count: 512)
        if X509_NAME_get_text_by_NID(name, NID_commonName, &buffer, Int32(buffer.count)) > 0 {
            let cn = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cn.isEmpty { return cn }
        }
        buffer = [CChar](repeating: 0, count: 512)
        if X509_NAME_get_text_by_NID(name, NID_organizationName, &buffer, Int32(buffer.count)) > 0 {
            let org = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
            if !org.isEmpty { return org }
        }
        return nil
    }

    /// Inspects PKCS#12 subject, issuer, validity window, and leaf X.509 DER bytes via OpenSSL 3 (supports PBES2 & legacy).
    public static func inspectPKCS12Metadata(data: Data, password: String) -> PKCS12Metadata? {
        ensureOpenSSLProvidersLoaded()
        guard !data.isEmpty else { return nil }

        return data.withUnsafeBytes { rawBuffer -> PKCS12Metadata? in
            guard let baseAddress = rawBuffer.baseAddress,
                  let bio = BIO_new_mem_buf(baseAddress, Int32(rawBuffer.count)) else {
                return nil
            }
            defer { BIO_free(bio) }

            guard let p12 = d2i_PKCS12_bio(bio, nil) else { return nil }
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

            guard parseOK == 1, pkey != nil, let x509 = cert else { return nil }

            let subject = extractX509CommonOrOrg(X509_get_subject_name(x509)) ?? "Certificate"
            let issuer = extractX509CommonOrOrg(X509_get_issuer_name(x509))
            let notBefore = asn1TimeToDate(X509_get0_notBefore(x509))
            let notAfter = asn1TimeToDate(X509_get0_notAfter(x509))

            var derData: Data? = nil
            let derLen = i2d_X509(x509, nil)
            if derLen > 0 {
                var derBuf = [UInt8](repeating: 0, count: Int(derLen))
                derBuf.withUnsafeMutableBufferPointer { ptr in
                    var outPtr: UnsafeMutablePointer<UInt8>? = ptr.baseAddress
                    _ = i2d_X509(x509, &outPtr)
                }
                derData = Data(derBuf)
            }

            return PKCS12Metadata(
                subject: subject,
                issuer: issuer,
                notBefore: notBefore,
                notAfter: notAfter,
                leafCertificateDER: derData
            )
        }
    }

    /// Checks whether the `.p12` leaf signing certificate is included inside the `.mobileprovision`'s `DeveloperCertificates`.
    public static func verifyCertificateMatchesProvision(
        p12Data: Data,
        password: String,
        provisionProfile: ParsedProvisionProfile
    ) -> Bool {
        guard !provisionProfile.developerCertificateHashes.isEmpty else { return true }
        if let meta = inspectPKCS12Metadata(data: p12Data, password: password),
           let leafDER = meta.leafCertificateDER {
            return provisionProfile.developerCertificateHashes.contains(leafDER)
        }
        return true
    }

    /// Parses raw entitlements dictionary directly from a `.mobileprovision` file (for Entitlements Merging).
    public static func parseEntitlementsDictionary(from provisionData: Data) -> [String: Any]? {
        guard let xmlStart = provisionData.range(of: Data("<?xml".utf8)) ?? provisionData.range(of: Data("<plist".utf8)),
              let xmlEnd = provisionData.range(of: Data("</plist>".utf8), options: [], in: xmlStart.lowerBound..<provisionData.endIndex) else {
            return nil
        }
        let plistData = provisionData[xmlStart.lowerBound..<xmlEnd.upperBound]
        guard let dict = try? PropertyListSerialization.propertyList(from: Data(plistData), options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return dict["Entitlements"] as? [String: Any]
    }

    /// Builds a legacy-compatible PKCS#12 archive from PEM leaf cert + optional PEM CA chain + PEM private key.
    public static func convertPEMToPKCS12(
        certPEM: String,
        caPEM: String? = nil,
        keyPEM: String,
        password: String = "tsign"
    ) -> Data? {
        ensureOpenSSLProvidersLoaded()
        guard let certData = certPEM.data(using: .utf8),
              let keyData = keyPEM.data(using: .utf8),
              !certData.isEmpty, !keyData.isEmpty else { return nil }

        let leafCert: OpaquePointer? = certData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress,
                  let bio = BIO_new_mem_buf(base, Int32(raw.count)) else { return nil }
            defer { BIO_free(bio) }
            return PEM_read_bio_X509(bio, nil, nil, nil)
        }
        guard let leafCert else { return nil }
        defer { X509_free(leafCert) }

        let pkey: OpaquePointer? = keyData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress,
                  let bio = BIO_new_mem_buf(base, Int32(raw.count)) else { return nil }
            defer { BIO_free(bio) }
            return PEM_read_bio_PrivateKey(bio, nil, nil, nil)
        }
        guard let pkey else { return nil }
        defer { EVP_PKEY_free(pkey) }

        guard X509_check_private_key(leafCert, pkey) == 1 else { return nil }

        // Parse optional intermediate CA certificate chain (may contain multiple PEM certificates)
        // so iOS NWProtocolTLS / installd receives the complete trust chain during TLS handshake.
        var caStack: OpaquePointer? = nil
        if let caPEM, !caPEM.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let caData = caPEM.data(using: .utf8) {
            let stack = OPENSSL_sk_new_null()
            if let stack {
                caData.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress,
                          let bio = BIO_new_mem_buf(base, Int32(raw.count)) else { return }
                    defer { BIO_free(bio) }
                    while let caCert = PEM_read_bio_X509(bio, nil, nil, nil) {
                        OPENSSL_sk_push(stack, UnsafeRawPointer(caCert))
                    }
                }
                if OPENSSL_sk_num(stack) > 0 {
                    caStack = stack
                } else {
                    OPENSSL_sk_free(stack)
                }
            }
        }
        defer {
            if let caStack {
                let count = OPENSSL_sk_num(caStack)
                for i in 0..<count {
                    if let rawPtr = OPENSSL_sk_value(caStack, i) {
                        X509_free(OpaquePointer(rawPtr))
                    }
                }
                OPENSSL_sk_free(caStack)
            }
        }

        // Use Security-compatible PBE (3DES / RC2) so iOS SecPKCS12Import always loads the identity.
        let p12: OpaquePointer? = password.withCString { cPass in
            "tsign-ota".withCString { cName in
                PKCS12_create(
                    cPass,
                    cName,
                    pkey,
                    leafCert,
                    caStack,
                    NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                    NID_pbe_WithSHA1And40BitRC2_CBC,
                    2048,
                    1,
                    0
                )
            }
        }
        guard let p12 else { return nil }
        defer { PKCS12_free(p12) }

        guard let outBio = BIO_new(BIO_s_mem()) else { return nil }
        defer { BIO_free(outBio) }
        guard i2d_PKCS12_bio(outBio, p12) == 1 else { return nil }

        let pending = BIO_ctrl(outBio, BIO_CTRL_PENDING, 0, nil)
        guard pending > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(pending))
        let readCount = BIO_read(outBio, &bytes, Int32(pending))
        guard readCount > 0 else { return nil }
        return Data(bytes.prefix(Int(readCount)))
    }

    private static func validateP12WithOpenSSL(data: Data, password: String) -> (subject: String?, parsed: Bool) {
        guard let meta = inspectPKCS12Metadata(data: data, password: password) else {
            return (nil, false)
        }
        return (meta.subject, true)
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

        var enumeratedURLs: [URL] = []
        for case let url as URL in enumerator {
            enumeratedURLs.append(url)
        }
        enumeratedURLs.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        var p12URL: URL?
        var provURL: URL?
        var textFiles: [URL] = []

        for url in enumeratedURLs {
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

    private struct PreparedCertificateImport: Sendable {
        let record: CertificateRecord
        let matchesProvision: Bool
    }

    nonisolated private static func extractCertificatePackToStaging(
        from archiveURL: URL,
        fallbackPassword: String?,
        tempDir: URL
    ) throws -> (stagingDir: URL, pack: DiscoveredCertPack) {
        let archive = try Archive(url: archiveURL, accessMode: .read)

        var hasP12 = false
        var hasProvision = false
        var candidateEntries: [(entry: Entry, fileName: String)] = []

        let maxP12Bytes: UInt64 = 8 * 1024 * 1024
        let maxProvisionBytes: UInt64 = 16 * 1024 * 1024
        let maxTextBytes: UInt64 = 256 * 1024

        for entry in archive {
            guard entry.type == .file else { continue }
            let normalizedPath = entry.path.replacingOccurrences(of: "\\", with: "/")
            let components = normalizedPath.split(separator: "/").map(String.init)
            guard let fileName = components.last, !fileName.isEmpty else { continue }
            if components.contains("__MACOSX") || components.contains("..") || fileName.hasPrefix(".") {
                continue
            }
            let ext = (fileName as NSString).pathExtension.lowercased()
            if (ext == "p12" || ext == "pfx"), entry.uncompressedSize <= maxP12Bytes {
                hasP12 = true
                candidateEntries.append((entry, fileName))
            } else if ext == "mobileprovision", entry.uncompressedSize <= maxProvisionBytes {
                hasProvision = true
                candidateEntries.append((entry, fileName))
            } else if ext == "txt", entry.uncompressedSize <= maxTextBytes {
                candidateEntries.append((entry, fileName))
            }
        }

        guard hasP12 && hasProvision else {
            throw CertImportError.missingFilesInZipPack
        }

        let fm = FileManager.default
        let staging = tempDir.appendingPathComponent("certpack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            for (idx, item) in candidateEntries.enumerated() {
                let slotDir = staging.appendingPathComponent(String(format: "%06d", idx), isDirectory: true)
                try fm.createDirectory(at: slotDir, withIntermediateDirectories: true)
                let destURL = slotDir.appendingPathComponent(item.fileName)
                _ = try archive.extract(item.entry, to: destURL)
            }
            let pack = try discoverCertPackFiles(in: staging, fallbackPassword: fallbackPassword)
            return (staging, pack)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    nonisolated private static func prepareCertificate(
        p12Data: Data,
        provData: Data,
        password: String,
        certsDir: URL
    ) throws -> PreparedCertificateImport {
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
        let matchesProvision = verifyCertificateMatchesProvision(
            p12Data: p12Data,
            password: effectivePassword,
            provisionProfile: profile
        )

        let id = UUID()
        let p12Name = "\(id.uuidString).p12"
        let provName = "\(id.uuidString).mobileprovision"
        let p12Dest = certsDir.appendingPathComponent(p12Name)
        let provDest = certsDir.appendingPathComponent(provName)

        try FileManager.default.createDirectory(at: certsDir, withIntermediateDirectories: true)
        do {
            try p12Data.write(to: p12Dest, options: .atomic)
            try provData.write(to: provDest, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: p12Dest)
            try? FileManager.default.removeItem(at: provDest)
            throw error
        }

        let displayName = p12Subject.isEmpty ? profile.name : p12Subject
        let record = CertificateRecord(
            id: id,
            name: displayName,
            teamName: profile.teamName,
            teamID: profile.teamID,
            appIDName: profile.appIDName,
            applicationIdentifier: profile.applicationIdentifier.isEmpty ? nil : profile.applicationIdentifier,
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
            ocspStatus: profile.expirationDate < Date() ? .expired : .unknown,
            matchesProvisionProfile: matchesProvision
        )
        return PreparedCertificateImport(record: record, matchesProvision: matchesProvision)
    }

    nonisolated private static func prepareCertificatePack(
        from archiveURL: URL,
        fallbackPassword: String?,
        tempDir: URL,
        certsDir: URL
    ) throws -> PreparedCertificateImport {
        let fm = FileManager.default
        let extracted = try extractCertificatePackToStaging(
            from: archiveURL,
            fallbackPassword: fallbackPassword,
            tempDir: tempDir
        )
        let staging = extracted.stagingDir
        let pack = extracted.pack
        defer { try? fm.removeItem(at: staging) }

        let p12Data = try Data(contentsOf: pack.p12URL)
        let provData = try Data(contentsOf: pack.provisionURL)

        var candidates: [String] = []
        for candidate in pack.passwordCandidates + [fallbackPassword ?? "", "", "1", "123456", "applep12.com", "applep12"] {
            if !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }

        var lastError: Error?
        for pwd in candidates {
            do {
                return try prepareCertificate(
                    p12Data: p12Data,
                    provData: provData,
                    password: pwd,
                    certsDir: certsDir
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
            let savedP12 = tempDir.appendingPathComponent("pack-\(pendingID)-\(pack.p12URL.lastPathComponent)")
            let savedProv = tempDir.appendingPathComponent("pack-\(pendingID)-\(pack.provisionURL.lastPathComponent)")
            try? fm.removeItem(at: savedP12)
            try? fm.removeItem(at: savedProv)
            try fm.copyItem(at: pack.p12URL, to: savedP12)
            try fm.copyItem(at: pack.provisionURL, to: savedProv)
            throw CertImportError.passwordRequiredForPack(p12URL: savedP12, provisionURL: savedProv)
        }
        throw lastError ?? CertImportError.missingFilesInZipPack
    }

    @MainActor
    private static func commitPreparedCertificate(
        _ prepared: PreparedCertificateImport,
        into store: WorkspaceStore
    ) -> CertificateRecord {
        let record = prepared.record
        store.certificates.insert(record, at: 0)
        if store.selectedCertificateID == nil {
            store.selectedCertificateID = record.id
        }
        store.saveCertificates()
        store.appendLog(
            "Certs",
            "Đã nhập chứng chỉ: \(record.name) (\(record.teamID) • \(record.profileType))" + (prepared.matchesProvision ? "" : " [Cảnh báo: P12 không khớp .mobileprovision]"),
            level: prepared.matchesProvision ? .success : .warning
        )
        AppUpdateManager.shared.scheduleCertExpiryNotification(for: record, lang: store.language)
        return record
    }

    @MainActor
    public static func extractCertificatePackToStaging(
        from archiveURL: URL,
        fallbackPassword: String? = nil,
        into store: WorkspaceStore
    ) throws -> (stagingDir: URL, pack: DiscoveredCertPack) {
        try extractCertificatePackToStaging(
            from: archiveURL,
            fallbackPassword: fallbackPassword,
            tempDir: store.tempDir
        )
    }

    /// Background-safe async `.zip`/`.ksign`/`.esigncert` certificate pack import (runs ZIP inspection/extraction & OpenSSL P12 validation off-main).
    public static func importCertificatePackAsync(
        from archiveURL: URL,
        fallbackPassword: String? = nil,
        into store: WorkspaceStore
    ) async throws -> CertificateRecord {
        let (tempDir, certsDir) = await MainActor.run { (store.tempDir, store.certsDir) }
        let prepared = try await Task.detached(priority: .userInitiated) {
            try prepareCertificatePack(
                from: archiveURL,
                fallbackPassword: fallbackPassword,
                tempDir: tempDir,
                certsDir: certsDir
            )
        }.value
        return await MainActor.run {
            commitPreparedCertificate(prepared, into: store)
        }
    }

    @MainActor
    public static func importCertificatePack(
        from archiveURL: URL,
        fallbackPassword: String? = nil,
        into store: WorkspaceStore
    ) throws -> CertificateRecord {
        let prepared = try prepareCertificatePack(
            from: archiveURL,
            fallbackPassword: fallbackPassword,
            tempDir: store.tempDir,
            certsDir: store.certsDir
        )
        return commitPreparedCertificate(prepared, into: store)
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
        let prepared = try prepareCertificate(
            p12Data: p12Data,
            provData: provData,
            password: password,
            certsDir: store.certsDir
        )
        return commitPreparedCertificate(prepared, into: store)
    }

    /// Exports a certificate record back into a portable `.zip` pack (`.p12` + `.mobileprovision` + `password.txt`).
    @MainActor
    public static func exportCertificatePackZip(for cert: CertificateRecord, store: WorkspaceStore) throws -> URL {
        let fm = FileManager.default
        let safeName = cert.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let folderName = safeName.isEmpty ? "TSign-Cert" : safeName
        let stage = store.tempDir.appendingPathComponent("export-cert-\(UUID().uuidString)", isDirectory: true)
        let packFolder = stage.appendingPathComponent(folderName, isDirectory: true)
        try fm.createDirectory(at: packFolder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }

        try fm.copyItem(at: store.p12URL(for: cert), to: packFolder.appendingPathComponent("\(folderName).p12"))
        try fm.copyItem(at: store.provisionURL(for: cert), to: packFolder.appendingPathComponent("\(folderName).mobileprovision"))
        try "Password: \(cert.password)\n".write(
            to: packFolder.appendingPathComponent("password.txt"),
            atomically: true,
            encoding: .utf8
        )

        let outZip = store.backupsDir.appendingPathComponent("\(folderName)-CertPack.zip")
        try? fm.removeItem(at: outZip)
        try fm.zipItem(at: packFolder, to: outZip, shouldKeepParent: true)
        return outZip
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

    static func _createTestPEMChainForTesting(leafCN: String, caCN: String) -> (certPEM: String, caPEM: String, keyPEM: String)? {
        ensureOpenSSLProvidersLoaded()
        func makeKey() -> OpaquePointer? {
            guard let ctx = EVP_PKEY_CTX_new_id(EVP_PKEY_RSA, nil) else { return nil }
            defer { EVP_PKEY_CTX_free(ctx) }
            guard EVP_PKEY_keygen_init(ctx) > 0 else { return nil }
            var key: OpaquePointer?
            guard EVP_PKEY_keygen(ctx, &key) > 0 else { return nil }
            return key
        }
        func bioToString(_ bio: OpaquePointer) -> String? {
            let pending = BIO_ctrl(bio, BIO_CTRL_PENDING, 0, nil)
            guard pending > 0 else { return nil }
            var buf = [UInt8](repeating: 0, count: Int(pending))
            let n = BIO_read(bio, &buf, Int32(pending))
            guard n > 0 else { return nil }
            return String(bytes: buf.prefix(Int(n)), encoding: .utf8)
        }
        func setCN(_ x509: OpaquePointer, _ cn: String) {
            if let name = X509_get_subject_name(x509) {
                cn.withCString { cName in
                    _ = cName.withMemoryRebound(to: UInt8.self, capacity: cn.utf8.count) { ptr in
                        X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_UTF8, ptr, -1, -1, 0)
                    }
                }
            }
        }

        guard let caKey = makeKey(), let leafKey = makeKey(),
              let caCert = X509_new(), let leafCert = X509_new() else { return nil }
        defer {
            EVP_PKEY_free(caKey); EVP_PKEY_free(leafKey)
            X509_free(caCert); X509_free(leafCert)
        }

        X509_set_version(caCert, 2)
        ASN1_INTEGER_set(X509_get_serialNumber(caCert), 1)
        X509_gmtime_adj(X509_getm_notBefore(caCert), 0)
        X509_gmtime_adj(X509_getm_notAfter(caCert), 86400 * 365)
        X509_set_pubkey(caCert, caKey)
        setCN(caCert, caCN)
        X509_set_issuer_name(caCert, X509_get_subject_name(caCert))
        guard X509_sign(caCert, caKey, EVP_sha256()) > 0 else { return nil }

        X509_set_version(leafCert, 2)
        ASN1_INTEGER_set(X509_get_serialNumber(leafCert), 2)
        X509_gmtime_adj(X509_getm_notBefore(leafCert), 0)
        X509_gmtime_adj(X509_getm_notAfter(leafCert), 86400 * 365)
        X509_set_pubkey(leafCert, leafKey)
        setCN(leafCert, leafCN)
        X509_set_issuer_name(leafCert, X509_get_subject_name(caCert))
        guard X509_sign(leafCert, caKey, EVP_sha256()) > 0 else { return nil }

        guard let bLeaf = BIO_new(BIO_s_mem()), let bCA = BIO_new(BIO_s_mem()), let bKey = BIO_new(BIO_s_mem()) else { return nil }
        defer { BIO_free(bLeaf); BIO_free(bCA); BIO_free(bKey) }
        guard PEM_write_bio_X509(bLeaf, leafCert) == 1,
              PEM_write_bio_X509(bCA, caCert) == 1,
              PEM_write_bio_PrivateKey(bKey, leafKey, nil, nil, 0, nil, nil) == 1,
              let certPEM = bioToString(bLeaf),
              let caPEM = bioToString(bCA),
              let keyPEM = bioToString(bKey) else { return nil }
        return (certPEM, caPEM, keyPEM)
    }
    #endif
}
