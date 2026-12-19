// language: Swift, file: TSignEngine.swift, target: iOS 17+ / Swift 5.9

import Foundation
import ZIPFoundation
import Zsign

public enum TSignError: LocalizedError {
    case missingCertificate
    case certificateExpired(String)
    case certificateProvisionMismatch(String)
    case missingCertificateFiles
    case zsignFailed(String)
    case missingExecutable
    case missingEmbeddedProvisionAfterSign

    public var errorDescription: String? {
        switch self {
        case .missingCertificate:
            return "Chưa chọn chứng chỉ (.p12 + .mobileprovision) và không bật Ad-Hoc."
        case .certificateExpired(let name):
            return "Chứng chỉ \"\(name)\" đã hết hạn — iOS sẽ từ chối cài đặt. Hãy chọn chứng chỉ khác hoặc bật Ad-Hoc."
        case .certificateProvisionMismatch(let name):
            return "File .p12 của \"\(name)\" không khớp với danh sách chứng chỉ trong .mobileprovision."
        case .missingCertificateFiles:
            return "Không tìm thấy tệp .p12 hoặc .mobileprovision trên bộ nhớ thiết bị."
        case .zsignFailed(let msg):
            return "Zsign ký thất bại: \(msg)"
        case .missingExecutable:
            return "Không tìm thấy file thực thi chính trong bundle .app."
        case .missingEmbeddedProvisionAfterSign:
            return "Ký hoàn tất nhưng thiếu embedded.mobileprovision trong bundle .app."
        }
    }
}

@MainActor
public final class TSignEngine: ObservableObject {
    public static let shared = TSignEngine()

    @Published public var isSigning: Bool = false
    @Published public var statusText: String = ""
    @Published public var progress: Double = 0
    @Published public var currentAppName: String = ""

