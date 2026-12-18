// language: Swift, file: ArchiveAndDebTool.swift, target: iOS 17+ / Swift 5.9

import Compression
import CryptoKit
import Foundation
import UIKit
import ZIPFoundation
import Zsign

public enum ArchiveError: LocalizedError {
    case missingPayloadApp
    case invalidInfoPlist
    case invalidDebArchive
    case unsupportedDebCompression(String)
    case invalidPlistXML

    public var errorDescription: String? {
        switch self {
        case .missingPayloadApp:
            return "Không tìm thấy thư mục Payload/*.app bên trong file IPA."
        case .invalidInfoPlist:
            return "Không đọc được Info.plist của ứng dụng."
        case .invalidDebArchive:
            return "File .deb không đúng chuẩn Debian AR archive."
        case .unsupportedDebCompression(let name):
            return "Chưa hỗ trợ nén \(name) trong .deb."
        case .invalidPlistXML:
            return "Nội dung XML Plist không hợp lệ."
        }
    }
}

public struct BundleSubItem: Identifiable, Hashable, Sendable {
    public var id: String { relativePath }
    public let name: String
    public let relativePath: String
    public let size: Int64

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

public struct BundleInspectionResult: Sendable {
    public let executableName: String
    public let isSigned: Bool
    public let architectures: [String]
    public let linkedDylibs: [String]
    public let plugIns: [BundleSubItem]
    public let frameworks: [BundleSubItem]
    public let urlSchemes: [String]
    public let displayName: String
    public let bundleID: String
    public let version: String
}

public enum ArchiveAndDebTool {
    public static func sha256Hex(of fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func md5Hex(of fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - IPA Import & Deep Bundle Inspection (Fast Selective ZIP Streaming)

    public struct ExtractedIPAMetadata: Sendable {
        public let displayName: String
        public let bundleIdentifier: String
        public let version: String
        public let minOSVersion: String?
        public let dylibs: [String]
        public let hasWatchApp: Bool
        public let pluginCount: Int
        public let iconData: Data?
        public let fileSize: Int64
        public let sha256: String?
    }

    /// Reads IPA metadata by selectively extracting only Info.plist, icon, and main executable from the ZIP archive.
    /// Avoids unpacking hundreds of megabytes of app assets just to import or inspect an IPA.
    public static func extractMetadataFast(from ipaURL: URL, tempRoot: URL) throws -> ExtractedIPAMetadata {
        let fm = FileManager.default
        let staging = tempRoot.appendingPathComponent("fastmeta-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let fileSize = Int64((try? ipaURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let sha = sha256Hex(of: ipaURL)

        if let archive = try? Archive(url: ipaURL, accessMode: .read) {
            var appPrefix: String?
            var infoEntry: Entry?
            var hasWatch = false
            var pluginNames = Set<String>()
            var rootPNGEntries: [Entry] = []

            for entry in archive {
                let p = entry.path
                guard p.hasPrefix("Payload/") else { continue }
                let comps = p.split(separator: "/")
                guard comps.count >= 2, comps[1].lowercased().hasSuffix(".app") else { continue }
                let prefix = "Payload/\(comps[1])/"
                if appPrefix == nil {
                    appPrefix = prefix
                }
                guard p.hasPrefix(appPrefix!) else { continue }

                let rel = String(p.dropFirst(appPrefix!.count))
                if rel == "Info.plist" {
                    infoEntry = entry
                } else if rel.hasPrefix("Watch/") {
                    hasWatch = true
                } else if rel.hasPrefix("PlugIns/") {
                    let sub = rel.dropFirst("PlugIns/".count).split(separator: "/")
                    if let first = sub.first, first.lowercased().hasSuffix(".appex") {
                        pluginNames.insert(String(first))
                    }
                } else if !rel.contains("/"), rel.lowercased().hasSuffix(".png") {
                    rootPNGEntries.append(entry)
                }
            }

            if let appPrefix, let infoEntry {
                var infoData = Data()
                _ = try archive.extract(infoEntry) { infoData.append($0) }
                guard let plist = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any] else {
                    throw ArchiveError.invalidInfoPlist
                }

                let appFolderName = URL(fileURLWithPath: appPrefix).deletingPathExtension().lastPathComponent
                let displayName = nonEmpty(plist["CFBundleDisplayName"] as? String)
                    ?? nonEmpty(plist["CFBundleName"] as? String)
                    ?? appFolderName
                let bundleID = nonEmpty(plist["CFBundleIdentifier"] as? String) ?? "com.unknown.app"
                let version = nonEmpty(plist["CFBundleShortVersionString"] as? String)
                    ?? nonEmpty(plist["CFBundleVersion"] as? String)
                    ?? "1.0"
                let minOS = nonEmpty(plist["MinimumOSVersion"] as? String)
                let execName = nonEmpty(plist["CFBundleExecutable"] as? String) ?? ""

                var dylibs: [String] = []
                if !execName.isEmpty, let execEntry = archive["\(appPrefix)\(execName)"] {
                    let execOut = staging.appendingPathComponent("exec.bin")
                    _ = try? archive.extract(execEntry, to: execOut)
                    if fm.fileExists(atPath: execOut.path) {
                        dylibs = Zsign.listDylibs(appExecutable: execOut.path)
                    }
                }

                let iconData = extractBestIconFromArchive(
                    archive: archive,
                    rootPNGEntries: rootPNGEntries,
                    infoPlist: plist
                )

                return ExtractedIPAMetadata(
                    displayName: displayName,
                    bundleIdentifier: bundleID,
                    version: version,
                    minOSVersion: minOS,
                    dylibs: dylibs,
                    hasWatchApp: hasWatch,
                    pluginCount: pluginNames.count,
                    iconData: iconData,
                    fileSize: fileSize,
                    sha256: sha
                )
            }
        }

        // Fallback to full unzip for non-standard ZIP layouts
        try fm.unzipItem(at: ipaURL, to: staging)
        let appDir = try findPayloadApp(in: staging)
        let infoPlistURL = appDir.appendingPathComponent("Info.plist")

        guard let infoData = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any] else {
            throw ArchiveError.invalidInfoPlist
        }

        let displayName = nonEmpty(plist["CFBundleDisplayName"] as? String)
            ?? nonEmpty(plist["CFBundleName"] as? String)
            ?? appDir.deletingPathExtension().lastPathComponent
        let bundleID = nonEmpty(plist["CFBundleIdentifier"] as? String) ?? "com.unknown.app"
        let version = nonEmpty(plist["CFBundleShortVersionString"] as? String)
            ?? nonEmpty(plist["CFBundleVersion"] as? String)
            ?? "1.0"
        let minOS = nonEmpty(plist["MinimumOSVersion"] as? String)

        let executableName = nonEmpty(plist["CFBundleExecutable"] as? String) ?? ""
        let execURL = appDir.appendingPathComponent(executableName)
        let dylibs: [String] = (!executableName.isEmpty && fm.fileExists(atPath: execURL.path))
            ? Zsign.listDylibs(appExecutable: execURL.path)
            : []

        let hasWatch = fm.fileExists(atPath: appDir.appendingPathComponent("Watch").path)
        let pluginsURL = appDir.appendingPathComponent("PlugIns")
        let pluginCount = (try? fm.contentsOfDirectory(atPath: pluginsURL.path).filter { $0.lowercased().hasSuffix(".appex") }.count) ?? 0
        let iconData = extractBestIconData(from: appDir, infoPlist: plist)

        return ExtractedIPAMetadata(
            displayName: displayName,
            bundleIdentifier: bundleID,
            version: version,
            minOSVersion: minOS,
            dylibs: dylibs,
            hasWatchApp: hasWatch,
            pluginCount: pluginCount,
            iconData: iconData,
            fileSize: fileSize,
            sha256: sha
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        return v
    }

    private static func iconCandidatePrefixes(from infoPlist: [String: Any]) -> [String] {
        var candidateNames: [String] = []
        for iconsKey in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = infoPlist[iconsKey] as? [String: Any],
               let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
               let files = primary["CFBundleIconFiles"] as? [String] {
                candidateNames.append(contentsOf: files.reversed())
            }
        }
        if let legacy = infoPlist["CFBundleIconFiles"] as? [String] {
            candidateNames.append(contentsOf: legacy.reversed())
        }
        if let single = infoPlist["CFBundleIconFile"] as? String {
            candidateNames.append(single)
        }
        candidateNames.append(contentsOf: ["AppIcon60x60@3x", "AppIcon60x60@2x", "AppIcon76x76@2x~ipad", "Icon-60@3x", "Icon"])
        return candidateNames
    }

    private static func extractBestIconFromArchive(
        archive: Archive,
        rootPNGEntries: [Entry],
        infoPlist: [String: Any]
    ) -> Data? {
        let prefixes = iconCandidatePrefixes(from: infoPlist)
        for prefix in prefixes {
            let matches = rootPNGEntries.filter { entry in
                let base = URL(fileURLWithPath: entry.path).deletingPathExtension().lastPathComponent
                return base == prefix || base.hasPrefix(prefix)
            }.sorted { $0.path.count > $1.path.count }
            for entry in matches {
                var data = Data()
                if (try? archive.extract(entry) { data.append($0) }) != nil, UIImage(data: data) != nil {
                    return data
                }
            }
        }
        if let anyIcon = rootPNGEntries.first(where: { $0.path.lowercased().contains("appicon") }) {
            var data = Data()
            if (try? archive.extract(anyIcon) { data.append($0) }) != nil, UIImage(data: data) != nil {
                return data
            }
        }
        return nil
    }

    /// Background-safe async IPA import (zero main-thread freeze even for 1GB+ IPAs).
    public static func importIPAAsync(
        from sourceURL: URL,
        into store: WorkspaceStore,
        isSigned: Bool = false,
        signedWithCertName: String? = nil,
        injectedTweaks: [String] = []
    ) async throws -> LocalIPAItem {
        let targetDir = await MainActor.run { isSigned ? store.signedDir : store.ipasDir }
        let tempDir = await MainActor.run { store.tempDir }
        let iconsDir = await MainActor.run { store.iconsDir }

        let fileID = UUID()
        let fileName = "\(fileID.uuidString).ipa"
        let destURL = targetDir.appendingPathComponent(fileName)

        let prepared: (meta: ExtractedIPAMetadata, iconFileName: String?) = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if sourceURL.standardizedFileURL != destURL.standardizedFileURL {
                try? fm.removeItem(at: destURL)
                try fm.copyItem(at: sourceURL, to: destURL)
            }
            let meta = try extractMetadataFast(from: destURL, tempRoot: tempDir)
            var savedIconName: String? = nil
            if let iconData = meta.iconData {
                let name = "\(fileID.uuidString).png"
                try? iconData.write(to: iconsDir.appendingPathComponent(name), options: .atomic)
                savedIconName = name
            }
            return (meta, savedIconName)
        }.value

        return await MainActor.run {
            let item = LocalIPAItem(
                id: fileID,
                displayName: prepared.meta.displayName,
                bundleIdentifier: prepared.meta.bundleIdentifier,
                version: prepared.meta.version,
                minOSVersion: prepared.meta.minOSVersion,
                fileSize: prepared.meta.fileSize,
                iconFileName: prepared.iconFileName,
                ipaFileName: fileName,
                importedAt: Date(),
                isSigned: isSigned,
                signedWithCertName: signedWithCertName,
                injectedTweaks: injectedTweaks,
                dylibs: prepared.meta.dylibs,
                entitlementsSummary: nil,
                hasWatchApp: prepared.meta.hasWatchApp,
                pluginCount: prepared.meta.pluginCount,
                sha256: prepared.meta.sha256
            )
            store.localIPAs.insert(item, at: 0)
            store.saveIPAs()
            return item
        }
    }

