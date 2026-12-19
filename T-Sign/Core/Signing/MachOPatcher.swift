// language: Swift, file: MachOPatcher.swift, target: iOS 17+ / Swift 5.9

import Foundation

/// Pure-Swift, bounds-checked Mach-O binary patcher for iOS 26+ arm64e slice fixups,
/// SDK 26 Liquid Glass patching, and embedded entitlements extraction/merging.
public enum MachOPatcher {
    private static let mhMagic64: UInt32 = 0xFEEDFACF
    private static let fatMagicBE: UInt32 = 0xCAFEBABE
    private static let fatMagic64BE: UInt32 = 0xCAFEBABF
    private static let cpuTypeARM64: UInt32 = 0x0100000C
    private static let cpuSubtypeARM64E: UInt32 = 0x00000002
    private static let cpuSubtypeLib64: UInt32 = 0x80000000
    private static let lcCodeSignature: UInt32 = 0x0000001D
    private static let lcVersionMinIPhoneOS: UInt32 = 0x00000025
    private static let lcBuildVersion: UInt32 = 0x00000032
    private static let sdkVersion26_0_0: UInt32 = 0x001A0000
    private static let csMagicEmbeddedSignature: UInt32 = 0xFADE0CC0
    private static let csSlotEntitlements: UInt32 = 5

    // MARK: - Little / Big Endian Safe Reads & Writes

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64? {
        guard let hi = readUInt32BE(data, at: offset),
              let lo = readUInt32BE(data, at: offset + 4) else { return nil }
        return (UInt64(hi) << 32) | UInt64(lo)
    }

