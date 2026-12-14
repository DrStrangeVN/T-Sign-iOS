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

    // MARK: - IPA Import & Deep Bundle Inspection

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

        let staging = store.tempDir.appendingPathComponent("inspect-\(fileID.uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        try fm.unzipItem(at: destURL, to: staging)
        let appDir = try findPayloadApp(in: staging)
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
        let minOS = plist["MinimumOSVersion"] as? String

        let executableName = (plist["CFBundleExecutable"] as? String) ?? ""
        let execURL = appDir.appendingPathComponent(executableName)
        let dylibs: [String] = fm.fileExists(atPath: execURL.path) ? Zsign.listDylibs(appExecutable: execURL.path) : []

        let hasWatch = fm.fileExists(atPath: appDir.appendingPathComponent("Watch").path)
        let pluginsURL = appDir.appendingPathComponent("PlugIns")
        let pluginCount = (try? fm.contentsOfDirectory(atPath: pluginsURL.path).count) ?? 0

        var iconFileName: String? = nil
        if let iconData = extractBestIconData(from: appDir, infoPlist: plist) {
            let iconName = "\(fileID.uuidString).png"
            let iconOut = store.iconsDir.appendingPathComponent(iconName)
            try? iconData.write(to: iconOut, options: .atomic)
            iconFileName = iconName
        }

        let fileSize = Int64((try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let sha = sha256Hex(of: destURL)

        let item = LocalIPAItem(
            id: fileID,
            displayName: displayName,
            bundleIdentifier: bundleID,
            version: version,
            minOSVersion: minOS,
            fileSize: fileSize,
            iconFileName: iconFileName,
            ipaFileName: fileName,
            importedAt: Date(),
            isSigned: isSigned,
            signedWithCertName: signedWithCertName,
            injectedTweaks: injectedTweaks,
            dylibs: dylibs,
            entitlementsSummary: nil,
            hasWatchApp: hasWatch,
            pluginCount: pluginCount,
            sha256: sha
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
        var candidateNames: [String] = []

        if let icons = infoPlist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            candidateNames.append(contentsOf: files.reversed())
        }
        if let legacy = infoPlist["CFBundleIconFiles"] as? [String] {
            candidateNames.append(contentsOf: legacy.reversed())
        }
        if let single = infoPlist["CFBundleIconFile"] as? String {
            candidateNames.append(single)
        }
        candidateNames.append(contentsOf: ["AppIcon60x60@3x", "AppIcon60x60@2x", "AppIcon76x76@2x~ipad", "Icon-60@3x", "Icon"])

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

        let origName = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String) ?? appDir.deletingPathExtension().lastPathComponent
        let origBundleID = (plist["CFBundleIdentifier"] as? String) ?? "com.tsign.app"
        let origVersion = (plist["CFBundleShortVersionString"] as? String) ?? "1.0"

        let targetName = options.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? origName : options.displayName
        var targetBundleID = options.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? origBundleID : options.bundleIdentifier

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

        let targetVersion = options.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? origVersion : options.version

        plist["CFBundleDisplayName"] = targetName
        plist["CFBundleName"] = targetName
        plist["CFBundleIdentifier"] = targetBundleID
        plist["CFBundleShortVersionString"] = targetVersion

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
        if options.liquidGlassCompat {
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

        // URL Schemes injection/override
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

        // Custom Icon & Clone Badge Injection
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
            let iconFile = "TSignCustomIcon.png"
            if let png = renderSquarePNG(image: finalImage, size: CGSize(width: 180, height: 180)) {
                try png.write(to: appDir.appendingPathComponent(iconFile), options: .atomic)
                plist["CFBundleIcons"] = [
                    "CFBundlePrimaryIcon": [
                        "CFBundleIconFiles": [iconFile],
                        "UIPrerenderedIcon": false
                    ]
                ]
                plist["CFBundleIconFiles"] = [iconFile]
            }
        }

        if options.removeWatchApp {
            try? fm.removeItem(at: appDir.appendingPathComponent("Watch"))
            try? fm.removeItem(at: appDir.appendingPathComponent("com.apple.WatchPlaceholder"))
        }

        if options.removePlugIns {
            try? fm.removeItem(at: appDir.appendingPathComponent("PlugIns"))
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

    private static func extractDylibsAndFrameworksFromTar(_ tar: Data, into outputDir: URL) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
        var extracted: [URL] = []
        var offset = 0

        while offset + 512 <= tar.count {
            let block = tar[offset..<(offset + 512)]
            if block.allSatisfy({ $0 == 0 }) { break }

            let rawName = String(data: block[offset..<(offset + 100)], encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
            let rawPrefix = String(data: block[(offset + 345)..<(offset + 500)], encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
            let fullPath = rawPrefix.isEmpty ? rawName : "\(rawPrefix)/\(rawName)"

            let sizeStr = String(data: block[(offset + 124)..<(offset + 136)], encoding: .ascii)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? "0"
            let size = Int(sizeStr, radix: 8) ?? 0
            let typeFlag = block[offset + 156]
            let contentStart = offset + 512
            let contentEnd = min(tar.count, contentStart + size)

            if (typeFlag == 0x30 || typeFlag == 0) && size > 0 {
                let lower = fullPath.lowercased()
                if lower.hasSuffix(".dylib") || lower.contains(".framework/") {
                    let fileName = URL(fileURLWithPath: fullPath).lastPathComponent
                    if lower.contains(".framework/") {
                        let comps = fullPath.split(separator: "/")
                        if let fwIdx = comps.firstIndex(where: { $0.lowercased().hasSuffix(".framework") }) {
                            let rel = comps[fwIdx...].joined(separator: "/")
                            let target = outputDir.appendingPathComponent(rel)
                            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try Data(tar[contentStart..<contentEnd]).write(to: target, options: .atomic)
                            let fwRoot = outputDir.appendingPathComponent(String(comps[fwIdx]))
                            if !extracted.contains(fwRoot) {
                                extracted.append(fwRoot)
                            }
                        }
                    } else {
                        let target = outputDir.appendingPathComponent(fileName)
                        try Data(tar[contentStart..<contentEnd]).write(to: target, options: .atomic)
                        extracted.append(target)
                    }
                }
            }

            let paddedSize = ((size + 511) / 512) * 512
            offset = contentStart + paddedSize
        }
        return extracted
    }
}