    @MainActor
    public static func importIPA(
        from sourceURL: URL,
        into store: WorkspaceStore,
        isSigned: Bool = false,
        signedWithCertName: String? = nil,
        injectedTweaks: [String] = []
    ) throws -> LocalIPAItem {
        let fm = FileManager.default
        let fileID = UUID()
        let fileName = "\(fileID.uuidString).ipa"
        let targetDir = isSigned ? store.signedDir : store.ipasDir
        let destURL = targetDir.appendingPathComponent(fileName)

        if sourceURL.standardizedFileURL != destURL.standardizedFileURL {
            try? fm.removeItem(at: destURL)
            try fm.copyItem(at: sourceURL, to: destURL)
        }

        let meta = try extractMetadataFast(from: destURL, tempRoot: store.tempDir)
        var iconFileName: String? = nil
        if let iconData = meta.iconData {
            let iconName = "\(fileID.uuidString).png"
            let iconOut = store.iconsDir.appendingPathComponent(iconName)
            try? iconData.write(to: iconOut, options: .atomic)
            iconFileName = iconName
        }

        let item = LocalIPAItem(
            id: fileID,
            displayName: meta.displayName,
            bundleIdentifier: meta.bundleIdentifier,
            version: meta.version,
            minOSVersion: meta.minOSVersion,
            fileSize: meta.fileSize,
            iconFileName: iconFileName,
            ipaFileName: fileName,
            importedAt: Date(),
            isSigned: isSigned,
            signedWithCertName: signedWithCertName,
            injectedTweaks: injectedTweaks,
            dylibs: meta.dylibs,
            entitlementsSummary: nil,
            hasWatchApp: meta.hasWatchApp,
            pluginCount: meta.pluginCount,
            sha256: meta.sha256
        )

        store.localIPAs.insert(item, at: 0)
        store.saveIPAs()
        return item
    }

