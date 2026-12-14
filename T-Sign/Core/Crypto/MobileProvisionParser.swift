// language: Swift, file: MobileProvisionParser.swift, target: iOS 17+ / Swift 5.9

import Foundation
import Security

public struct ParsedProvisionProfile: Sendable {
    public let name: String
    public let teamName: String
    public let teamID: String
    public let appIDName: String
    public let creationDate: Date?
    public let expirationDate: Date
    public let isWildcard: Bool
    public let provisionedDevices: [String]
    public let entitlementsText: String
    public let developerCertificateHashes: [Data]
}

public enum CertImportError: LocalizedError {
    case invalidProvisioningProfile
    case invalidP12PasswordOrFormat(OSStatus)
    case p12MissingIdentity

    public var errorDescription: String? {
        switch self {
        case .invalidProvisioningProfile:
            return "File .mobileprovision không hợp lệ hoặc không chứa plist."
        case .invalidP12PasswordOrFormat(let status):
            return "Không thể mở file .p12 (sai mật khẩu hoặc định dạng không hỗ trợ, mã \(status))."
        case .p12MissingIdentity:
            return "File .p12 không chứa chứng chỉ ký hợp lệ."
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
            creationDate: creationDate,
            expirationDate: expirationDate,
            isWildcard: isWildcard,
            provisionedDevices: devices,
            entitlementsText: entitlementsText,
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
            creationDate: profile.creationDate,
            expirationDate: profile.expirationDate,
            isWildcard: profile.isWildcard,
            provisionedDevices: profile.provisionedDevices,
            p12FileName: p12Name,
            provisionFileName: provName,
            password: password,
            entitlementsText: profile.entitlementsText,
            ocspStatus: profile.expirationDate < Date() ? .expired : .unknown
        )

        store.certificates.insert(record, at: 0)
        if store.selectedCertificateID == nil {
            store.selectedCertificateID = record.id
        }
        store.saveCertificates()
        store.appendLog("Certs", "Đã nhập chứng chỉ: \(displayName) (\(profile.teamID))", level: .success)
        return record
    }
}
