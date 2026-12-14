// language: Swift, file: TSignEngine.swift, target: iOS 17+ / Swift 5.9

import Foundation
import ZIPFoundation
import Zsign

public enum TSignError: LocalizedError {
    case missingCertificate
    case zsignFailed(String)
    case missingExecutable

    public var errorDescription: String? {
        switch self {
        case .missingCertificate:
            return "Chưa chọn chứng chỉ (.p12 + .mobileprovision) và không bật Ad-Hoc."
        case .zsignFailed(let msg):
            return "Zsign ký thất bại: \(msg)"
        case .missingExecutable:
            return "Không tìm thấy file thực thi chính trong bundle .app."
        }
    }
}

@MainActor
public final class TSignEngine: ObservableObject {
    public static let shared = TSignEngine()

    @Published public var isSigning: Bool = false
    @Published public var statusText: String = ""
    @Published public var progress: Double = 0

    public func signIPA(
        item: LocalIPAItem,
        certificate: CertificateRecord?,
        options: SigningOptions,
        store: WorkspaceStore = .shared
    ) async throws -> LocalIPAItem {
        if !options.adHocSign && certificate == nil {
            throw TSignError.missingCertificate
        }

        isSigning = true
        progress = 0.05
        statusText = "Đang giải nén IPA..."
        defer {
            isSigning = false
            progress = 0
            statusText = ""
        }

        let fm = FileManager.default
        let sourceIPA = store.ipaURL(for: item)
        let workDir = store.tempDir.appendingPathComponent("sign-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        try await Task.detached(priority: .userInitiated) {
            try fm.unzipItem(at: sourceIPA, to: workDir)
        }.value

        progress = 0.25
        statusText = "Đang cấu hình Info.plist & Icon..."
        let appDir = try ArchiveAndDebTool.findPayloadApp(in: workDir)
        let patchedMeta = try ArchiveAndDebTool.patchAppBundle(at: appDir, options: options)

        let infoURL = appDir.appendingPathComponent("Info.plist")
        let infoData = try Data(contentsOf: infoURL)
        let plist = (try PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any]) ?? [:]
        guard let execName = plist["CFBundleExecutable"] as? String else {
            throw TSignError.missingExecutable
        }
        let execURL = appDir.appendingPathComponent(execName)

        // Remove requested existing dylibs
        if !options.dylibsToRemove.isEmpty {
            _ = Zsign.removeDylibs(appExecutable: execURL.path, using: options.dylibsToRemove)
        }

        // Apply custom dylib path replacements
        for (oldPath, newPath) in options.dylibPathReplacements where !newPath.isEmpty && oldPath != newPath {
            _ = Zsign.changeDylibPath(appExecutable: execURL.path, for: oldPath, with: newPath)
        }

        // Rewrite CydiaSubstrate paths if requested
        if options.rewriteSubstratePaths {
            let existingDylibs = Zsign.listDylibs(appExecutable: execURL.path)
            for dl in existingDylibs where dl.contains("CydiaSubstrate.framework") && !dl.hasPrefix("@rpath") {
                _ = Zsign.changeDylibPath(
                    appExecutable: execURL.path,
                    for: dl,
                    with: "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
                )
            }
        }

