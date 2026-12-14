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
        }
    }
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

    // MARK: - IPA Import & Inspection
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
        if options.ppqRandomSuffix {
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

        if !options.minOSVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            plist["MinimumOSVersion"] = options.minOSVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if options.enableFileSharing {
            plist["UIFileSharingEnabled"] = true
            plist["LSSupportsOpeningDocumentsInPlace"] = true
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

        // Custom Icon Injection
        if let iconData = options.customIconData, let image = UIImage(data: iconData) {
            let iconFile = "TSignCustomIcon.png"
            let scaled = renderSquarePNG(image: image, size: CGSize(width: 180, height: 180))
            if let png = scaled {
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
            let watchDir = appDir.appendingPathComponent("Watch")
            let watchKitDir = appDir.appendingPathComponent("com.apple.WatchPlaceholder")
            try? fm.removeItem(at: watchDir)
            try? fm.removeItem(at: watchKitDir)
        }

        if options.removePlugIns {
            let pluginsDir = appDir.appendingPathComponent("PlugIns")
            try? fm.removeItem(at: pluginsDir)
        }

        let updatedData = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try updatedData.write(to: infoURL, options: .atomic)
        return (targetName, targetBundleID, targetVersion)
    }

    private static func renderSquarePNG(image: UIImage, size: CGSize) -> Data? {
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return img.pngData()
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
        // Strip 10-byte RFC1952 gzip header (plus optional FEXTRA/FNAME/FCOMMENT/FHCRC) and pass raw deflate to COMPRESSION_ZLIB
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