    public static func inspectIPA(at ipaURL: URL, tempRoot: URL) throws -> BundleInspectionResult {
        let fm = FileManager.default
        let staging = tempRoot.appendingPathComponent("deep-inspect-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        if let archive = try? Archive(url: ipaURL, accessMode: .read) {
            var appPrefix: String?
            var infoEntry: Entry?
            var plugInSizes: [String: Int64] = [:]
            var frameworkSizes: [String: Int64] = [:]

            for entry in archive {
                let p = entry.path
                guard p.hasPrefix("Payload/") else { continue }
                let comps = p.split(separator: "/")
                guard comps.count >= 2, comps[1].lowercased().hasSuffix(".app") else { continue }
                let prefix = "Payload/\(comps[1])/"
                if appPrefix == nil { appPrefix = prefix }
                guard p.hasPrefix(appPrefix!) else { continue }

                let rel = String(p.dropFirst(appPrefix!.count))
                if rel == "Info.plist" {
                    infoEntry = entry
                } else if rel.hasPrefix("PlugIns/") {
                    let sub = rel.dropFirst("PlugIns/".count).split(separator: "/")
                    if let name = sub.first, name.lowercased().hasSuffix(".appex") {
                        plugInSizes[String(name), default: 0] += Int64(entry.uncompressedSize)
                    }
                } else if rel.hasPrefix("Frameworks/") {
                    let sub = rel.dropFirst("Frameworks/".count).split(separator: "/")
                    if let name = sub.first {
                        let lower = name.lowercased()
                        if lower.hasSuffix(".framework") || lower.hasSuffix(".dylib") {
                            frameworkSizes[String(name), default: 0] += Int64(entry.uncompressedSize)
                        }
                    }
                }
            }

            if let appPrefix, let infoEntry {
                var infoData = Data()
                _ = try archive.extract(infoEntry) { infoData.append($0) }
                guard let plist = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any] else {
                    throw ArchiveError.invalidInfoPlist
                }

                let appFolderName = URL(fileURLWithPath: appPrefix).deletingPathExtension().lastPathComponent
                let displayName = nonEmpty(plist["CFBundleDisplayName"] as? String)
                    ?? nonEmpty(plist["CFBundleName"] as? String)
                    ?? appFolderName
                let bundleID = nonEmpty(plist["CFBundleIdentifier"] as? String) ?? "com.unknown.app"
                let version = nonEmpty(plist["CFBundleShortVersionString"] as? String)
                    ?? nonEmpty(plist["CFBundleVersion"] as? String)
                    ?? "1.0"
                let execName = nonEmpty(plist["CFBundleExecutable"] as? String) ?? ""

                var isSigned = false
                var linkedDylibs: [String] = []
                var archs: [String] = []
                if !execName.isEmpty, let execEntry = archive["\(appPrefix)\(execName)"] {
                    let execOut = staging.appendingPathComponent("inspect-exec")
                    _ = try? archive.extract(execEntry, to: execOut)
                    if fm.fileExists(atPath: execOut.path) {
                        isSigned = Zsign.checkSigned(appExecutable: execOut.path)
                        linkedDylibs = Zsign.listDylibs(appExecutable: execOut.path)
                        archs = detectMachOArchitectures(at: execOut)
                    }
                }

                var urlSchemes: [String] = []
                if let urlTypes = plist["CFBundleURLTypes"] as? [[String: Any]] {
                    for entry in urlTypes {
                        if let schemes = entry["CFBundleURLSchemes"] as? [String] {
                            urlSchemes.append(contentsOf: schemes)
                        }
                    }
                }

                let plugIns = plugInSizes.map { name, sz in
                    BundleSubItem(name: name, relativePath: "PlugIns/\(name)", size: sz)
                }.sorted { $0.name < $1.name }

                let frameworks = frameworkSizes.map { name, sz in
                    BundleSubItem(name: name, relativePath: "Frameworks/\(name)", size: sz)
                }.sorted { $0.name < $1.name }

                return BundleInspectionResult(
                    executableName: execName,
                    isSigned: isSigned,
                    architectures: archs,
                    linkedDylibs: linkedDylibs,
                    plugIns: plugIns,
                    frameworks: frameworks,
                    urlSchemes: urlSchemes,
                    displayName: displayName,
                    bundleID: bundleID,
                    version: version
                )
            }
        }

        try fm.unzipItem(at: ipaURL, to: staging)
        let appDir = try findPayloadApp(in: staging)
        return try inspectAppBundle(at: appDir)
    }

    public static func inspectAppBundle(at appDir: URL) throws -> BundleInspectionResult {
        let fm = FileManager.default
        let infoPlistURL = appDir.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any] else {
            throw ArchiveError.invalidInfoPlist
        }

        let displayName = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? appDir.deletingPathExtension().lastPathComponent
        let bundleID = (plist["CFBundleIdentifier"] as? String) ?? "com.unknown.app"
        let version = (plist["CFBundleShortVersionString"] as? String)
            ?? (plist["CFBundleVersion"] as? String)
            ?? "1.0"
        let execName = (plist["CFBundleExecutable"] as? String) ?? ""
        let execURL = appDir.appendingPathComponent(execName)

        let isSigned = fm.fileExists(atPath: execURL.path) ? Zsign.checkSigned(appExecutable: execURL.path) : false
        let linkedDylibs = fm.fileExists(atPath: execURL.path) ? Zsign.listDylibs(appExecutable: execURL.path) : []
        let archs = detectMachOArchitectures(at: execURL)