        // Inject selected tweaks (.dylib / .framework / .deb)
        var injectedNames: [String] = []
        if !options.selectedTweakIDs.isEmpty {
            progress = 0.42
            statusText = "Đang nhúng Tweak vào Mach-O..."
            let frameworksDir = appDir.appendingPathComponent("Frameworks", isDirectory: true)
            try fm.createDirectory(at: frameworksDir, withIntermediateDirectories: true)

            let selectedTweaks = store.tweaks.filter { options.selectedTweakIDs.contains($0.id) }
            let debTempDir = workDir.appendingPathComponent("deb-extract", isDirectory: true)

            for tweak in selectedTweaks {
                let tweakSrc = store.tweakURL(for: tweak)
                switch tweak.kind {
                case .dylib:
                    let dest = frameworksDir.appendingPathComponent(tweak.fileName)
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: tweakSrc, to: dest)
                    _ = Zsign.injectDyLib(
                        appExecutable: execURL.path,
                        with: "@executable_path/Frameworks/\(tweak.fileName)",
                        weak: options.weakInject
                    )
                    injectedNames.append(tweak.name)

                case .framework:
                    let dest = frameworksDir.appendingPathComponent(tweak.fileName)
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: tweakSrc, to: dest)
                    let fwBin = URL(fileURLWithPath: tweak.fileName).deletingPathExtension().lastPathComponent
                    _ = Zsign.injectDyLib(
                        appExecutable: execURL.path,
                        with: "@executable_path/Frameworks/\(tweak.fileName)/\(fwBin)",
                        weak: options.weakInject
                    )
                    injectedNames.append(tweak.name)

                case .deb:
                    let extractedURLs = try ArchiveAndDebTool.extractTweaksFromDeb(debURL: tweakSrc, into: debTempDir)
                    for extURL in extractedURLs {
                        let dest = frameworksDir.appendingPathComponent(extURL.lastPathComponent)
                        try? fm.removeItem(at: dest)
                        try fm.copyItem(at: extURL, to: dest)
                        if extURL.pathExtension.lowercased() == "framework" {
                            let fwBin = extURL.deletingPathExtension().lastPathComponent
                            _ = Zsign.injectDyLib(
                                appExecutable: execURL.path,
                                with: "@executable_path/Frameworks/\(extURL.lastPathComponent)/\(fwBin)",
                                weak: options.weakInject
                            )
                        } else {
                            _ = Zsign.injectDyLib(
                                appExecutable: execURL.path,
                                with: "@executable_path/Frameworks/\(extURL.lastPathComponent)",
                                weak: options.weakInject
                            )
                        }
                    }
                    injectedNames.append(tweak.name)
                }
            }
        }

        // Custom Entitlements XML override
        var entPath = ""
        if let customEnt = options.customEntitlementsXML?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customEnt.isEmpty {
            let entFile = workDir.appendingPathComponent("custom.entitlements")
            try customEnt.write(to: entFile, atomically: true, encoding: .utf8)
            entPath = entFile.path
        }

        progress = 0.62
        statusText = options.adHocSign ? "Đang ký Ad-Hoc với Zsign..." : "Đang ký bằng chứng chỉ \(certificate?.name ?? "")..."
        MobileProvisionParser.ensureOpenSSLProvidersLoaded()

        let provPath = (!options.adHocSign && certificate != nil) ? store.provisionURL(for: certificate!).path : ""
        let p12Path = (!options.adHocSign && certificate != nil) ? store.p12URL(for: certificate!).path : ""
        let p12Pass = certificate?.password ?? ""
        let bundleIDOverride = patchedMeta.finalBundleID
        let nameOverride = patchedMeta.finalName
        let versionOverride = patchedMeta.finalVersion
        let adHoc = options.adHocSign
        let removeProv = options.removeProvisioningAfterSign

        let signSuccess: Bool = await Task.detached(priority: .userInitiated) {
            Zsign.sign(
                appPath: appDir.path,
                provisionPath: provPath,
                p12Path: p12Path,
                p12Password: p12Pass,
                entitlementsPath: entPath,
                customIdentifier: bundleIDOverride,
                customName: nameOverride,
                customVersion: versionOverride,
                adhoc: adHoc,
                removeProvision: removeProv
            )
        }.value

        guard signSuccess else {
            store.appendLog("Zsign", "Ký thất bại cho \(patchedMeta.finalName)", level: .error)
            throw TSignError.zsignFailed("Kiểm tra chứng chỉ, mật khẩu .p12 hoặc file .mobileprovision.")
        }

        progress = 0.85
        statusText = "Đang đóng gói IPA đã ký..."
        let outIPA = workDir.appendingPathComponent("output.ipa")
        let payloadDir = workDir.appendingPathComponent("Payload")
        let level = options.compressionLevel
        try await Task.detached(priority: .userInitiated) {
            try ArchiveAndDebTool.compressDirectory(payloadDir, to: outIPA, level: level, shouldKeepParent: true)
        }.value

        let signedRecord = try ArchiveAndDebTool.importIPA(
            from: outIPA,
            into: store,
            isSigned: true,
            signedWithCertName: options.adHocSign ? "Ad-Hoc" : (certificate?.name ?? "Unknown"),
            injectedTweaks: injectedNames
        )

        progress = 1.0
        statusText = "Hoàn tất!"
        store.appendLog("Zsign", "Ký thành công \(signedRecord.displayName) (\(signedRecord.bundleIdentifier))", level: .success)
        return signedRecord
    }

    public func checkOCSP(for cert: CertificateRecord, store: WorkspaceStore = .shared) async {
        MobileProvisionParser.ensureOpenSSLProvidersLoaded()
        let p12Path = store.p12URL(for: cert).path
        let provPath = store.provisionURL(for: cert).path
        let pass = cert.password

        let (status, expDate, errorMsg): (Int32, Date?, String?) = await withCheckedContinuation { cont in
            Zsign.checkRevokage(provisionPath: provPath, p12Path: p12Path, p12Password: pass) { code, date, err in
                cont.resume(returning: (code, date, err))
            }
        }

        if let idx = store.certificates.firstIndex(where: { $0.id == cert.id }) {
            store.certificates[idx].lastCheckedAt = Date()
            if let expDate {
                store.certificates[idx].expirationDate = expDate
            }
            switch status {
            case 0:
                store.certificates[idx].ocspStatus = (store.certificates[idx].expirationDate < Date()) ? .expired : .valid
                store.certificates[idx].lastCheckMessage = "Apple OCSP: Good"
            case 1:
                store.certificates[idx].ocspStatus = .revoked
                store.certificates[idx].lastCheckMessage = errorMsg ?? "Certificate Revoked"
            default:
                store.certificates[idx].ocspStatus = .error
                store.certificates[idx].lastCheckMessage = errorMsg ?? "Code \(status)"
            }
            store.saveCertificates()
            store.appendLog("OCSP", "\(cert.name): \(store.certificates[idx].ocspStatus.rawValue)", level: status == 0 ? .success : .warning)
        }
    }
}
