// language: Swift, file: TSignCoreTests.swift, target: T-SignTests

import Foundation
import Security
import XCTest
@testable import T_Sign

final class TSignCoreTests: XCTestCase {
    func testSourceImportParserESignBase64AndMultiURL() {
        let urlsText = "https://apps.altstore.io\nhttps://wuxu1.github.io/wuxu-complete.json"
        let b64 = Data(urlsText.utf8).base64EncodedString()
        let parsed = SourceImportParser.parse("source[\(b64)]")
        XCTAssertEqual(parsed.urls.count, 2)
        XCTAssertEqual(parsed.urls[0], "https://apps.altstore.io")
        XCTAssertEqual(parsed.urls[1], "https://wuxu1.github.io/wuxu-complete.json")
    }

    func testSourceImportParserDeduplicatesAndInlineJSON() {
        let parsedURLs = SourceImportParser.parse("https://apps.altstore.io, https://APPS.ALTSTORE.IO https://ish.app/altstore.json")
        XCTAssertEqual(parsedURLs.urls, ["https://apps.altstore.io", "https://ish.app/altstore.json"])

        let jsonInput = #"{"name":"TestRepo","apps":[{"name":"Demo","bundleIdentifier":"com.test.demo","versions":[{"version":"1.0","downloadURL":"https://example.com/a.ipa"}]}]}"#
        let parsedJSON = SourceImportParser.parse(jsonInput)
        XCTAssertNotNil(parsedJSON.inlineRepoJSON)
        let decoded = SourceEngine.decodeRepoData(parsedJSON.inlineRepoJSON!, sourceID: UUID(), fallbackName: "Fallback", sourceURL: "https://example.com")
        XCTAssertEqual(decoded?.sourceName, "TestRepo")
        XCTAssertEqual(decoded?.apps.count, 1)
    }

    func testMobileProvisionParserExtractsMetadata() throws {
        let plistDict: [String: Any] = [
            "Name": "T-Sign Wildcard Dev",
            "TeamName": "T-Sign Studio",
            "TeamIdentifier": ["ABCDE12345"],
            "AppIDName": "Wildcard",
            "ExpirationDate": Date(timeIntervalSince1970: 1_900_000_000),
            "ProvisionedDevices": ["00008140-0011223344556677"],
            "Entitlements": ["application-identifier": "ABCDE12345.*"]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        var cmsWrapped = Data([0x30, 0x82, 0x01, 0x00])
        cmsWrapped.append(plistData)
        cmsWrapped.append(Data([0x00, 0x01, 0x02]))

        let parsed = try MobileProvisionParser.parse(data: cmsWrapped)
        XCTAssertEqual(parsed.name, "T-Sign Wildcard Dev")
        XCTAssertEqual(parsed.teamID, "ABCDE12345")
        XCTAssertTrue(parsed.isWildcard)
        XCTAssertEqual(parsed.provisionedDevices.count, 1)
    }

    func testArchiveAndDebToolPatchesInfoPlistAndParsesDebHeader() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let appDir = tmp.appendingPathComponent("Demo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appDir.appendingPathComponent("Watch"), withIntermediateDirectories: true)

        let origPlist: [String: Any] = [
            "CFBundleDisplayName": "Orig",
            "CFBundleIdentifier": "com.orig.app",
            "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "Demo",
            "UISupportedDevices": ["iPhone15,2"]
        ]
        let origData = try PropertyListSerialization.data(fromPropertyList: origPlist, format: .xml, options: 0)
        try origData.write(to: appDir.appendingPathComponent("Info.plist"))

        var opts = SigningOptions()
        opts.displayName = "T-Sign Patched"
        opts.bundleIdentifier = "com.tsign.patched"
        opts.ppqRandomSuffix = true
        opts.removeWatchApp = true
        opts.removeSupportedDevices = true
        opts.enableFileSharing = true

        let patched = try ArchiveAndDebTool.patchAppBundle(at: appDir, options: opts)
        XCTAssertEqual(patched.finalName, "T-Sign Patched")
        XCTAssertTrue(patched.finalBundleID.hasPrefix("com.tsign.patched."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: appDir.appendingPathComponent("Watch").path))

        // Verify .deb AR header parser handles uncompressed data.tar cleanly
        var tarBlock = Data(count: 1024)
        let nameBytes = Array("Library/MobileSubstrate/DynamicLibraries/test.dylib".utf8)
        tarBlock.replaceSubrange(0..<nameBytes.count, with: nameBytes)
        let sizeBytes = Array("00000000004\0".utf8)
        tarBlock.replaceSubrange(124..<(124 + sizeBytes.count), with: sizeBytes)
        tarBlock[156] = 0x30
        var payloadBlock = Data(count: 512)
        payloadBlock.replaceSubrange(0..<4, with: [0xCF, 0xFA, 0xED, 0xFE])
        tarBlock.append(payloadBlock)
        tarBlock.append(Data(count: 1024))

        var debData = Data("!<arch>\n".utf8)
        let arName = "data.tar        ".padding(toLength: 16, withPad: " ", startingAt: 0)
        let arMeta = "0           0     0     100644  "
        let arSize = String(tarBlock.count).padding(toLength: 10, withPad: " ", startingAt: 0)
        let arHeader = "\(arName)\(arMeta)\(arSize)`\n"
        XCTAssertEqual(arHeader.count, 60)
        debData.append(Data(arHeader.utf8))
        debData.append(tarBlock)

        let debURL = tmp.appendingPathComponent("test.deb")
        try debData.write(to: debURL)
        let outDir = tmp.appendingPathComponent("deb-out")
        let extracted = try ArchiveAndDebTool.extractTweaksFromDeb(debURL: debURL, into: outDir)
        XCTAssertEqual(extracted.count, 1)
        XCTAssertEqual(extracted.first?.lastPathComponent, "test.dylib")
    }

    @MainActor
    func testLocalOTAManifestAndBackloopIdentity() throws {
        let plistData = LocalOTAServer.buildManifestPlist(
            ipaURLString: "https://127-0-0-1.backloop.dev:8443/app.ipa",
            smallIconURLString: "https://127-0-0-1.backloop.dev:8443/icon-57.png",
            largeIconURLString: "https://127-0-0-1.backloop.dev:8443/icon-512.png",
            bundleIdentifier: "com.tsign.demo",
            version: "1.2.3",
            title: "Demo App"
        )
        let parsed = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        let items = parsed?["items"] as? [[String: Any]]
        XCTAssertEqual(items?.count, 1)
        XCTAssertNotNil(LocalOTAServer.loadBackloopIdentity())
    }
}