        var urlSchemes: [String] = []
        if let urlTypes = plist["CFBundleURLTypes"] as? [[String: Any]] {
            for entry in urlTypes {
                if let schemes = entry["CFBundleURLSchemes"] as? [String] {
                    urlSchemes.append(contentsOf: schemes)
                }
            }
        }

        var plugIns: [BundleSubItem] = []
        let pluginsDir = appDir.appendingPathComponent("PlugIns")
        if let items = try? fm.contentsOfDirectory(at: pluginsDir, includingPropertiesForKeys: nil) {
            for p in items where p.pathExtension.lowercased() == "appex" {
                plugIns.append(BundleSubItem(
                    name: p.lastPathComponent,
                    relativePath: "PlugIns/\(p.lastPathComponent)",
                    size: folderOrFileByteSize(p)
                ))
            }
        }

        var frameworks: [BundleSubItem] = []
        let fwDir = appDir.appendingPathComponent("Frameworks")
        if let items = try? fm.contentsOfDirectory(at: fwDir, includingPropertiesForKeys: nil) {
            for f in items {
                let ext = f.pathExtension.lowercased()
                if ext == "framework" || ext == "dylib" {
                    frameworks.append(BundleSubItem(
                        name: f.lastPathComponent,
                        relativePath: "Frameworks/\(f.lastPathComponent)",
                        size: folderOrFileByteSize(f)
                    ))
                }
            }
        }