    /// Signs (or modifies) an IPA bundle completely off the main thread, fixing nested PlugIns,
    /// localized display names, CydiaSubstrate paths on injected tweaks, arm64e slices, entitlements merging,
    /// and the inverted `removeProvision` parameter in `claration/zsign`.
    public func signIPA(
        item: LocalIPAItem,
        certificate: CertificateRecord?,
        options: SigningOptions,
        store: WorkspaceStore = .shared
    ) async throws -> LocalIPAItem {
        var resolvedOptions = options
        if resolvedOptions.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let mappedID = store.signingDefaults.bundleIDReplacements[item.bundleIdentifier],
           !mappedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedOptions.bundleIdentifier = mappedID
        }
        if resolvedOptions.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let mappedName = store.signingDefaults.displayNameReplacements[item.bundleIdentifier],
           !mappedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedOptions.displayName = mappedName
        }

        let execMode = resolvedOptions.effectiveExecutionMode

        if execMode == .certificate {
            guard let cert = certificate else {
                throw TSignError.missingCertificate
            }
            if cert.isExpired {
                throw TSignError.certificateExpired(cert.name)
            }
            if cert.matchesProvisionProfile == false {
                throw TSignError.certificateProvisionMismatch(cert.name)
            }
            if let explicitID = cert.explicitBundleID {
                let requestedID = resolvedOptions.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveOriginalID = requestedID.isEmpty ? item.bundleIdentifier : requestedID
                if effectiveOriginalID != explicitID {
                    resolvedOptions.bundleIdentifier = explicitID
                    store.appendLog("Sign", "Chứng chỉ Explicit chỉ cấp cho \(explicitID) — tự động khớp Bundle ID: \(effectiveOriginalID) -> \(explicitID).", level: .info)
                } else if requestedID.isEmpty {
                    resolvedOptions.bundleIdentifier = explicitID
                }
                // Explicit single-AppID provisioning profiles reject PPQ random suffixes and nested extensions/Watch bundles.
                if resolvedOptions.ppqProtection || resolvedOptions.ppqRandomSuffix {
                    resolvedOptions.ppqProtection = false
                    resolvedOptions.ppqRandomSuffix = false
                    store.appendLog("Sign", "Đã tự tắt hậu tố PPQ để giữ khớp tuyệt đối với Explicit App ID \(explicitID).", level: .info)
                }
                if !resolvedOptions.removePlugIns {
                    resolvedOptions.removePlugIns = true
                    store.appendLog("Sign", "Tự động loại bỏ PlugIns/*.appex không tương thích với chứng chỉ Explicit.", level: .info)
                }
                if !resolvedOptions.removeWatchApp {
                    resolvedOptions.removeWatchApp = true
                }
            }
        }

        isSigning = true
        currentAppName = resolvedOptions.displayName.isEmpty ? item.displayName : resolvedOptions.displayName
        progress = 0.05
        statusText = "Đang giải nén IPA..."
        defer {
            isSigning = false
            progress = 0
            statusText = ""
            currentAppName = ""
        }

        let sourceIPA = store.ipaURL(for: item)
        let tempDir = store.tempDir
        let certP12URL: URL? = (execMode == .certificate && certificate != nil) ? store.p12URL(for: certificate!) : nil
        let certProvURL: URL? = (execMode == .certificate && certificate != nil) ? store.provisionURL(for: certificate!) : nil
        let certPassword = certificate?.password ?? ""
        let certTeamID = certificate?.teamID ?? ""
        let certName = certificate?.name ?? "Unknown"

        if execMode == .certificate {
            guard let p12 = certP12URL, let prov = certProvURL,
                  FileManager.default.fileExists(atPath: p12.path),
                  FileManager.default.fileExists(atPath: prov.path) else {
                throw TSignError.missingCertificateFiles
            }
        }

        // Snapshot selected tweaks & URLs on MainActor before entering detached background task
        let effectiveOptions = resolvedOptions
        let selectedTweakPairs: [(tweak: TweakItem, url: URL)] = store.tweaks
            .filter { effectiveOptions.selectedTweakIDs.contains($0.id) }
            .map { ($0, store.tweakURL(for: $0)) }

        let workDir = tempDir.appendingPathComponent("sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let updateProgress: @Sendable (Double, String) -> Void = { [weak self] pct, msg in
            Task { @MainActor in
                guard let self, self.isSigning else { return }
                self.progress = pct
                self.statusText = msg
            }
        }

        let pipelineResult: (outIPA: URL, finalName: String, finalBundleID: String, injectedNames: [String]) = try await Task.detached(priority: .userInitiated) {
            let options = effectiveOptions
            let fm = FileManager.default
            try fm.unzipItem(at: sourceIPA, to: workDir)

            updateProgress(0.22, "Đang cấu hình Info.plist, PlugIns & Icon...")
            let appDir = try ArchiveAndDebTool.findPayloadApp(in: workDir)

            // Capture original binary entitlements BEFORE cleaning code signatures (needed for Merge Entitlements)
            var extractedBinaryEntitlements: Data? = nil
            if options.mergeEntitlements,
               execMode == .certificate,
               (options.customEntitlementsXML?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
               let preInfoData = try? Data(contentsOf: appDir.appendingPathComponent("Info.plist")),
               let prePlist = try? PropertyListSerialization.propertyList(from: preInfoData, options: [], format: nil) as? [String: Any],
               let preExecName = prePlist["CFBundleExecutable"] as? String, !preExecName.isEmpty {
                extractedBinaryEntitlements = MachOPatcher.extractEmbeddedEntitlements(
                    at: appDir.appendingPathComponent(preExecName)
                )
            }

            // Strip stale signatures & old provisioning profiles before signing
            if execMode != .onlyModify {
                ArchiveAndDebTool.cleanExistingSignatures(in: appDir)
            }

            let patchedMeta = try ArchiveAndDebTool.patchAppBundle(at: appDir, options: options)

            let infoURL = appDir.appendingPathComponent("Info.plist")
            let infoData = try Data(contentsOf: infoURL)
            let plist = (try PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any]) ?? [:]
            guard let execName = plist["CFBundleExecutable"] as? String, !execName.isEmpty else {
                throw TSignError.missingExecutable
            }
            let execURL = appDir.appendingPathComponent(execName)

            // Force Enable iOS 26 Liquid Glass via Mach-O LC_BUILD_VERSION SDK 26 patch
            if options.forceEnableLiquidGlass {
                _ = MachOPatcher.patchSDKTo26(at: execURL)
            }

            // Remove requested existing dylibs
            if !options.dylibsToRemove.isEmpty {
                _ = Zsign.removeDylibs(appExecutable: execURL.path, using: options.dylibsToRemove)
            }

            // Apply custom dylib path replacements
            for (oldPath, newPath) in options.dylibPathReplacements where !newPath.isEmpty && oldPath != newPath {
                _ = Zsign.changeDylibPath(appExecutable: execURL.path, for: oldPath, with: newPath)
            }

            // Inject selected tweaks (.dylib / .framework / .deb / .bundle)
            var injectedNames: [String] = []
            var injectedDylibFileNames: [String] = []
            var injectedFrameworkLoadSuffixes: [String] = []
            if !selectedTweakPairs.isEmpty {
                updateProgress(0.40, "Đang nhúng Tweak vào Mach-O...")
                let frameworksDir = appDir.appendingPathComponent("Frameworks", isDirectory: true)
                let destFolderURL = (options.injectFolder == .frameworks) ? frameworksDir : appDir
                try fm.createDirectory(at: destFolderURL, withIntermediateDirectories: true)
                try fm.createDirectory(at: frameworksDir, withIntermediateDirectories: true)

                let debTempDir = workDir.appendingPathComponent("deb-extract", isDirectory: true)

                for pair in selectedTweakPairs {
                    let tweak = pair.tweak
                    let tweakSrc = pair.url
                    switch tweak.kind {
                    case .dylib:
                        let dest = destFolderURL.appendingPathComponent(tweak.fileName)
                        try? fm.removeItem(at: dest)
                        try fm.copyItem(at: tweakSrc, to: dest)
                        if options.rewriteSubstratePaths {
                            Self.rewriteSubstratePaths(onBinaryAt: dest)
                        }
                        let loadPath = Self.makeDylibLoadPath(
                            fileName: tweak.fileName,
                            injectPath: options.injectPath,
                            injectFolder: options.injectFolder
                        )
                        _ = Zsign.injectDyLib(appExecutable: execURL.path, with: loadPath, weak: options.weakInject)
                        injectedDylibFileNames.append(tweak.fileName)
                        injectedNames.append(tweak.name)

                    case .framework:
                        let dest = frameworksDir.appendingPathComponent(tweak.fileName)
                        try? fm.removeItem(at: dest)
                        try fm.copyItem(at: tweakSrc, to: dest)
                        let fwBin = Self.frameworkExecutableName(at: dest)
                        if options.rewriteSubstratePaths {
                            Self.rewriteSubstratePaths(onBinaryAt: dest.appendingPathComponent(fwBin))
                        }
                        let fwSuffix = "\(tweak.fileName)/\(fwBin)"
                        let fwLoadPath = (options.injectPath == .rpath)
                            ? "@rpath/\(fwSuffix)"
                            : "@executable_path/Frameworks/\(fwSuffix)"
                        _ = Zsign.injectDyLib(
                            appExecutable: execURL.path,
                            with: fwLoadPath,
                            weak: options.weakInject
                        )
                        injectedFrameworkLoadSuffixes.append(fwSuffix)
                        injectedNames.append(tweak.name)

                    case .bundle:
                        let dest = appDir.appendingPathComponent(tweak.fileName)
                        try? fm.removeItem(at: dest)
                        try fm.copyItem(at: tweakSrc, to: dest)
                        injectedNames.append(tweak.name)

                    case .deb:
                        let extractedURLs = try ArchiveAndDebTool.extractTweaksFromDeb(debURL: tweakSrc, into: debTempDir)
                        for extURL in extractedURLs {
                            let ext = extURL.pathExtension.lowercased()
                            if ext == "framework" {
                                let dest = frameworksDir.appendingPathComponent(extURL.lastPathComponent)
                                try? fm.removeItem(at: dest)
                                try fm.copyItem(at: extURL, to: dest)
                                let fwBin = Self.frameworkExecutableName(at: dest)
                                if options.rewriteSubstratePaths {
                                    Self.rewriteSubstratePaths(onBinaryAt: dest.appendingPathComponent(fwBin))
                                }
                                let fwSuffix = "\(extURL.lastPathComponent)/\(fwBin)"
                                let fwLoadPath = (options.injectPath == .rpath)
                                    ? "@rpath/\(fwSuffix)"
                                    : "@executable_path/Frameworks/\(fwSuffix)"
                                _ = Zsign.injectDyLib(
                                    appExecutable: execURL.path,
                                    with: fwLoadPath,
                                    weak: options.weakInject
                                )
                                injectedFrameworkLoadSuffixes.append(fwSuffix)
                            } else if ext == "bundle" {
                                let dest = appDir.appendingPathComponent(extURL.lastPathComponent)
                                try? fm.removeItem(at: dest)
                                try fm.copyItem(at: extURL, to: dest)
                            } else if ext == "dylib" {
                                let dest = destFolderURL.appendingPathComponent(extURL.lastPathComponent)
                                try? fm.removeItem(at: dest)
                                try fm.copyItem(at: extURL, to: dest)
                                if options.rewriteSubstratePaths {
                                    Self.rewriteSubstratePaths(onBinaryAt: dest)
                                }
                                let loadPath = Self.makeDylibLoadPath(
                                    fileName: extURL.lastPathComponent,
                                    injectPath: options.injectPath,
                                    injectFolder: options.injectFolder
                                )
                                _ = Zsign.injectDyLib(appExecutable: execURL.path, with: loadPath, weak: options.weakInject)
                                injectedDylibFileNames.append(extURL.lastPathComponent)
                            }
                        }
                        injectedNames.append(tweak.name)
                    }
                }

                // Optionally inject all newly added dylibs & frameworks into PlugIns/*.appex & Extensions/*.appex
                if options.injectIntoExtensions && (!injectedDylibFileNames.isEmpty || !injectedFrameworkLoadSuffixes.isEmpty) {
                    Self.injectDylibsIntoExtensions(
                        appDir: appDir,
                        dylibFileNames: injectedDylibFileNames,
                        frameworkLoadSuffixes: injectedFrameworkLoadSuffixes,
                        injectPath: options.injectPath,
                        injectFolder: options.injectFolder,
                        weak: options.weakInject
                    )
                }
            }

            // Rewrite CydiaSubstrate paths on the main executable as well if requested
            if options.rewriteSubstratePaths {
                Self.rewriteSubstratePaths(onBinaryAt: execURL)
            }

            // Fix legacy arm64e FAT slices across all dylibs/frameworks to prevent iOS 26+ dyld crashes
            if options.fixupARM64eSlices {
                _ = MachOPatcher.fixupAllARM64eSlices(in: appDir)
            }

            // Entitlements override (Custom XML takes precedence; otherwise optional Entitlements Merge)
            var entPath = ""
            if let customEnt = options.customEntitlementsXML?.trimmingCharacters(in: .whitespacesAndNewlines),
               !customEnt.isEmpty {
                let entFile = workDir.appendingPathComponent("custom.entitlements")
                try customEnt.write(to: entFile, atomically: true, encoding: .utf8)
                entPath = entFile.path
            } else if options.mergeEntitlements,
                      let binEntXML = extractedBinaryEntitlements,
                      let provURL = certProvURL,
                      let provData = try? Data(contentsOf: provURL),
                      let provEnts = MobileProvisionParser.parseEntitlementsDictionary(from: provData),
                      let mergedData = try? MachOPatcher.mergeEntitlements(
                        binaryEntitlementsXML: binEntXML,
                        provisionEntitlements: provEnts,
                        teamID: certTeamID,
                        bundleID: patchedMeta.finalBundleID
                      ) {
                let entFile = workDir.appendingPathComponent("merged.entitlements")
                try mergedData.write(to: entFile, options: .atomic)
                entPath = entFile.path
            }

            // Code Signing via native Zsign (unless Modify-Only mode)
            if execMode != .onlyModify {
                let statusMsg = execMode == .adHoc
                    ? "Đang ký Ad-Hoc với Zsign..."
                    : "Đang ký bằng chứng chỉ \(certName)..."
                updateProgress(0.60, statusMsg)
                MobileProvisionParser.ensureOpenSSLProvidersLoaded()

                // Vendored Packages/Zsign fixes upstream claration/zsign@c4ba9da's dual-contradiction bug
                // (where bundle.cpp:683 wrote embedded.mobileprovision only when bRemoveProvision==true while
                // bundle.cpp:184 deleted it when m_bRemoveProvision==true) and null completionHandler crash.
                // Semantics are now exact: removeProvision == false embeds & seals embedded.mobileprovision.
                let shouldEmbedProvision = !options.removeProvisioningAfterSign
                var callbackSucceeded = true
                let signSuccess = Zsign.sign(
                    appPath: appDir.path,
                    provisionPath: certProvURL?.path ?? "",
                    p12Path: certP12URL?.path ?? "",
                    p12Password: certPassword,
                    entitlementsPath: entPath,
                    customIdentifier: "",
                    customName: "",
                    customVersion: "",
                    adhoc: execMode == .adHoc,
                    removeProvision: options.removeProvisioningAfterSign,
                    completion: { ok in
                        callbackSucceeded = ok
                    }
                )

                guard signSuccess && callbackSucceeded else {
                    throw TSignError.zsignFailed("Kiểm tra chứng chỉ, mật khẩu .p12 hoặc file .mobileprovision.")
                }

                // Post-sign invariant verification: guarantee embedded.mobileprovision was written & sealed in CodeResources
                if execMode == .certificate && shouldEmbedProvision {
                    let embeddedProv = appDir.appendingPathComponent("embedded.mobileprovision")
                    guard fm.fileExists(atPath: embeddedProv.path) else {
                        throw TSignError.missingEmbeddedProvisionAfterSign
                    }
                    let codeResURL = appDir.appendingPathComponent("_CodeSignature/CodeResources")
                    guard let codeResData = try? Data(contentsOf: codeResURL),
                          let codeResText = String(data: codeResData, encoding: .utf8),
                          codeResText.contains("embedded.mobileprovision") else {
                        throw TSignError.missingEmbeddedProvisionAfterSign
                    }
                }
            } else {
                updateProgress(0.65, "Bỏ qua ký (Chỉ chỉnh sửa IPA)...")
            }

            updateProgress(0.84, "Đang đóng gói IPA...")
            let outIPA = workDir.appendingPathComponent("output.ipa")
            let payloadDir = workDir.appendingPathComponent("Payload")
            try ArchiveAndDebTool.compressDirectory(
                payloadDir,
                to: outIPA,
                level: options.compressionLevel,
                shouldKeepParent: true
            )

            return (outIPA, patchedMeta.finalName, patchedMeta.finalBundleID, injectedNames)
        }.value

        progress = 0.94
        statusText = "Đang lưu vào Thư viện..."

        let certLabel: String? = {
            switch execMode {
            case .certificate: return certName
            case .adHoc: return "Ad-Hoc"
            case .onlyModify: return "Modified"
            }
        }()

        let signedRecord = try await ArchiveAndDebTool.importIPAAsync(
            from: pipelineResult.outIPA,
            into: store,
            isSigned: execMode != .onlyModify,
            signedWithCertName: certLabel,
            injectedTweaks: pipelineResult.injectedNames
        )

        progress = 1.0
        statusText = "Hoàn tất!"
        store.appendLog(
            "Zsign",
            execMode == .onlyModify
                ? "Đã sửa & đóng gói \(signedRecord.displayName) (\(signedRecord.bundleIdentifier)) [Chỉ sửa · Không ký]"
                : "Ký thành công \(signedRecord.displayName) (\(signedRecord.bundleIdentifier)) [\(certLabel ?? "")]",
            level: .success
        )
        return signedRecord
    }

    // MARK: - Pure Testable Helpers

    nonisolated public static func makeDylibLoadPath(
        fileName: String,
        injectPath: TweakInjectPath,
        injectFolder: TweakInjectFolder
    ) -> String {
        if injectPath == .rpath && injectFolder == .frameworks {
            return "@rpath/\(fileName)"
        }
        return "\(injectPath.rawValue)\(injectFolder.rawValue)\(fileName)"
    }

    nonisolated private static func frameworkExecutableName(at frameworkDir: URL) -> String {
        let infoURL = frameworkDir.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let exec = plist["CFBundleExecutable"] as? String, !exec.isEmpty {
            return exec
        }
        return frameworkDir.deletingPathExtension().lastPathComponent
    }

    nonisolated private static func rewriteSubstratePaths(onBinaryAt binaryURL: URL) {
        guard FileManager.default.fileExists(atPath: binaryURL.path) else { return }
        let existingDylibs = Zsign.listDylibs(appExecutable: binaryURL.path)
        for dl in existingDylibs {
            if (dl.contains("CydiaSubstrate.framework") || dl.contains("libsubstrate.dylib")) && !dl.hasPrefix("@rpath") {
                _ = Zsign.changeDylibPath(
                    appExecutable: binaryURL.path,
                    for: dl,
                    with: "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
                )
            }
        }
    }

    nonisolated private static func injectDylibsIntoExtensions(
        appDir: URL,
        dylibFileNames: [String],
        frameworkLoadSuffixes: [String],
        injectPath: TweakInjectPath,
        injectFolder: TweakInjectFolder,
        weak: Bool
    ) {
        let fm = FileManager.default
        let dirs = [
            appDir.appendingPathComponent("PlugIns"),
            appDir.appendingPathComponent("Extensions")
        ]
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for appex in items where appex.pathExtension.lowercased() == "appex" {
                let infoURL = appex.appendingPathComponent("Info.plist")
                guard let data = try? Data(contentsOf: infoURL),
                      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                      let execName = plist["CFBundleExecutable"] as? String, !execName.isEmpty else {
                    continue
                }
                let extExec = appex.appendingPathComponent(execName)
                guard fm.fileExists(atPath: extExec.path) else { continue }
                for dylibName in dylibFileNames {
                    let loadCmd: String
                    if injectPath == .rpath {
                        loadCmd = "@rpath/\(dylibName)"
                    } else if injectFolder == .frameworks {
                        loadCmd = "@executable_path/../../Frameworks/\(dylibName)"
                    } else {
                        loadCmd = "@executable_path/../../\(dylibName)"
                    }
                    _ = Zsign.injectDyLib(appExecutable: extExec.path, with: loadCmd, weak: weak)
                }
                for fwSuffix in frameworkLoadSuffixes {
                    let loadCmd = (injectPath == .rpath)
                        ? "@rpath/\(fwSuffix)"
                        : "@executable_path/../../Frameworks/\(fwSuffix)"
                    _ = Zsign.injectDyLib(appExecutable: extExec.path, with: loadCmd, weak: weak)
                }
            }
        }
    }

    // MARK: - Apple OCSP Revocation Check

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