    private static func writeUInt32LE(_ value: UInt32, into data: inout Data, at offset: Int) {
        guard offset >= 0, offset + 4 <= data.count else { return }
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func writeUInt32BE(_ value: UInt32, into data: inout Data, at offset: Int) {
        guard offset >= 0, offset + 4 <= data.count else { return }
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    // MARK: - 1. Fix Legacy arm64e FAT Slices (iOS 26+ Crash Prevention)

    /// Fixes legacy arm64e slices (FAT32, FAT64, or thin 64-bit Mach-O) where
    /// `CPU_SUBTYPE_ARM64E` is missing `CPU_SUBTYPE_LIB64`, preventing dyld crashes on iOS 26+.
    @discardableResult
    public static func fixupARM64eSlice(at binaryURL: URL) -> Bool {
        guard var data = try? Data(contentsOf: binaryURL), data.count >= 28 else { return false }

        // Thin 64-bit Mach-O case
        if readUInt32LE(data, at: 0) == mhMagic64 {
            guard data.count >= 32,
                  let cputype = readUInt32LE(data, at: 4),
                  let cpusubtype = readUInt32LE(data, at: 8),
                  cputype == cpuTypeARM64 && cpusubtype == cpuSubtypeARM64E else {
                return false
            }
            let patchedSubtype = cpusubtype | cpuSubtypeLib64
            writeUInt32LE(patchedSubtype, into: &data, at: 8)
            try? data.write(to: binaryURL, options: .atomic)
            return true
        }

        guard let magicBE = readUInt32BE(data, at: 0),
              (magicBE == fatMagicBE || magicBE == fatMagic64BE),
              let nfat = readUInt32BE(data, at: 4), nfat > 0, nfat <= 16 else {
            return false
        }

        let is64 = (magicBE == fatMagic64BE)
        let stride = is64 ? 32 : 20
        var modified = false
        for i in 0..<Int(nfat) {
            let archOffset = 8 + i * stride
            guard archOffset + stride <= data.count,
                  let cputype = readUInt32BE(data, at: archOffset),
                  let cpusubtype = readUInt32BE(data, at: archOffset + 4) else {
                break
            }

            let sliceBase: Int
            if is64 {
                guard let off64 = readUInt64BE(data, at: archOffset + 8), off64 <= UInt64(data.count) else { continue }
                sliceBase = Int(off64)
            } else {
                guard let off32 = readUInt32BE(data, at: archOffset + 8) else { continue }
                sliceBase = Int(off32)
            }

            if cputype == cpuTypeARM64 && cpusubtype == cpuSubtypeARM64E {
                guard sliceBase + 32 <= data.count,
                      readUInt32LE(data, at: sliceBase) == mhMagic64,
                      let sliceSubtype = readUInt32LE(data, at: sliceBase + 8) else {
                    continue
                }
                let patchedSubtype = sliceSubtype | cpuSubtypeLib64
                writeUInt32LE(patchedSubtype, into: &data, at: sliceBase + 8)
                writeUInt32BE(patchedSubtype, into: &data, at: archOffset + 4)
                modified = true
            }
        }

        if modified {
            try? data.write(to: binaryURL, options: .atomic)
        }
        return modified
    }

    /// Recursively fixes legacy arm64e slices across all `.dylib` and `.framework` binaries inside an `.app` bundle.
    @discardableResult
    public static func fixupAllARM64eSlices(in appDir: URL) -> Int {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: appDir, includingPropertiesForKeys: nil) else { return 0 }
        var fixedCount = 0
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            if ext == "dylib" {
                if fixupARM64eSlice(at: url) { fixedCount += 1 }
            } else if ext == "framework" {
                let infoURL = url.appendingPathComponent("Info.plist")
                let binName: String
                if let infoData = try? Data(contentsOf: infoURL),
                   let plist = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any],
                   let exec = plist["CFBundleExecutable"] as? String, !exec.isEmpty {
                    binName = exec
                } else {
                    binName = url.deletingPathExtension().lastPathComponent
                }
                let execURL = url.appendingPathComponent(binName)
                if fm.fileExists(atPath: execURL.path), fixupARM64eSlice(at: execURL) {
                    fixedCount += 1
                }
            }
        }
        return fixedCount
    }

    // MARK: - 2. Patch LC_BUILD_VERSION to SDK 26.0 (Force Enable Liquid Glass)

    /// Patches `LC_BUILD_VERSION.sdk` to `26.0.0` (`0x001A0000`) on all 64-bit Mach-O slices.
    @discardableResult
    public static func patchSDKTo26(at binaryURL: URL) -> Bool {
        guard var data = try? Data(contentsOf: binaryURL), data.count >= 32 else { return false }
        let slices = locate64BitSlices(in: data)
        guard !slices.isEmpty else { return false }

        var modified = false
        for slice in slices {
            if patchSliceSDK26(in: &data, sliceOffset: slice.offset, sliceSize: slice.size) {
                modified = true
            }
        }
        if modified {
            try? data.write(to: binaryURL, options: .atomic)
        }
        return modified
    }

    private static func patchSliceSDK26(in data: inout Data, sliceOffset: Int, sliceSize: Int) -> Bool {
        guard sliceOffset >= 0, sliceOffset + 32 <= data.count, sliceSize >= 32 else { return false }
        guard readUInt32LE(data, at: sliceOffset) == mhMagic64,
              let ncmds = readUInt32LE(data, at: sliceOffset + 16),
              let sizeofcmds = readUInt32LE(data, at: sliceOffset + 20) else {
            return false
        }
        let cmdsStart = sliceOffset + 32
        let cmdsEnd = min(sliceOffset + sliceSize, cmdsStart + Int(sizeofcmds))
        var cursor = cmdsStart

        for _ in 0..<ncmds {
            guard cursor + 8 <= cmdsEnd,
                  let cmd = readUInt32LE(data, at: cursor),
                  let cmdsize = readUInt32LE(data, at: cursor + 4),
                  cmdsize >= 8,
                  cursor + Int(cmdsize) <= cmdsEnd else {
                break
            }
            // struct build_version_command { cmd(0), cmdsize(4), platform(8), minos(12), sdk(16), ntools(20) }
            if cmd == lcBuildVersion && cmdsize >= 24 {
                if let currentSDK = readUInt32LE(data, at: cursor + 16), currentSDK >= sdkVersion26_0_0 {
                    return false
                }
                writeUInt32LE(sdkVersion26_0_0, into: &data, at: cursor + 16)
                return true
            }
            // struct version_min_command { cmd(0), cmdsize(4), version(8), sdk(12) }
            if cmd == lcVersionMinIPhoneOS && cmdsize >= 16 {
                if let currentSDK = readUInt32LE(data, at: cursor + 12), currentSDK >= sdkVersion26_0_0 {
                    return false
                }
                writeUInt32LE(sdkVersion26_0_0, into: &data, at: cursor + 12)
                return true
            }
            cursor += Int(cmdsize)
        }
        return false
    }

    // MARK: - 3. Extract Embedded Mach-O Entitlements & Merge With Provisioning Profile

    /// Extracts embedded XML entitlements (`CSSLOT_ENTITLEMENTS`) from a signed Mach-O binary.
    public static func extractEmbeddedEntitlements(at binaryURL: URL) -> Data? {
        guard let data = try? Data(contentsOf: binaryURL), data.count >= 32 else { return nil }
        let slices = locate64BitSlices(in: data)
        guard let slice = slices.first else { return nil }

        guard let ncmds = readUInt32LE(data, at: slice.offset + 16),
              let sizeofcmds = readUInt32LE(data, at: slice.offset + 20) else {
            return nil
        }

        let cmdsStart = slice.offset + 32
        let cmdsEnd = min(slice.offset + slice.size, cmdsStart + Int(sizeofcmds))
        var cursor = cmdsStart
        var csOffset: Int?
        var csSize: Int?

        for _ in 0..<ncmds {
            guard cursor + 8 <= cmdsEnd,
                  let cmd = readUInt32LE(data, at: cursor),
                  let cmdsize = readUInt32LE(data, at: cursor + 4),
                  cmdsize >= 8,
                  cursor + Int(cmdsize) <= cmdsEnd else {
                break
            }
            if cmd == lcCodeSignature && cmdsize >= 16 {
                if let dataoff = readUInt32LE(data, at: cursor + 8),
                   let datasize = readUInt32LE(data, at: cursor + 12) {
                    csOffset = slice.offset + Int(dataoff)
                    csSize = Int(datasize)
                }
                break
            }
            cursor += Int(cmdsize)
        }

        guard let csStart = csOffset, let csLen = csSize,
              csStart >= 0, csLen >= 12, csStart + csLen <= data.count else {
            return nil
        }
        guard readUInt32BE(data, at: csStart) == csMagicEmbeddedSignature,
              let count = readUInt32BE(data, at: csStart + 8),
              Int(count) <= (csLen - 12) / 8 else {
            return nil
        }

        for i in 0..<Int(count) {
            let entryPos = csStart + 12 + i * 8
            guard let slotType = readUInt32BE(data, at: entryPos),
                  let blobRelOffset = readUInt32BE(data, at: entryPos + 4) else {
                continue
            }
            if slotType != csSlotEntitlements { continue }

            let blobStart = csStart + Int(blobRelOffset)
            guard blobStart + 8 <= csStart + csLen,
                  let blobLength = readUInt32BE(data, at: blobStart + 4),
                  blobLength > 8,
                  blobStart + Int(blobLength) <= csStart + csLen else {
                return nil
            }

            let rawPlist = data[(blobStart + 8)..<(blobStart + Int(blobLength))]
            guard let obj = try? PropertyListSerialization.propertyList(from: Data(rawPlist), options: [], format: nil) else {
                return nil
            }
            return try? PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
        }
        return nil
    }

    /// Merges the signing provisioning profile's base entitlements with the target binary's
    /// `keychain-access-groups` (rewriting 10-char Team ID prefixes) and expands wildcards.
    public static func mergeEntitlements(
        binaryEntitlementsXML: Data,
        provisionEntitlements: [String: Any],
        teamID: String,
        bundleID: String
    ) throws -> Data {
        let binaryDict = (try? PropertyListSerialization.propertyList(
            from: binaryEntitlementsXML,
            options: [],
            format: nil
        )) as? [String: Any] ?? [:]

        func matchesAllowedPattern(_ candidate: String, allowedPatterns: [String]) -> Bool {
            for pattern in allowedPatterns {
                if pattern == "*" || pattern == candidate { return true }
                if pattern.hasSuffix(".*") {
                    let prefix = String(pattern.dropLast(1)) // keeps trailing "."
                    if candidate.hasPrefix(prefix) && candidate.count > prefix.count {
                        return true
                    }
                }
            }
            return false
        }

        func isWildcardTemplate(_ value: String) -> Bool {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed == "*" || trimmed.hasSuffix(".*")
        }

        let concreteAppID: String = {
            if !teamID.isEmpty && !bundleID.isEmpty {
                return "\(teamID).\(bundleID)"
            }
            if let existing = provisionEntitlements["application-identifier"] as? String,
               !existing.isEmpty,
               !isWildcardTemplate(existing) {
                return existing
            }
            return ""
        }()

        var merged: [String: Any] = [:]
        for (key, value) in provisionEntitlements {
            if key == "com.apple.developer.system-extension.install" {
                continue
            } else if key == "com.apple.developer.in-app-payments",
                      let arr = value as? [Any], arr.isEmpty {
                continue
            } else if key == "com.apple.developer.ClassKit-environment" ||
                      key == "com.apple.developer.devicecheck.appattest-environment" {
                if let arr = value as? [String] {
                    if let prod = arr.first(where: { $0 == "production" }) ?? arr.first(where: { !$0.isEmpty }) {
                        merged[key] = prod
                    }
                    continue
                }
                merged[key] = value
            } else if key == "com.apple.developer.associated-domains" {
                // Wildcard "*" associated-domains template in provisioning profiles must NOT be embedded verbatim into binary entitlements.
                if let str = value as? String, isWildcardTemplate(str) {
                    continue
                }
                if let arr = value as? [String] {
                    let concrete = arr.filter { !isWildcardTemplate($0) }
                    if !concrete.isEmpty { merged[key] = concrete }
                    continue
                }
                merged[key] = value
            } else if key == "application-identifier" || key == "com.apple.developer.ubiquity-kvstore-identifier" {
                if let str = value as? String, isWildcardTemplate(str) {
                    if !concreteAppID.isEmpty {
                        merged[key] = concreteAppID
                    }
                } else {
                    merged[key] = value
                }
            } else if key == "keychain-access-groups", let arr = value as? [String] {
                var cleanGroups: [String] = []
                for entry in arr {
                    let resolved: String?
                    if isWildcardTemplate(entry) {
                        resolved = (entry != "*" && !concreteAppID.isEmpty) ? concreteAppID : nil
                    } else {
                        resolved = entry
                    }
                    if let resolved, !cleanGroups.contains(resolved) {
                        cleanGroups.append(resolved)
                    }
                }
                if !cleanGroups.isEmpty {
                    merged[key] = cleanGroups
                }
            } else if let arr = value as? [String], arr.contains(where: { isWildcardTemplate($0) }) {
                // Strip wildcard templates (e.g. ["*"], ["HH34UVC32L.*"]) instead of embedding invalid wildcards.
                let concrete = arr.filter { !isWildcardTemplate($0) }
                if !concrete.isEmpty {
                    merged[key] = concrete
                }
            } else if let str = value as? String, isWildcardTemplate(str) {
                continue
            } else {
                merged[key] = value
            }
        }

        if let binaryGroups = binaryDict["keychain-access-groups"] as? [String], !teamID.isEmpty {
            let allowedProvGroups = (provisionEntitlements["keychain-access-groups"] as? [String]) ?? []
            let teamPrefixRegex = try NSRegularExpression(pattern: #"^[A-Z0-9]{10}\."#)
            var rewritten: [String] = []
            var seen = Set<String>()

            if !bundleID.isEmpty {
                let mainGroup = "\(teamID).\(bundleID)"
                if allowedProvGroups.isEmpty || matchesAllowedPattern(mainGroup, allowedPatterns: allowedProvGroups) {
                    if seen.insert(mainGroup).inserted {
                        rewritten.append(mainGroup)
                    }
                }
            }

            for group in binaryGroups {
                let nsRange = NSRange(location: 0, length: group.utf16.count)
                guard teamPrefixRegex.firstMatch(in: group, options: [], range: nsRange) != nil,
                      group.count > 11 else { continue }
                let suffix = String(group.dropFirst(11))
                let nextGroup = "\(teamID).\(suffix)"
                // Only add rewritten keychain groups that the signing provisioning profile actually permits!
                if !allowedProvGroups.isEmpty && !matchesAllowedPattern(nextGroup, allowedPatterns: allowedProvGroups) {
                    continue
                }
                if seen.insert(nextGroup).inserted {
                    rewritten.append(nextGroup)
                }
            }
            if !rewritten.isEmpty {
                merged["keychain-access-groups"] = rewritten
            }
        }

        return try PropertyListSerialization.data(fromPropertyList: merged, format: .xml, options: 0)
    }

    // MARK: - Slice Locator

    private struct SliceRange {
        let offset: Int
        let size: Int
    }

    private static func locate64BitSlices(in data: Data) -> [SliceRange] {
        guard data.count >= 32 else { return [] }
        if readUInt32LE(data, at: 0) == mhMagic64 {
            return [SliceRange(offset: 0, size: data.count)]
        }

        guard let beMagic = readUInt32BE(data, at: 0) else { return [] }
        if beMagic == fatMagicBE || beMagic == fatMagic64BE {
            let is64 = (beMagic == fatMagic64BE)
            guard let nfat = readUInt32BE(data, at: 4), nfat > 0, nfat <= 16 else { return [] }
            let stride = is64 ? 32 : 20
            var slices: [SliceRange] = []
            for i in 0..<Int(nfat) {
                let pos = 8 + i * stride
                guard pos + stride <= data.count else { break }
                let off: Int
                let sz: Int
                if is64 {
                    guard let o = readUInt64BE(data, at: pos + 8),
                          let s = readUInt64BE(data, at: pos + 16),
                          o <= UInt64(data.count), s <= UInt64(data.count) - o else { continue }
                    off = Int(o)
                    sz = Int(s)
                } else {
                    guard let o = readUInt32BE(data, at: pos + 8),
                          let s = readUInt32BE(data, at: pos + 12),
                          Int(o) <= data.count, Int(s) <= data.count - Int(o) else { continue }
                    off = Int(o)
                    sz = Int(s)
                }
                if readUInt32LE(data, at: off) == mhMagic64 {
                    slices.append(SliceRange(offset: off, size: sz))
                }
            }
            return slices
        }
        return []
    }
}