        return BundleInspectionResult(
            executableName: execName,
            isSigned: isSigned,
            architectures: archs,
            linkedDylibs: linkedDylibs,
            plugIns: plugIns.sorted { $0.name < $1.name },
            frameworks: frameworks.sorted { $0.name < $1.name },
            urlSchemes: urlSchemes,
            displayName: displayName,
            bundleID: bundleID,
            version: version
        )
    }

    public static func detectMachOArchitectures(at executableURL: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: executableURL) else { return [] }
        defer { try? handle.close() }
        let header = handle.readData(ofLength: 64)
        guard header.count >= 8 else { return [] }

        let magicLE = header.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
        let magicBE = UInt32(bigEndian: magicLE)

        if magicBE == 0xCAFEBABE || magicBE == 0xCAFEBABF {
            let count = Int(UInt32(bigEndian: header.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self) }))
            var archs: [String] = []
            let is64 = (magicBE == 0xCAFEBABF)
            let stride = is64 ? 32 : 20
            for i in 0..<min(count, 4) {
                let off = 8 + i * stride
                guard off + 4 <= header.count else { break }
                let cpu = UInt32(bigEndian: header.withUnsafeBytes { $0.load(fromByteOffset: off, as: UInt32.self) })
                archs.append(cpuTypeName(cpu))
            }
            return archs.isEmpty ? ["Universal"] : archs
        } else if magicLE == 0xFEEDFACF {
            let cpu = header.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self) }
            return [cpuTypeName(cpu)]
        } else if magicLE == 0xFEEDFACE {
            return ["armv7 (32-bit)"]
        }
        return ["Mach-O"]
    }

    private static func cpuTypeName(_ cpu: UInt32) -> String {
        switch cpu {
        case 0x0100000C: return "arm64"
        case 0x0200000C: return "arm64_32"
        case 0x0000000C: return "arm"
        case 0x01000007: return "x86_64"
        default: return String(format: "cpu(0x%x)", cpu)
        }
    }

    public static func exportEmbeddedBinary(from ipaURL: URL, relativeSubpath: String, to destinationDir: URL, tempRoot: URL) throws -> URL {
        let fm = FileManager.default
        let staging = tempRoot.appendingPathComponent("export-bin-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        try fm.unzipItem(at: ipaURL, to: staging)
        let appDir = try findPayloadApp(in: staging)
        let sourceItem = appDir.appendingPathComponent(relativeSubpath)
        let destURL = destinationDir.appendingPathComponent(sourceItem.lastPathComponent)
        try? fm.removeItem(at: destURL)
        try fm.copyItem(at: sourceItem, to: destURL)
        return destURL
    }

    private static func folderOrFileByteSize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var sum: Int64 = 0
        for case let file as URL in enumerator {
            sum += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return sum
    }

    public static func findPayloadApp(in extractedRoot: URL) throws -> URL {
        let fm = FileManager.default
        let payloadDir = extractedRoot.appendingPathComponent("Payload")
        let contents = (try? fm.contentsOfDirectory(at: payloadDir, includingPropertiesForKeys: nil)) ?? []
        if let app = contents.first(where: { $0.pathExtension.lowercased() == "app" }) {
            return app
        }
        throw ArchiveError.missingPayloadApp
    }

    public static func extractBestIconData(from appDir: URL, infoPlist: [String: Any]) -> Data? {
        let fm = FileManager.default
        let candidateNames = iconCandidatePrefixes(from: infoPlist)

        let allFiles = (try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)) ?? []
        for prefix in candidateNames {
            let matches = allFiles.filter {
                let name = $0.deletingPathExtension().lastPathComponent
                return $0.pathExtension.lowercased() == "png" && (name == prefix || name.hasPrefix(prefix))
            }.sorted { $0.lastPathComponent.count > $1.lastPathComponent.count }
            for match in matches {
                if let data = try? Data(contentsOf: match), UIImage(data: data) != nil {
                    return data
                }
            }
        }
        if let anyIcon = allFiles.first(where: {
            $0.pathExtension.lowercased() == "png" && $0.lastPathComponent.lowercased().contains("appicon")
        }), let data = try? Data(contentsOf: anyIcon), UIImage(data: data) != nil {
            return data
        }
        return nil
    }

    // MARK: - Info.plist Patching & Bundle Modifications

    public static func patchAppBundle(at appDir: URL, options: SigningOptions) throws -> (finalName: String, finalBundleID: String, finalVersion: String) {
        let fm = FileManager.default
        let infoURL = appDir.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              var plist = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? [String: Any] else {
            throw ArchiveError.invalidInfoPlist
        }

        let origName = nonEmpty(plist["CFBundleDisplayName"] as? String)
            ?? nonEmpty(plist["CFBundleName"] as? String)
            ?? appDir.deletingPathExtension().lastPathComponent
        let origBundleID = nonEmpty(plist["CFBundleIdentifier"] as? String) ?? "com.tsign.app"
        let origVersion = nonEmpty(plist["CFBundleShortVersionString"] as? String)
            ?? nonEmpty(plist["CFBundleVersion"] as? String)
            ?? "1.0"

        let targetName = options.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? origName : options.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        var targetBundleID = options.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? origBundleID : options.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)

        if options.ppqProtection {
            let cleanSuffix = options.ppqSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = cleanSuffix.isEmpty ? String(UUID().uuidString.prefix(6)).lowercased() : cleanSuffix
            if !targetBundleID.contains(".ppq.\(suffix)") {
                targetBundleID += ".ppq.\(suffix)"
            }
        } else if options.ppqRandomSuffix {
            let suffix = String(UUID().uuidString.prefix(6)).lowercased()
            if !targetBundleID.contains(".\(suffix)") {
                targetBundleID += ".\(suffix)"
            }
        }

        let trimmedVersion = options.version.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetVersion = trimmedVersion.isEmpty ? origVersion : trimmedVersion

        // CRITICAL: Sync nested PlugIns/*.appex and Watch/*.app bundle IDs whenever the main Bundle ID changes
        // so iOS installd never rejects the bundle due to mismatched extension identifier prefixes.
        if targetBundleID != origBundleID {
            rewriteNestedPluginBundleIDs(in: appDir, oldBundleID: origBundleID, newBundleID: targetBundleID)
        }

        // Sync localized *.lproj/InfoPlist.strings so renamed/cloned apps display the new name on Home Screen.
        if options.updateLocalizedDisplayNames && targetName != origName {
            patchLocalizedDisplayNames(in: appDir, newName: targetName)
        }

        plist["CFBundleDisplayName"] = targetName
        plist["CFBundleName"] = targetName
        plist["CFBundleIdentifier"] = targetBundleID
        plist["CFBundleShortVersionString"] = targetVersion
        if !trimmedVersion.isEmpty {
            plist["CFBundleVersion"] = targetVersion
        }

        if options.removeMinimumOSVersion {
            plist.removeValue(forKey: "MinimumOSVersion")
        } else if !options.minOSVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            plist["MinimumOSVersion"] = options.minOSVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if options.enableFileSharing {
            plist["UIFileSharingEnabled"] = true
            plist["LSSupportsOpeningDocumentsInPlace"] = true
        }
        if options.supportsDocumentBrowser {
            plist["UISupportsDocumentBrowser"] = true
        }
        if options.enableiPadSupport {
            plist["UIDeviceFamily"] = [1, 2]
        }
        if options.forceFullscreen {
            plist["UIRequiresFullScreen"] = true
        }
        if options.removeSupportedDevices {
            plist.removeValue(forKey: "UISupportedDevices")
        }
        if options.disableMinFrameDuration {
            plist["CADisableMinimumFrameDurationOnPhone"] = true
        }
        if options.enableGameMode {
            plist["GCSupportsGameMode"] = true
        }
        if options.forceEnableLiquidGlass {
            plist["UIDesignRequiresCompatibility"] = false
        } else if options.liquidGlassCompat {
            plist["UIDesignRequiresCompatibility"] = true
        }
        if options.allowArbitraryLoads {
            plist["NSAppTransportSecurity"] = ["NSAllowsArbitraryLoads": true]
        }

        switch options.appearanceOverride {
        case .automatic:
            break
        case .light:
            plist["UIUserInterfaceStyle"] = "Light"
        case .dark:
            plist["UIUserInterfaceStyle"] = "Dark"
        }

        // URL Schemes removal / override
        if options.removeURLSchemes {
            plist.removeValue(forKey: "CFBundleURLTypes")
        } else {
            let cleanSchemes = options.customURLSchemes
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !cleanSchemes.isEmpty {
                var existingTypes = (plist["CFBundleURLTypes"] as? [[String: Any]]) ?? []
                if existingTypes.isEmpty {
                    existingTypes = [[
                        "CFBundleURLName": targetBundleID,
                        "CFBundleURLSchemes": cleanSchemes
                    ]]
                } else {
                    existingTypes[0]["CFBundleURLSchemes"] = cleanSchemes
                }
                plist["CFBundleURLTypes"] = existingTypes
            }
        }

        // Interactive Custom Info.plist Entries
        for entry in options.customPlistEntries {
            let trimmedKey = entry.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            switch entry.valueType {
            case .string:
                plist[trimmedKey] = entry.stringValue
            case .bool:
                plist[trimmedKey] = entry.boolValue
            case .int:
                plist[trimmedKey] = entry.intValue
            }
        }

        // Custom Icon & Clone Badge Injection (proper @2x / @3x / ~ipad specs)
        let baseIconImage: UIImage? = {
            if let customData = options.customIconData, let img = UIImage(data: customData) {
                return img
            }
            if let badge = options.iconBadgeText?.trimmingCharacters(in: .whitespacesAndNewlines), !badge.isEmpty,
               let existingData = extractBestIconData(from: appDir, infoPlist: plist),
               let img = UIImage(data: existingData) {
                return img
            }
            return nil
        }()

        if let iconImage = baseIconImage {
            let finalImage: UIImage
            if let badge = options.iconBadgeText?.trimmingCharacters(in: .whitespacesAndNewlines), !badge.isEmpty {
                finalImage = renderBadgedIcon(baseImage: iconImage, badgeText: badge)
            } else {
                finalImage = iconImage
            }
            let specs: [(name: String, side: CGFloat)] = [
                ("TSignIcon60x60@2x.png", 120),
                ("TSignIcon60x60@3x.png", 180),
                ("TSignIcon76x76@2x~ipad.png", 152)
            ]
            var wroteAny = false
            for spec in specs {
                if let png = renderSquarePNG(image: finalImage, size: CGSize(width: spec.side, height: spec.side)) {
                    try png.write(to: appDir.appendingPathComponent(spec.name), options: .atomic)
                    wroteAny = true
                }
            }
            if wroteAny {
                // Omit CFBundleIconName when injecting loose PNG icons so SpringBoard uses CFBundleIconFiles
                // instead of looking for a non-existent icon set inside Assets.car (which causes blank white icons).
                plist["CFBundleIcons"] = [
                    "CFBundlePrimaryIcon": [
                        "CFBundleIconFiles": ["TSignIcon60x60"],
                        "UIPrerenderedIcon": false
                    ]
                ]
                plist["CFBundleIcons~ipad"] = [
                    "CFBundlePrimaryIcon": [
                        "CFBundleIconFiles": ["TSignIcon60x60", "TSignIcon76x76"],
                        "UIPrerenderedIcon": false
                    ]
                ]
                plist["CFBundleIconFiles"] = ["TSignIcon60x60@2x.png", "TSignIcon60x60@3x.png"]
                plist.removeValue(forKey: "CFBundleIconName")
            }
        }

        if options.removeWatchApp {
            try? fm.removeItem(at: appDir.appendingPathComponent("Watch"))
            try? fm.removeItem(at: appDir.appendingPathComponent("WatchKit"))
            try? fm.removeItem(at: appDir.appendingPathComponent("com.apple.WatchPlaceholder"))
        } else {
            // Remove broken Watch .app stubs missing Info.plist (prevents installd validation errors)
            let watchDir = appDir.appendingPathComponent("Watch")
            if let watchItems = try? fm.contentsOfDirectory(at: watchDir, includingPropertiesForKeys: nil) {
                for wApp in watchItems where wApp.pathExtension.lowercased() == "app" {
                    if !fm.fileExists(atPath: wApp.appendingPathComponent("Info.plist").path) {
                        try? fm.removeItem(at: wApp)
                    }
                }
            }
        }

        if options.removePlugIns {
            try? fm.removeItem(at: appDir.appendingPathComponent("PlugIns"))
            try? fm.removeItem(at: appDir.appendingPathComponent("Extensions"))
        } else if !options.removedPlugInNames.isEmpty {
            let pluginsDir = appDir.appendingPathComponent("PlugIns")
            for name in options.removedPlugInNames {
                try? fm.removeItem(at: pluginsDir.appendingPathComponent(name))
            }
        }

        let updatedData = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try updatedData.write(to: infoURL, options: .atomic)
        return (targetName, targetBundleID, targetVersion)
    }

    /// Replaces `oldBundleID` only when it matches the entire identifier or a dot-delimited prefix
    /// (preventing accidental substring corruption like `com.app` matching `com.apple.widget`).
    private static func replaceBundleIDPrefix(in value: String, oldBundleID: String, newBundleID: String) -> String {
        if value == oldBundleID {
            return newBundleID
        }
        if value.hasPrefix(oldBundleID + ".") {
            return newBundleID + String(value.dropFirst(oldBundleID.count))
        }
        return value
    }

    private static func replaceGroupBundleID(in value: String, oldBundleID: String, newBundleID: String) -> String {
        if value == "group.\(oldBundleID)" {
            return "group.\(newBundleID)"
        }
        if value.hasPrefix("group.\(oldBundleID).") {
            return "group.\(newBundleID)" + String(value.dropFirst(("group." + oldBundleID).count))
        }
        return replaceBundleIDPrefix(in: value, oldBundleID: oldBundleID, newBundleID: newBundleID)
    }

    /// Rewrites nested `.appex` and `.app` Info.plist bundle identifiers when main bundle ID changes.
    public static func rewriteNestedPluginBundleIDs(in appDir: URL, oldBundleID: String, newBundleID: String) {
        guard !oldBundleID.isEmpty, oldBundleID != newBundleID else { return }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: appDir, includingPropertiesForKeys: nil) else { return }

        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            guard ext == "appex" || ext == "app" else { continue }
            let infoURL = url.appendingPathComponent("Info.plist")
            guard let data = try? Data(contentsOf: infoURL),
                  var dict = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? [String: Any] else {
                continue
            }

            var changed = false
            if let oldVal = dict["CFBundleIdentifier"] as? String {
                let updated = replaceBundleIDPrefix(in: oldVal, oldBundleID: oldBundleID, newBundleID: newBundleID)
                if updated != oldVal {
                    dict["CFBundleIdentifier"] = updated
                    changed = true
                }
            }
            if let oldVal = dict["WKCompanionAppBundleIdentifier"] as? String {
                let updated = replaceBundleIDPrefix(in: oldVal, oldBundleID: oldBundleID, newBundleID: newBundleID)
                if updated != oldVal {
                    dict["WKCompanionAppBundleIdentifier"] = updated
                    changed = true
                }
            }
            if var extDict = dict["NSExtension"] as? [String: Any] {
                var extChanged = false
                if var attrs = extDict["NSExtensionAttributes"] as? [String: Any],
                   let oldVal = attrs["WKAppBundleIdentifier"] as? String {
                    let updated = replaceBundleIDPrefix(in: oldVal, oldBundleID: oldBundleID, newBundleID: newBundleID)
                    if updated != oldVal {
                        attrs["WKAppBundleIdentifier"] = updated
                        extDict["NSExtensionAttributes"] = attrs
                        extChanged = true
                    }
                }
                if let oldVal = extDict["NSExtensionFileProviderDocumentGroup"] as? String {
                    let updated = replaceGroupBundleID(in: oldVal, oldBundleID: oldBundleID, newBundleID: newBundleID)
                    if updated != oldVal {
                        extDict["NSExtensionFileProviderDocumentGroup"] = updated
                        extChanged = true
                    }
                }
                if extChanged {
                    dict["NSExtension"] = extDict
                    changed = true
                }
            }

            if changed, let out = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) {
                try? out.write(to: infoURL, options: .atomic)
            }
        }
    }

    /// Updates `CFBundleDisplayName` and `CFBundleName` across all `*.lproj/InfoPlist.strings`.
    public static func patchLocalizedDisplayNames(in appDir: URL, newName: String) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil) else { return }
        for entry in entries where entry.pathExtension.lowercased() == "lproj" {
            let stringsURL = entry.appendingPathComponent("InfoPlist.strings")
            guard fm.fileExists(atPath: stringsURL.path),
                  let dict = NSMutableDictionary(contentsOf: stringsURL) else { continue }
            dict["CFBundleDisplayName"] = newName
            if dict["CFBundleName"] != nil {
                dict["CFBundleName"] = newName
            }
            dict.write(to: stringsURL, atomically: true)
        }
    }

    /// Strips stale `_CodeSignature` folders (recursively across app, frameworks, and plugins) and legacy signing artifacts before re-signing.
    public static func cleanExistingSignatures(in appDir: URL) {
        let fm = FileManager.default
        for artifact in ["_CodeSignature", "embedded.mobileprovision", "com.apple.WatchPlaceholder", "SignedByEsign"] {
            try? fm.removeItem(at: appDir.appendingPathComponent(artifact))
        }
        guard let enumerator = fm.enumerator(at: appDir, includingPropertiesForKeys: nil) else { return }
        var toDelete: [URL] = []
        for case let url as URL in enumerator {
            if url.lastPathComponent == "_CodeSignature" || url.lastPathComponent == "embedded.mobileprovision" {
                toDelete.append(url)
                enumerator.skipDescendants()
            }
        }
        for target in toDelete {
            try? fm.removeItem(at: target)
        }
    }

    public static func renderBadgedIcon(baseImage: UIImage, badgeText: String) -> UIImage {
        let size = CGSize(width: 180, height: 180)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            baseImage.draw(in: CGRect(origin: .zero, size: size))
            let badgeRect = CGRect(x: size.width - 74, y: 12, width: 62, height: 42)
            let path = UIBezierPath(roundedRect: badgeRect, cornerRadius: 14)
            UIColor(red: 0.024, green: 0.714, blue: 0.831, alpha: 0.96).setFill()
            path.fill()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .heavy),
                .foregroundColor: UIColor.white
            ]
            let label = String(badgeText.prefix(4)) as NSString
            let textSize = label.size(withAttributes: attrs)
            let textOrigin = CGPoint(
                x: badgeRect.midX - textSize.width / 2,
                y: badgeRect.midY - textSize.height / 2
            )
            label.draw(at: textOrigin, withAttributes: attrs)
        }
    }

    private static func renderSquarePNG(image: UIImage, size: CGSize) -> Data? {
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return img.pngData()
    }

    // MARK: - Compression & File Manager Pro Helpers

    public static func compressDirectory(
        _ dirURL: URL,
        to destinationURL: URL,
        level: ZipCompressionLevel,
        shouldKeepParent: Bool = true
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        let method: CompressionMethod = (level == .none) ? .none : .deflate
        try fm.zipItem(at: dirURL, to: destinationURL, shouldKeepParent: shouldKeepParent, compressionMethod: method)
    }

    public static func formatHexDump(data: Data, maxBytes: Int = 65_536) -> String {
        let slice = data.prefix(maxBytes)
        var lines: [String] = []
        lines.reserveCapacity((slice.count + 15) / 16)

        var offset = 0
        while offset < slice.count {
            let end = min(offset + 16, slice.count)
            let chunk = slice[offset..<end]

            var hexPart = ""
            var asciiPart = ""
            for byte in chunk {
                hexPart += String(format: "%02X ", byte)
                asciiPart += (byte >= 32 && byte <= 126) ? String(UnicodeScalar(byte)) : "."
            }
            if chunk.count < 16 {
                hexPart += String(repeating: "   ", count: 16 - chunk.count)
            }
            lines.append(String(format: "%08X  %@ |%@|", offset, hexPart, asciiPart))
            offset += 16
        }
        if data.count > maxBytes {
            lines.append("... (\(data.count - maxBytes) more bytes truncated)")
        }
        return lines.joined(separator: "\n")
    }

    public static func readPlistAsXML(at url: URL) throws -> (xml: String, wasBinary: Bool) {
        let data = try Data(contentsOf: url)
        var format: PropertyListSerialization.PropertyListFormat = .xml
        let obj = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        let xmlData = try PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
        guard let xml = String(data: xmlData, encoding: .utf8) else {
            throw ArchiveError.invalidPlistXML
        }
        return (xml, format == .binary)
    }

    public static func writeXMLToPlist(_ xml: String, at url: URL, preserveBinary: Bool) throws {
        guard let xmlData = xml.data(using: .utf8),
              let obj = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) else {
            throw ArchiveError.invalidPlistXML
        }
        let targetFormat: PropertyListSerialization.PropertyListFormat = preserveBinary ? .binary : .xml
        let outData = try PropertyListSerialization.data(fromPropertyList: obj, format: targetFormat, options: 0)
        try outData.write(to: url, options: .atomic)
    }

    // MARK: - Debian .deb AR + GZIP/LZMA + TAR Unpacker

    public static func extractTweaksFromDeb(debURL: URL, into outputDir: URL) throws -> [URL] {
        let data = try Data(contentsOf: debURL)
        let magic = Data("!<arch>\n".utf8)
        guard data.starts(with: magic) else {
            throw ArchiveError.invalidDebArchive
        }

        var offset = magic.count
        var dataMemberName: String?
        var dataMemberPayload: Data?

        while offset + 60 <= data.count {
            let header = data[offset..<(offset + 60)]
            let nameRaw = String(data: header[offset..<(offset + 16)], encoding: .ascii) ?? ""
            let sizeRaw = String(data: header[(offset + 48)..<(offset + 58)], encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            let name = nameRaw.trimmingCharacters(in: CharacterSet(charactersIn: " /\n"))
            guard let memberSize = Int(sizeRaw), memberSize >= 0 else {
                throw ArchiveError.invalidDebArchive
            }
            let payloadStart = offset + 60
            let payloadEnd = min(data.count, payloadStart + memberSize)
            let payload = data[payloadStart..<payloadEnd]

            if name.hasPrefix("data.tar") {
                dataMemberName = name
                dataMemberPayload = Data(payload)
                break
            }
            offset = payloadStart + memberSize + (memberSize % 2)
        }

        guard let memberName = dataMemberName, let compressedData = dataMemberPayload else {
            throw ArchiveError.invalidDebArchive
        }

        let tarData: Data
        if memberName == "data.tar" {
            tarData = compressedData
        } else if memberName.hasSuffix(".gz") {
            tarData = try decompressGzip(compressedData)
        } else if memberName.hasSuffix(".xz") || memberName.hasSuffix(".lzma") {
            tarData = try decompressApple(compressedData, algorithm: COMPRESSION_LZMA)
        } else if memberName.hasSuffix(".zst") {
            throw ArchiveError.unsupportedDebCompression(".zst")
        } else {
            throw ArchiveError.unsupportedDebCompression(memberName)
        }

        return try extractDylibsAndFrameworksFromTar(tarData, into: outputDir)
    }

    private static func decompressGzip(_ data: Data) throws -> Data {
        guard data.count > 18, data[0] == 0x1f, data[1] == 0x8b else {
            throw ArchiveError.invalidDebArchive
        }
        let flags = data[3]
        var idx = 10
        if (flags & 0x04) != 0, idx + 2 <= data.count {
            let xlen = Int(data[idx]) | (Int(data[idx + 1]) << 8)
            idx += 2 + xlen
        }
        if (flags & 0x08) != 0 {
            while idx < data.count, data[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x10) != 0 {
            while idx < data.count, data[idx] != 0 { idx += 1 }
            idx += 1
        }
        if (flags & 0x02) != 0 { idx += 2 }
        guard idx < data.count - 8 else { throw ArchiveError.invalidDebArchive }
        let rawDeflate = data[idx..<(data.count - 8)]
        return try decompressApple(Data(rawDeflate), algorithm: COMPRESSION_ZLIB)
    }

    private static func decompressApple(_ compressed: Data, algorithm: compression_algorithm) throws -> Data {
        var output = Data()
        let bufferSize = 65_536
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { dstBuffer.deallocate() }

        try compressed.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return }
            var stream = compression_stream(
                dst_ptr: dstBuffer,
                dst_size: 0,
                src_ptr: srcBase,
                src_size: compressed.count,
                state: nil
            )
            let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, algorithm)
            guard initStatus != COMPRESSION_STATUS_ERROR else {
                throw ArchiveError.invalidDebArchive
            }
            defer { compression_stream_destroy(&stream) }

            while true {
                stream.dst_ptr = dstBuffer
                stream.dst_size = bufferSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    output.append(dstBuffer, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    break
                } else if status == COMPRESSION_STATUS_ERROR {
                    throw ArchiveError.invalidDebArchive
                }
            }
        }
        return output
    }

    private static func parsePAXPath(from data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            guard let spaceIdx = line.firstIndex(of: " ") else { continue }
            let kv = line[line.index(after: spaceIdx)...]
            if kv.hasPrefix("path=") {
                let val = String(kv.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "\0\r\n"))
                if !val.isEmpty { return val }
            }
        }
        return nil
    }

    private static func extractDylibsAndFrameworksFromTar(_ tar: Data, into outputDir: URL) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let canonicalOutputRoot = outputDir.standardizedFileURL.path
        var extracted: [URL] = []
        var offset = 0
        var nextLongPathOverride: String? = nil

        while offset + 512 <= tar.count {
            let block = tar[offset..<(offset + 512)]
            if block.allSatisfy({ $0 == 0 }) { break }

            let rawName = String(data: block[offset..<(offset + 100)], encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
            let rawPrefix = String(data: block[(offset + 345)..<(offset + 500)], encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
            let defaultPath = rawPrefix.isEmpty ? rawName : "\(rawPrefix)/\(rawName)"

            let sizeStr = String(data: block[(offset + 124)..<(offset + 136)], encoding: .ascii)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? "0"
            let size = Int(sizeStr, radix: 8) ?? 0
            let typeFlag = block[offset + 156]
            let contentStart = offset + 512
            let contentEnd = min(tar.count, contentStart + size)

            // Handle GNU LongLink ('L') and POSIX PAX extended header ('x') for paths > 100 bytes
            if typeFlag == 0x4C { // 'L' GNU long filename
                let rawLong = String(data: tar[contentStart..<contentEnd], encoding: .utf8)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0\r\n"))
                nextLongPathOverride = (rawLong?.isEmpty == false) ? rawLong : nil
                let paddedSize = ((size + 511) / 512) * 512
                offset = contentStart + paddedSize
                continue
            } else if typeFlag == 0x78 { // 'x' PAX extended header
                if let paxPath = parsePAXPath(from: Data(tar[contentStart..<contentEnd])) {
                    nextLongPathOverride = paxPath
                }
                let paddedSize = ((size + 511) / 512) * 512
                offset = contentStart + paddedSize
                continue
            }

            let fullPath = nextLongPathOverride ?? defaultPath
            nextLongPathOverride = nil

            if (typeFlag == 0x30 || typeFlag == 0) && size > 0 {
                // Reject path traversal components
                let rawComps = fullPath.split(separator: "/").map(String.init)
                if rawComps.contains("..") {
                    let paddedSize = ((size + 511) / 512) * 512
                    offset = contentStart + paddedSize
                    continue
                }
                let lower = fullPath.lowercased()
                if lower.hasSuffix(".dylib") || lower.contains(".framework/") || lower.contains(".bundle/") {
                    let fileName = URL(fileURLWithPath: fullPath).lastPathComponent
                    if lower.contains(".framework/") {
                        if let fwIdx = rawComps.firstIndex(where: { $0.lowercased().hasSuffix(".framework") }) {
                            let rel = rawComps[fwIdx...].joined(separator: "/")
                            let target = outputDir.appendingPathComponent(rel).standardizedFileURL
                            if target.path.hasPrefix(canonicalOutputRoot + "/") {
                                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try Data(tar[contentStart..<contentEnd]).write(to: target, options: .atomic)
                                let fwRoot = outputDir.appendingPathComponent(rawComps[fwIdx])
                                if !extracted.contains(fwRoot) {
                                    extracted.append(fwRoot)
                                }
                            }
                        }
                    } else if lower.contains(".bundle/") {
                        if let bIdx = rawComps.firstIndex(where: { $0.lowercased().hasSuffix(".bundle") }) {
                            let rel = rawComps[bIdx...].joined(separator: "/")
                            let target = outputDir.appendingPathComponent(rel).standardizedFileURL
                            if target.path.hasPrefix(canonicalOutputRoot + "/") {
                                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try Data(tar[contentStart..<contentEnd]).write(to: target, options: .atomic)
                                let bRoot = outputDir.appendingPathComponent(rawComps[bIdx])
                                if !extracted.contains(bRoot) {
                                    extracted.append(bRoot)
                                }
                            }
                        }
                    } else if !fileName.isEmpty && fileName != "." && fileName != ".." {
                        let target = outputDir.appendingPathComponent(fileName).standardizedFileURL
                        if target.path.hasPrefix(canonicalOutputRoot + "/") {
                            try Data(tar[contentStart..<contentEnd]).write(to: target, options: .atomic)
                            if !extracted.contains(target) {
                                extracted.append(target)
                            }
                        }
                    }
                }
            }

            let paddedSize = ((size + 511) / 512) * 512
            offset = contentStart + paddedSize
        }
        return extracted
    }
}
