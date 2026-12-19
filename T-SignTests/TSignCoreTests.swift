// language: Swift, file: TSignCoreTests.swift, target: T-SignTests

import Foundation
import Network
import Security
import UIKit
import UniformTypeIdentifiers
import XCTest
import zlib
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

    func testSemVerAndAppUpdateParsers() throws {
        XCTAssertTrue(SemVer.isNewer(remote: "2.0.0", than: "1.0.0"))
        XCTAssertTrue(SemVer.isNewer(remote: "v2.0.1", than: "2.0.0"))
        XCTAssertFalse(SemVer.isNewer(remote: "2.0.0", than: "2.0.0"))
        XCTAssertEqual(SemVer.compare("2.10.0", "2.2.0"), .orderedDescending)

        let ghJSON = #"""
        {
          "tag_name": "v2.1.0",
          "name": "T-Sign 2.1.0",
          "body": "OTA auto-updater",
          "published_at": "2026-12-14T10:00:00Z",
          "assets": [
            {
              "name": "T-Sign-2.1.0.ipa",
              "browser_download_url": "https://github.com/DrStrangeVN/T-Sign-iOS/releases/download/v2.1.0/T-Sign-2.1.0.ipa",
              "size": 5242880
            }
          ]
        }
        """#
        let ghRelease = try AppUpdateManager.parseGitHubReleaseJSON(Data(ghJSON.utf8))
        XCTAssertEqual(ghRelease.version, "2.1.0")
        XCTAssertEqual(ghRelease.downloadURL.absoluteString, "https://github.com/DrStrangeVN/T-Sign-iOS/releases/download/v2.1.0/T-Sign-2.1.0.ipa")
        XCTAssertEqual(ghRelease.fileSize, 5242880)

        let repoJSON = #"""
        {
          "name": "T-Sign Official",
          "apps": [
            {
              "name": "T-Sign",
              "bundleIdentifier": "com.tsign.ios",
              "versions": [
                {
                  "version": "2.2.0",
                  "downloadURL": "https://example.com/T-Sign-2.2.0.ipa",
                  "size": 6000000,
                  "localizedDescription": "Hotfix release"
                }
              ]
            }
          ]
        }
        """#
        let fallbackRelease = try AppUpdateManager.parseRepoFallbackJSON(Data(repoJSON.utf8))
        XCTAssertEqual(fallbackRelease?.version, "2.2.0")
        XCTAssertEqual(fallbackRelease?.downloadURL.absoluteString, "https://example.com/T-Sign-2.2.0.ipa")
    }

    func testPatchAppBundleV2Options() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-v2patch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let appDir = tmp.appendingPathComponent("V2Demo.app", isDirectory: true)
        let plugInsDir = appDir.appendingPathComponent("PlugIns", isDirectory: true)
        try FileManager.default.createDirectory(at: plugInsDir.appendingPathComponent("Widget.appex"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plugInsDir.appendingPathComponent("Share.appex"), withIntermediateDirectories: true)

        let origPlist: [String: Any] = [
            "CFBundleDisplayName": "V2Demo",
            "CFBundleIdentifier": "com.demo.v2",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleExecutable": "V2Demo",
            "MinimumOSVersion": "16.0"
        ]
        let origData = try PropertyListSerialization.data(fromPropertyList: origPlist, format: .xml, options: 0)
        try origData.write(to: appDir.appendingPathComponent("Info.plist"))

        var opts = SigningOptions()
        opts.ppqProtection = true
        opts.ppqSuffix = "clone2"
        opts.appearanceOverride = .dark
        opts.liquidGlassCompat = true
        opts.supportsDocumentBrowser = true
        opts.allowArbitraryLoads = true
        opts.removeMinimumOSVersion = true
        opts.customURLSchemes = ["tsign-custom", "myschema"]
        opts.removedPlugInNames = ["Widget.appex"]
        opts.customPlistEntries = [
            PlistCustomEntry(key: "CustomFlag", valueType: .bool, boolValue: true),
            PlistCustomEntry(key: "CustomCount", valueType: .int, intValue: 42),
            PlistCustomEntry(key: "CustomTag", valueType: .string, stringValue: "T-SignV2")
        ]

        let result = try ArchiveAndDebTool.patchAppBundle(at: appDir, options: opts)
        XCTAssertEqual(result.finalBundleID, "com.demo.v2.ppq.clone2")
        XCTAssertFalse(FileManager.default.fileExists(atPath: plugInsDir.appendingPathComponent("Widget.appex").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plugInsDir.appendingPathComponent("Share.appex").path))

        let updatedData = try Data(contentsOf: appDir.appendingPathComponent("Info.plist"))
        let updatedPlist = try XCTUnwrap(PropertyListSerialization.propertyList(from: updatedData, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(updatedPlist["UIUserInterfaceStyle"] as? String, "Dark")
        XCTAssertEqual(updatedPlist["UIDesignRequiresCompatibility"] as? Bool, true)
        XCTAssertEqual(updatedPlist["UISupportsDocumentBrowser"] as? Bool, true)
        XCTAssertNil(updatedPlist["MinimumOSVersion"])
        XCTAssertEqual((updatedPlist["NSAppTransportSecurity"] as? [String: Any])?["NSAllowsArbitraryLoads"] as? Bool, true)
        XCTAssertEqual(updatedPlist["CustomFlag"] as? Bool, true)
        XCTAssertEqual(updatedPlist["CustomCount"] as? Int, 42)
        XCTAssertEqual(updatedPlist["CustomTag"] as? String, "T-SignV2")
        let urlTypes = try XCTUnwrap(updatedPlist["CFBundleURLTypes"] as? [[String: Any]])
        let allSchemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertTrue(allSchemes.contains("tsign-custom"))
        XCTAssertTrue(allSchemes.contains("myschema"))
    }

    func testPlistXMLRoundTripAndHexDump() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-plist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let plistURL = tmp.appendingPathComponent("sample.plist")
        let initial: [String: Any] = ["AppName": "TSign", "Build": 2, "Enabled": true]
        let binData = try PropertyListSerialization.data(fromPropertyList: initial, format: .binary, options: 0)
        try binData.write(to: plistURL)

        let readBack = try ArchiveAndDebTool.readPlistAsXML(at: plistURL)
        XCTAssertTrue(readBack.wasBinary)
        XCTAssertTrue(readBack.xml.contains("<string>TSign</string>"))

        let editedXML = readBack.xml.replacingOccurrences(of: "<string>TSign</string>", with: "<string>TSign200</string>")
        try ArchiveAndDebTool.writeXMLToPlist(editedXML, at: plistURL, preserveBinary: true)

        let reloadedData = try Data(contentsOf: plistURL)
        var detectedFormat: PropertyListSerialization.PropertyListFormat = .xml
        let reloaded = try XCTUnwrap(PropertyListSerialization.propertyList(from: reloadedData, options: [], format: &detectedFormat) as? [String: Any])
        XCTAssertEqual(detectedFormat, .binary)
        XCTAssertEqual(reloaded["AppName"] as? String, "TSign200")

        let sampleBytes = Data([0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0xFF, 0x0A])
        let hex = ArchiveAndDebTool.formatHexDump(data: sampleBytes)
        XCTAssertTrue(hex.contains("00000000"))
        XCTAssertTrue(hex.contains("48 65 6c 6c") || hex.contains("48 65 6C 6C"))
        XCTAssertTrue(hex.contains("Hello"))
    }

    func testSourceEngineMatchAppUpdates() throws {
        let localItem = LocalIPAItem(
            displayName: "Delta",
            bundleIdentifier: "com.rileytestut.Delta",
            version: "1.5.0",
            minOSVersion: "14.0",
            fileSize: 12_000_000,
            ipaFileName: "Delta.ipa"
        )
        let storeApp = StoreApp(
            name: "Delta",
            bundleIdentifier: "com.rileytestut.Delta",
            developerName: "Riley Testut",
            subtitle: "Emulator",
            localizedDescription: "Multi-system emulator",
            iconURL: nil,
            tintColor: nil,
            category: "Games",
            screenshotURLs: [],
            versions: [
                StoreAppVersion(
                    version: "1.6.1",
                    date: nil,
                    localizedDescription: nil,
                    downloadURL: "https://example.com/Delta-1.6.1.ipa",
                    size: 14_000_000,
                    minOSVersion: "14.0",
                    sha256: nil
                )
            ],
            sourceName: "AltStore",
            sourceURL: "https://apps.altstore.io"
        )

        let updates = SourceEngine.matchAppUpdates(localIPAs: [localItem], catalog: [storeApp])
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates.first?.localIPA.id, localItem.id)
        XCTAssertEqual(updates.first?.latestVersion, "1.6.1")
    }

    func testDiscoverCertPackFiles() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-certpack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let sub = tmp.appendingPathComponent("AppleCertPack", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data([0x30, 0x82]).write(to: sub.appendingPathComponent("dev.p12"))
        try Data("CMS".utf8).write(to: sub.appendingPathComponent("dev.mobileprovision"))
        try "secret-pass-123\n".write(to: sub.appendingPathComponent("password.txt"), atomically: true, encoding: .utf8)

        let discovered = try MobileProvisionParser.discoverCertPackFiles(in: tmp)
        XCTAssertEqual(discovered.p12URL.lastPathComponent, "dev.p12")
        XCTAssertEqual(discovered.provisionURL.lastPathComponent, "dev.mobileprovision")
        XCTAssertEqual(discovered.discoveredPassword, "secret-pass-123")
    }

    func testDocumentPickerAllowedTypesCoversCertsAndArchives() {
        let certTypes = TSignDocumentPicker.certificateFiles
        XCTAssertTrue(certTypes.contains(.item))
        XCTAssertTrue(certTypes.contains(.data))
        XCTAssertTrue(certTypes.contains(.zip))
        XCTAssertTrue(certTypes.contains(.pkcs12))
        if let p12Type = UTType(filenameExtension: "p12") {
            XCTAssertTrue(certTypes.contains(p12Type))
        }
        if let provType = UTType(filenameExtension: "mobileprovision") {
            XCTAssertTrue(certTypes.contains(provType))
        }
        if let ksignType = UTType(filenameExtension: "ksign") {
            XCTAssertTrue(certTypes.contains(ksignType))
        }

        let allTypes = TSignDocumentPicker.allFiles
        if let ipaType = UTType(filenameExtension: "ipa") {
            XCTAssertTrue(allTypes.contains(ipaType))
        }
        if let debType = UTType(filenameExtension: "deb") {
            XCTAssertTrue(allTypes.contains(debType))
        }
    }

    @MainActor
    func testExtractCertPackToStagingIgnoresMacOSXAndFindsNestedCert() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-zipcert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let packSource = tmp.appendingPathComponent("CertBundle", isDirectory: true)
        let macosxDir = packSource.appendingPathComponent("__MACOSX/CertBundle", isDirectory: true)
        let nestedDir = packSource.appendingPathComponent("Nested/Certs", isDirectory: true)
        try FileManager.default.createDirectory(at: macosxDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        try Data([0x00]).write(to: macosxDir.appendingPathComponent("._real.p12"))
        try Data([0x30, 0x82]).write(to: nestedDir.appendingPathComponent("real.p12"))
        try Data("CMS".utf8).write(to: nestedDir.appendingPathComponent("real.mobileprovision"))
        try "pass123".write(to: nestedDir.appendingPathComponent("pass.txt"), atomically: true, encoding: .utf8)

        let zipURL = tmp.appendingPathComponent("certpack.zip")
        try ArchiveAndDebTool.compressDirectory(packSource, to: zipURL, level: .fast, shouldKeepParent: true)

        let extracted = try MobileProvisionParser.extractCertificatePackToStaging(from: zipURL, into: WorkspaceStore.shared)
        defer { try? FileManager.default.removeItem(at: extracted.stagingDir) }
        XCTAssertEqual(extracted.pack.p12URL.lastPathComponent, "real.p12")
        XCTAssertEqual(extracted.pack.provisionURL.lastPathComponent, "real.mobileprovision")
        XCTAssertEqual(extracted.pack.discoveredPassword, "pass123")
    }

    func testExtractPasswordCandidatesHandlesLabeledPassTxt() {
        let labeled = "Password: 1\n"
        XCTAssertEqual(MobileProvisionParser.extractPasswordCandidates(from: labeled).first, "1")

        let localized = "Mật khẩu: applep12.com\n"
        XCTAssertEqual(MobileProvisionParser.extractPasswordCandidates(from: localized).first, "applep12.com")

        let quoted = "pw = \"123456\"\n"
        XCTAssertEqual(MobileProvisionParser.extractPasswordCandidates(from: quoted).first, "123456")
    }

    func testOpenSSLValidateP12SupportsPBES2SHA256() throws {
        let p12Data = try XCTUnwrap(
            MobileProvisionParser._createPBES2PKCS12ForTesting(commonName: "T-Sign PBES2 Test", password: "1")
        )
        let subject = try MobileProvisionParser.validateP12(data: p12Data, password: "1")
        XCTAssertEqual(subject, "T-Sign PBES2 Test")

        XCTAssertThrowsError(try MobileProvisionParser.validateP12(data: p12Data, password: "wrong-password")) { error in
            guard case CertImportError.invalidP12PasswordOrFormat = error else {
                XCTFail("Expected invalidP12PasswordOrFormat, got \(error)")
                return
            }
        }
    }

    @MainActor
    func testRealCertZipFromEnvIfProvided() throws {
        guard let zipPath = ProcessInfo.processInfo.environment["TSIGN_REAL_CERT_ZIP"], !zipPath.isEmpty else {
            return
        }
        let zipURL = URL(fileURLWithPath: zipPath)
        guard FileManager.default.fileExists(atPath: zipURL.path) else {
            XCTFail("Missing file at TSIGN_REAL_CERT_ZIP=\(zipPath)")
            return
        }
        let store = WorkspaceStore.shared
        let record = try MobileProvisionParser.importCertificatePack(from: zipURL, into: store)
        XCTAssertEqual(record.password, "1")
        XCTAssertTrue(record.name.contains("Jiangxi Jiameng"), "Unexpected cert name: \(record.name)")
        store.deleteCertificate(record)
    }

    func testShareDeepLinkParserHandlesShareImportOpenURLAndRepoURL() throws {
        let shareURL = try XCTUnwrap(URL(string: "tsign://share-import?port=51234&token=abc123&mode=install&count=2"))
        XCTAssertEqual(
            ShareDeepLinkParser.parse(shareURL),
            .shareImport(port: 51234, token: "abc123", mode: .install, expectedCount: 2)
        )

        let badShareURL = try XCTUnwrap(URL(string: "tsign://share-import?port=0&token="))
        XCTAssertNil(ShareDeepLinkParser.parse(badShareURL))

        let openIPAURL = try XCTUnwrap(URL(string: "tsign://open-url?url=https%3A%2F%2Fexample.com%2Fapp.ipa&mode=studio"))
        XCTAssertEqual(
            ShareDeepLinkParser.parse(openIPAURL),
            .openURL(targetURL: URL(string: "https://example.com/app.ipa")!, mode: .studio)
        )

        let repoURL = try XCTUnwrap(URL(string: "tsign://source?url=https%3A%2F%2Fexample.com%2Frepo.json"))
        XCTAssertEqual(
            ShareDeepLinkParser.parse(repoURL),
            .addSource(rawSourceURL: "https://example.com/repo.json")
        )
    }

    func testShareLoopbackServerStreamsFilesRejectsBadTokenAndSignalsDone() async throws {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-test-\(UUID().uuidString).ipa")
        let payload = Data("TSIGN-SHARE-PAYLOAD-0123456789".utf8)
        try payload.write(to: tmpFile)
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let server = ShareLoopbackHTTPServer(fileURLs: [tmpFile], token: "secret-tok")
        let doneExp = expectation(description: "done signal received")

        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            server.start(
                onReady: { result in
                    cont.resume(with: result)
                },
                onDone: {
                    doneExp.fulfill()
                }
            )
        }
        defer { server.stop() }

        let session = URLSession(configuration: .ephemeral)
        let manifestURL = URL(string: "http://127.0.0.1:\(port)/manifest?token=secret-tok")!
        let (manifestData, manifestResp) = try await session.data(from: manifestURL)
        XCTAssertEqual((manifestResp as? HTTPURLResponse)?.statusCode, 200)
        let descriptors = try JSONDecoder().decode([ShareTransferFileDescriptor].self, from: manifestData)
        XCTAssertEqual(descriptors.count, 1)
        XCTAssertEqual(descriptors.first?.name, tmpFile.lastPathComponent)
        XCTAssertEqual(descriptors.first?.size, Int64(payload.count))

        let badTokenURL = URL(string: "http://127.0.0.1:\(port)/file/0?token=wrong")!
        let (_, badResp) = try await session.data(from: badTokenURL)
        XCTAssertEqual((badResp as? HTTPURLResponse)?.statusCode, 403)

        let fileURL = URL(string: "http://127.0.0.1:\(port)/file/0?token=secret-tok")!
        let (fileData, fileResp) = try await session.data(from: fileURL)
        XCTAssertEqual((fileResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(fileData, payload)

        let doneURL = URL(string: "http://127.0.0.1:\(port)/done?token=secret-tok")!
        let (_, doneResp) = try await session.data(from: doneURL)
        XCTAssertEqual((doneResp as? HTTPURLResponse)?.statusCode, 200)
        await fulfillment(of: [doneExp], timeout: 2.0)
    }

    func testInfoPlistOpenInAndDocumentTypesConfiguration() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(info["LSSupportsOpeningDocumentsInPlace"] as? Bool, false)

        let docTypes = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        XCTAssertFalse(docTypes.isEmpty)
        for doc in docTypes {
            let rank = doc["LSHandlerRank"] as? String
            XCTAssertEqual(rank, "Default", "Expected LSHandlerRank=Default in \(doc["CFBundleTypeName"] ?? "unknown")")
        }

        let exportedUTIs = try XCTUnwrap(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        let hasTipa = exportedUTIs.contains { ($0["UTTypeIdentifier"] as? String) == "com.tsign.ios.tipa" }
        XCTAssertTrue(hasTipa, "Missing exported com.tsign.ios.tipa UTI")
    }

    // MARK: - v2.3.0 Comprehensive Regression & Upgrade Tests

    func testLocalOTADomainSanitizationAndSemiLocalITMSURL() throws {
        XCTAssertEqual(LocalOTAServer.sanitizeLoopbackDomain("*.backloop.dev"), "backloop.dev")
        XCTAssertEqual(LocalOTAServer.sanitizeLoopbackDomain("  *.*.example.org \n"), "example.org")
        XCTAssertEqual(LocalOTAServer.buildLoopbackHost(from: "*.backloop.dev"), "127-0-0-1.backloop.dev")
        XCTAssertFalse(LocalOTAServer.buildLoopbackHost(from: "*.backloop.dev").contains("*"))
        XCTAssertEqual(
            LocalOTAServer.buildLoopbackHost(from: "*.backloop.dev", ipAddress: "192.168.1.42"),
            "192-168-1-42.backloop.dev"
        )

        let manifestURL = LocalOTAServer.buildSemiLocalManifestURLString(
            bundleIdentifier: "com.tsign.demo",
            title: "Demo & Test App",
            version: "2.3.0",
            payloadHTTPURLString: "http://127.0.0.1:4567/abc.ipa"
        )
        let itms = try XCTUnwrap(LocalOTAServer.buildITMSURL(manifestURLString: manifestURL))
        let comps = try XCTUnwrap(URLComponents(url: itms, resolvingAgainstBaseURL: false))
        // Strict encoding guarantees only 2 query items (`action` & `url`) without leaking `&name=` or `&fetchurl=`
        XCTAssertEqual(comps.queryItems?.count, 2)
        XCTAssertEqual(comps.queryItems?.first(where: { $0.name == "action" })?.value, "download-manifest")
        let decodedManifest = comps.queryItems?.first(where: { $0.name == "url" })?.value
        XCTAssertEqual(decodedManifest, manifestURL)

        let plistData = LocalOTAServer.buildManifestPlist(
            ipaURLString: "https://127-0-0-1.backloop.dev:8443/app.ipa?a=1&b=2",
            smallIconURLString: "https://127-0-0-1.backloop.dev:8443/icon-57.png",
            largeIconURLString: "https://127-0-0-1.backloop.dev:8443/icon-512.png",
            bundleIdentifier: "com.tsign.unicode",
            version: "2.3.0",
            title: "T-Sign & Thử Nghiệm <Pro>"
        )
        let parsed = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any])
        let items = try XCTUnwrap(parsed["items"] as? [[String: Any]])
        let meta = try XCTUnwrap(items.first?["metadata"] as? [String: Any])
        XCTAssertEqual(meta["title"] as? String, "T-Sign & Thử Nghiệm <Pro>")
    }

    func testLocalOTAHTTPByteRangeParser() {
        XCTAssertEqual(LocalOTAServer.parseByteRange(nil, totalSize: 1000), .full)
        XCTAssertEqual(
            LocalOTAServer.parseByteRange("bytes=0-1", totalSize: 1000),
            .partial(HTTPByteRange(start: 0, end: 1))
        )
        XCTAssertEqual(
            LocalOTAServer.parseByteRange("bytes=100-", totalSize: 1000),
            .partial(HTTPByteRange(start: 100, end: 999))
        )
        XCTAssertEqual(
            LocalOTAServer.parseByteRange("bytes=-200", totalSize: 1000),
            .partial(HTTPByteRange(start: 800, end: 999))
        )
        XCTAssertEqual(LocalOTAServer.parseByteRange("bytes=1000-1005", totalSize: 1000), .unsatisfiable)
        XCTAssertEqual(LocalOTAServer.parseByteRange("bytes=500-100", totalSize: 1000), .unsatisfiable)
    }

    @MainActor
    func testLocalOTASemiLocalServerHandlesHEADRangeAndFullStream() async throws {
        let store = WorkspaceStore.shared
        let dummyID = UUID()
        let fileName = "ota-test-\(dummyID.uuidString).ipa"
        let ipaURL = store.signedDir.appendingPathComponent(fileName)
        let payload = Data((0..<4096).map { UInt8($0 % 251) })
        try payload.write(to: ipaURL)
        defer { try? FileManager.default.removeItem(at: ipaURL) }

        let item = LocalIPAItem(
            id: dummyID,
            displayName: "OTA Test <App>",
            bundleIdentifier: "com.tsign.otatest",
            version: "1.0.0",
            fileSize: Int64(payload.count),
            ipaFileName: fileName,
            isSigned: true
        )

        let server = LocalOTAServer.shared
        try server.start(for: item, mode: .semiLocal, store: store)
        defer { server.stop() }

        for _ in 0..<30 {
            if server.activePort > 0 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(server.activePort, 0)
        XCTAssertNotNil(server.itmsURL)
        XCTAssertNotNil(server.installPageURL)

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        // 1. HEAD /app.ipa -> 200 OK with Content-Length and 0 body bytes
        var headReq = URLRequest(url: URL(string: "http://127.0.0.1:\(server.activePort)/app.ipa")!)
        headReq.httpMethod = "HEAD"
        let (headData, headResp) = try await session.data(for: headReq)
        let headHTTP = try XCTUnwrap(headResp as? HTTPURLResponse)
        XCTAssertEqual(headHTTP.statusCode, 200)
        XCTAssertEqual(headHTTP.value(forHTTPHeaderField: "Accept-Ranges"), "bytes")
        XCTAssertEqual(headHTTP.value(forHTTPHeaderField: "Content-Length"), "\(payload.count)")
        XCTAssertTrue(headData.isEmpty)

        // 2. Range probe bytes=0-1 -> 206 Partial Content without falsely completing install
        var probeReq = URLRequest(url: URL(string: "http://127.0.0.1:\(server.activePort)/app.ipa")!)
        probeReq.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let (probeData, probeResp) = try await session.data(for: probeReq)
        let probeHTTP = try XCTUnwrap(probeResp as? HTTPURLResponse)
        XCTAssertEqual(probeHTTP.statusCode, 206)
        XCTAssertEqual(probeData, payload.prefix(2))
        XCTAssertNotEqual(server.state, .installingPrompted)

        // 3. Invalid Range -> 416 Range Not Satisfiable
        var badRangeReq = URLRequest(url: URL(string: "http://127.0.0.1:\(server.activePort)/app.ipa")!)
        badRangeReq.setValue("bytes=99999-100000", forHTTPHeaderField: "Range")
        let (_, badRangeResp) = try await session.data(for: badRangeReq)
        XCTAssertEqual((badRangeResp as? HTTPURLResponse)?.statusCode, 416)

        // 4. Full GET /app.ipa -> exact payload match
        let (fullData, fullResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(server.activePort)/app.ipa")!)
        XCTAssertEqual((fullResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(fullData, payload)

        // 5. GET /install -> HTML with escaped title and itms-services redirect
        let (htmlData, htmlResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(server.activePort)/install")!)
        XCTAssertEqual((htmlResp as? HTTPURLResponse)?.statusCode, 200)
        let html = String(data: htmlData, encoding: .utf8) ?? ""
        XCTAssertTrue(html.contains("OTA Test &lt;App&gt;"))
        XCTAssertTrue(html.contains("itms-services://?action=download-manifest&url="))
    }

    func testPatchAppBundleRewritesPluginsLocalizedStringsAndCleansSignatures() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-v23patch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let appDir = tmp.appendingPathComponent("Orig.app", isDirectory: true)
        let pluginDir = appDir.appendingPathComponent("PlugIns/Share.appex", isDirectory: true)
        let viLproj = appDir.appendingPathComponent("vi.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir.appendingPathComponent("_CodeSignature"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appDir.appendingPathComponent("_CodeSignature"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: viLproj, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: appDir.appendingPathComponent("embedded.mobileprovision"))

        let mainPlist: [String: Any] = [
            "CFBundleDisplayName": "OrigApp",
            "CFBundleIdentifier": "com.orig.app",
            "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "Orig",
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["origscheme"]]]
        ]
        try PropertyListSerialization.data(fromPropertyList: mainPlist, format: .xml, options: 0)
            .write(to: appDir.appendingPathComponent("Info.plist"))

        let extPlist: [String: Any] = [
            "CFBundleIdentifier": "com.orig.app.ShareExtension",
            "WKCompanionAppBundleIdentifier": "com.orig.app",
            "NSExtension": [
                "NSExtensionFileProviderDocumentGroup": "group.com.orig.app",
                "NSExtensionAttributes": ["WKAppBundleIdentifier": "com.orig.app.watchkitapp"]
            ]
        ]
        try PropertyListSerialization.data(fromPropertyList: extPlist, format: .xml, options: 0)
            .write(to: pluginDir.appendingPathComponent("Info.plist"))

        let lprojPlist: [String: Any] = ["CFBundleDisplayName": "OrigApp VN"]
        try PropertyListSerialization.data(fromPropertyList: lprojPlist, format: .xml, options: 0)
            .write(to: viLproj.appendingPathComponent("InfoPlist.strings"))

        ArchiveAndDebTool.cleanExistingSignatures(in: appDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: appDir.appendingPathComponent("_CodeSignature").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pluginDir.appendingPathComponent("_CodeSignature").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: appDir.appendingPathComponent("embedded.mobileprovision").path))

        var opts = SigningOptions()
        opts.displayName = "ClonedApp"
        opts.bundleIdentifier = "com.new.cloned"
        opts.version = "2.3.0"
        opts.enableGameMode = true
        opts.removeURLSchemes = true
        opts.forceEnableLiquidGlass = true
        opts.updateLocalizedDisplayNames = true

        let res = try ArchiveAndDebTool.patchAppBundle(at: appDir, options: opts)
        XCTAssertEqual(res.finalBundleID, "com.new.cloned")
        XCTAssertEqual(res.finalName, "ClonedApp")

        let updatedMain = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: appDir.appendingPathComponent("Info.plist")),
            options: [],
            format: nil
        ) as? [String: Any])
        XCTAssertEqual(updatedMain["GCSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(updatedMain["UIDesignRequiresCompatibility"] as? Bool, false)
        XCTAssertEqual(updatedMain["CFBundleVersion"] as? String, "2.3.0")
        XCTAssertNil(updatedMain["CFBundleURLTypes"])

        let updatedExt = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: pluginDir.appendingPathComponent("Info.plist")),
            options: [],
            format: nil
        ) as? [String: Any])
        XCTAssertEqual(updatedExt["CFBundleIdentifier"] as? String, "com.new.cloned.ShareExtension")
        XCTAssertEqual(updatedExt["WKCompanionAppBundleIdentifier"] as? String, "com.new.cloned")
        let nsExt = try XCTUnwrap(updatedExt["NSExtension"] as? [String: Any])
        XCTAssertEqual(nsExt["NSExtensionFileProviderDocumentGroup"] as? String, "group.com.new.cloned")
        let attrs = try XCTUnwrap(nsExt["NSExtensionAttributes"] as? [String: Any])
        XCTAssertEqual(attrs["WKAppBundleIdentifier"] as? String, "com.new.cloned.watchkitapp")

        let updatedLproj = NSDictionary(contentsOf: viLproj.appendingPathComponent("InfoPlist.strings"))
        XCTAssertEqual(updatedLproj?["CFBundleDisplayName"] as? String, "ClonedApp")
    }

    func testMachOPatcherARM64eFixupSDK26AndEntitlementsMerge() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-macho-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        func appendBE32(_ v: UInt32, to d: inout Data) {
            var be = v.bigEndian
            d.append(Data(bytes: &be, count: 4))
        }
        func appendLE32(_ v: UInt32, to d: inout Data) {
            var le = v.littleEndian
            d.append(Data(bytes: &le, count: 4))
        }

        // 1. FAT binary with legacy arm64e slice (missing CPU_SUBTYPE_LIB64)
        let sliceOffset: UInt32 = 64
        var fat = Data()
        appendBE32(0xCAFEBABE, to: &fat) // FAT_MAGIC
        appendBE32(1, to: &fat)          // nfat_arch = 1
        appendBE32(0x0100000C, to: &fat) // CPU_TYPE_ARM64
        appendBE32(0x00000002, to: &fat) // CPU_SUBTYPE_ARM64E (missing 0x80000000)
        appendBE32(sliceOffset, to: &fat)
        appendBE32(64, to: &fat)         // size
        appendBE32(14, to: &fat)         // align
        fat.append(Data(count: Int(sliceOffset) - fat.count))

        // mach_header_64 at offset 64
        appendLE32(0xFEEDFACF, to: &fat) // MH_MAGIC_64
        appendLE32(0x0100000C, to: &fat) // cputype
        appendLE32(0x00000002, to: &fat) // cpusubtype
        appendLE32(0x00000006, to: &fat) // MH_DYLIB
        appendLE32(0, to: &fat)          // ncmds
        appendLE32(0, to: &fat)          // sizeofcmds
        appendLE32(0, to: &fat)          // flags
        appendLE32(0, to: &fat)          // reserved
        fat.append(Data(count: 32))

        let fatURL = tmp.appendingPathComponent("legacy_arm64e.dylib")
        try fat.write(to: fatURL)
        XCTAssertTrue(MachOPatcher.fixupARM64eSlice(at: fatURL))
        let patchedFat = try Data(contentsOf: fatURL)
        let fatSubtypeBE = patchedFat.withUnsafeBytes { UInt32(bigEndian: $0.load(fromByteOffset: 12, as: UInt32.self)) }
        let machSubtypeLE = patchedFat.withUnsafeBytes { $0.load(fromByteOffset: Int(sliceOffset) + 8, as: UInt32.self) }
        XCTAssertEqual(fatSubtypeBE, 0x80000002)
        XCTAssertEqual(machSubtypeLE, 0x80000002)

        // 2. Thin 64-bit Mach-O with LC_BUILD_VERSION + LC_CODE_SIGNATURE (entitlements)
        let entPlist: [String: Any] = [
            "keychain-access-groups": ["OLDTEAM123.com.orig.app", "com.apple.token"]
        ]
        let entXML = try PropertyListSerialization.data(fromPropertyList: entPlist, format: .xml, options: 0)
        var csBlob = Data()
        appendBE32(0xFADE0CC0, to: &csBlob) // CSMAGIC_EMBEDDED_SIGNATURE
        let blobHeaderSize: UInt32 = 12 + 8 // superblob + 1 index entry
        let entBlobLen = UInt32(8 + entXML.count)
        appendBE32(blobHeaderSize + entBlobLen, to: &csBlob)
        appendBE32(1, to: &csBlob)          // count = 1
        appendBE32(5, to: &csBlob)          // CSSLOT_ENTITLEMENTS
        appendBE32(blobHeaderSize, to: &csBlob)
        appendBE32(0xFADE7171, to: &csBlob) // CSMAGIC_EMBEDDED_ENTITLEMENTS
        appendBE32(entBlobLen, to: &csBlob)
        csBlob.append(entXML)

        var thin = Data()
        let lcBuildSize: UInt32 = 24
        let lcCsSize: UInt32 = 16
        let csDataOffset: UInt32 = 32 + lcBuildSize + lcCsSize
        appendLE32(0xFEEDFACF, to: &thin)
        appendLE32(0x0100000C, to: &thin)
        appendLE32(0, to: &thin)
        appendLE32(2, to: &thin)           // MH_EXECUTE
        appendLE32(2, to: &thin)           // ncmds = 2
        appendLE32(lcBuildSize + lcCsSize, to: &thin)
        appendLE32(0, to: &thin)
        appendLE32(0, to: &thin)
        // LC_BUILD_VERSION
        appendLE32(0x32, to: &thin)
        appendLE32(lcBuildSize, to: &thin)
        appendLE32(2, to: &thin)           // PLATFORM_IOS
        appendLE32(0x00100000, to: &thin)  // minos 16.0
        appendLE32(0x00120000, to: &thin)  // sdk 18.0
        appendLE32(0, to: &thin)           // ntools
        // LC_CODE_SIGNATURE
        appendLE32(0x1D, to: &thin)
        appendLE32(lcCsSize, to: &thin)
        appendLE32(csDataOffset, to: &thin)
        appendLE32(UInt32(csBlob.count), to: &thin)
        thin.append(csBlob)

        let thinURL = tmp.appendingPathComponent("app_bin")
        try thin.write(to: thinURL)

        XCTAssertTrue(MachOPatcher.patchSDKTo26(at: thinURL))
        let patchedThin = try Data(contentsOf: thinURL)
        let patchedSDK = patchedThin.withUnsafeBytes { $0.load(fromByteOffset: 32 + 16, as: UInt32.self) }
        XCTAssertEqual(patchedSDK, 0x001A0000)

        let extractedEnt = try XCTUnwrap(MachOPatcher.extractEmbeddedEntitlements(at: thinURL))
        let mergedData = try MachOPatcher.mergeEntitlements(
            binaryEntitlementsXML: extractedEnt,
            provisionEntitlements: [
                "application-identifier": "NEWTEAM999.*",
                "com.apple.developer.team-identifier": "NEWTEAM999",
                "get-task-allow": true
            ],
            teamID: "NEWTEAM999",
            bundleID: "com.tsign.cloned"
        )
        let mergedDict = try XCTUnwrap(PropertyListSerialization.propertyList(from: mergedData, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(mergedDict["application-identifier"] as? String, "NEWTEAM999.com.tsign.cloned")
        let groups = try XCTUnwrap(mergedDict["keychain-access-groups"] as? [String])
        XCTAssertTrue(groups.contains("NEWTEAM999.com.orig.app"))
        XCTAssertTrue(groups.contains("NEWTEAM999.com.tsign.cloned"))
        XCTAssertFalse(groups.contains("com.apple.token"))
    }

    func testFastSelectiveMetadataAndDebBundleExtraction() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-fastipa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let payload = tmp.appendingPathComponent("Payload", isDirectory: true)
        let appDir = payload.appendingPathComponent("FastDemo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir.appendingPathComponent("PlugIns/Widget.appex"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appDir.appendingPathComponent("Watch/Watch.app"), withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleDisplayName": "Fast Demo",
            "CFBundleIdentifier": "com.tsign.fastdemo",
            "CFBundleShortVersionString": "3.1.4",
            "MinimumOSVersion": "15.0",
            "CFBundleExecutable": "FastDemo"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: appDir.appendingPathComponent("Info.plist"))
        try Data(count: 256_000).write(to: appDir.appendingPathComponent("big_asset.dat"))

        let ipaURL = tmp.appendingPathComponent("FastDemo.ipa")
        try ArchiveAndDebTool.compressDirectory(payload, to: ipaURL, level: .fast, shouldKeepParent: true)

        let meta = try ArchiveAndDebTool.extractMetadataFast(from: ipaURL, tempRoot: tmp)
        XCTAssertEqual(meta.displayName, "Fast Demo")
        XCTAssertEqual(meta.bundleIdentifier, "com.tsign.fastdemo")
        XCTAssertEqual(meta.version, "3.1.4")
        XCTAssertEqual(meta.minOSVersion, "15.0")
        XCTAssertTrue(meta.hasWatchApp)
        XCTAssertEqual(meta.pluginCount, 1)
        XCTAssertNotNil(meta.sha256)

        // Verify .bundle extraction from rootless var/jb .deb tar
        var tarData = Data()
        func addTarEntry(path: String, content: Data) {
            var header = Data(count: 512)
            let pBytes = Array(path.utf8)
            header.replaceSubrange(0..<min(100, pBytes.count), with: pBytes.prefix(100))
            let octalSize = String(format: "%011o", content.count) + "\0"
            let sBytes = Array(octalSize.utf8)
            header.replaceSubrange(124..<(124 + sBytes.count), with: sBytes)
            header[156] = 0x30
            tarData.append(header)
            tarData.append(content)
            let pad = (512 - (content.count % 512)) % 512
            if pad > 0 { tarData.append(Data(count: pad)) }
        }
        addTarEntry(path: "var/jb/Library/Application Support/MyTweak.bundle/Info.plist", content: Data("plist".utf8))
        tarData.append(Data(count: 1024))

        var deb = Data("!<arch>\n".utf8)
        let arName = "data.tar        ".padding(toLength: 16, withPad: " ", startingAt: 0)
        let arMeta = "0           0     0     100644  "
        let arSize = String(tarData.count).padding(toLength: 10, withPad: " ", startingAt: 0)
        deb.append(Data("\(arName)\(arMeta)\(arSize)`\n".utf8))
        deb.append(tarData)

        let debURL = tmp.appendingPathComponent("rootless.deb")
        try deb.write(to: debURL)
        let extracted = try ArchiveAndDebTool.extractTweaksFromDeb(debURL: debURL, into: tmp.appendingPathComponent("deb-bundle"))
        XCTAssertEqual(extracted.count, 1)
        XCTAssertEqual(extracted.first?.lastPathComponent, "MyTweak.bundle")
    }

    func testUpdateManagerSHA256DualFeedAndLegacyCodableCompat() throws {
        let validHash = String(repeating: "a", count: 64)
        XCTAssertEqual(AppUpdateManager.extractSHA256(from: "Release notes\nSHA-256: `\(validHash)`"), validHash)
        XCTAssertNil(AppUpdateManager.extractSHA256(from: "No checksum here"))

        let older = AppReleaseUpdate(version: "2.2.0", tagName: "v2.2.0", title: "2.2.0", releaseNotes: "", downloadURL: URL(string: "https://example.com/2.2.ipa")!)
        let newer = AppReleaseUpdate(version: "2.3.0", tagName: "v2.3.0", title: "2.3.0", releaseNotes: "", downloadURL: URL(string: "https://example.com/2.3.ipa")!)
        XCTAssertEqual(AppUpdateManager.pickNewestRelease([older, newer])?.version, "2.3.0")

        // Verify legacy v2.2.0 SigningDefaults JSON decodes cleanly with new v2.3.0 defaults
        let legacyJSON = #"{"ppqProtection":true,"ppqSuffix":"abc","defaultCompression":1,"forceFileSharingDefault":false}"#
        let decoded = try JSONDecoder().decode(SigningDefaults.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.ppqProtection)
        XCTAssertEqual(decoded.ppqSuffix, "abc")
        XCTAssertEqual(decoded.otaServerMode, .semiLocal)
        XCTAssertTrue(decoded.onlyUseLocalhost)
        XCTAssertTrue(decoded.fixupARM64eDefault)

        // Verify ESign source export round-trips back through SourceImportParser
        let exported = SourceEngine.exportESignSourceString(sources: [
            RepoSource(name: "A", url: "https://apps.altstore.io"),
            RepoSource(name: "B", url: "https://ipa.cypwn.xyz/cypwn.json")
        ])
        XCTAssertTrue(exported.hasPrefix("source["))
        let reparsed = SourceImportParser.parse(exported)
        XCTAssertEqual(reparsed.urls, ["https://apps.altstore.io", "https://ipa.cypwn.xyz/cypwn.json"])

        // Verify dylib load path builder handles @rpath + /Frameworks/ correctly
        XCTAssertEqual(TSignEngine.makeDylibLoadPath(fileName: "Tweak.dylib", injectPath: .rpath, injectFolder: .frameworks), "@rpath/Tweak.dylib")
        XCTAssertEqual(TSignEngine.makeDylibLoadPath(fileName: "Tweak.dylib", injectPath: .executablePath, injectFolder: .frameworks), "@executable_path/Frameworks/Tweak.dylib")
        XCTAssertEqual(TSignEngine.makeDylibLoadPath(fileName: "Tweak.dylib", injectPath: .executablePath, injectFolder: .root), "@executable_path/Tweak.dylib")
    }

    func testPKCS12MetadataAndProvisionMatchCheck() throws {
        let p12Data = try XCTUnwrap(
            MobileProvisionParser._createPBES2PKCS12ForTesting(commonName: "Apple Dev Test", password: "pass1")
        )
        let meta = try XCTUnwrap(MobileProvisionParser.inspectPKCS12Metadata(data: p12Data, password: "pass1"))
        XCTAssertEqual(meta.subject, "Apple Dev Test")
        XCTAssertFalse(meta.isExpired)
        let leafDER = try XCTUnwrap(meta.leafCertificateDER)

        let matchingProfile = ParsedProvisionProfile(
            name: "Match",
            teamName: "Team",
            teamID: "ABCDE12345",
            appIDName: "*",
            profileType: "Ad-Hoc",
            creationDate: Date(),
            expirationDate: Date().addingTimeInterval(86400 * 30),
            isWildcard: true,
            provisionedDevices: [],
            entitlementsText: "",
            entitlementsSummary: [:],
            developerCertificateHashes: [leafDER]
        )
        XCTAssertTrue(MobileProvisionParser.verifyCertificateMatchesProvision(p12Data: p12Data, password: "pass1", provisionProfile: matchingProfile))

        let mismatchingProfile = ParsedProvisionProfile(
            name: "Mismatch",
            teamName: "Team",
            teamID: "ABCDE12345",
            appIDName: "*",
            profileType: "Ad-Hoc",
            creationDate: Date(),
            expirationDate: Date().addingTimeInterval(86400 * 30),
            isWildcard: true,
            provisionedDevices: [],
            entitlementsText: "",
            entitlementsSummary: [:],
            developerCertificateHashes: [Data([0x30, 0x82, 0x01, 0x02])]
        )
        XCTAssertFalse(MobileProvisionParser.verifyCertificateMatchesProvision(p12Data: p12Data, password: "pass1", provisionProfile: mismatchingProfile))
    }

    @MainActor
    func testRealSigningWithCertZipEmbedsMobileProvisionWhenEnabled() async throws {
        guard let zipPath = ProcessInfo.processInfo.environment["TSIGN_REAL_CERT_ZIP"],
              !zipPath.isEmpty,
              FileManager.default.fileExists(atPath: zipPath),
              let ipaPath = ProcessInfo.processInfo.environment["TSIGN_REAL_IPA"],
              !ipaPath.isEmpty,
              FileManager.default.fileExists(atPath: ipaPath) else {
            return
        }

        let store = WorkspaceStore.shared
        let cert = try MobileProvisionParser.importCertificatePack(from: URL(fileURLWithPath: zipPath), into: store)
        defer { store.deleteCertificate(cert) }

        let imported = try await ArchiveAndDebTool.importIPAAsync(from: URL(fileURLWithPath: ipaPath), into: store)
        defer { store.deleteIPA(imported) }

        // 1. Default sign (removeProvisioningAfterSign = false) MUST embed embedded.mobileprovision
        var optsKeep = SigningOptions()
        optsKeep.removeProvisioningAfterSign = false
        optsKeep.adHocSign = false
        optsKeep.signingMode = .certificate
        let signedKeep = try await TSignEngine.shared.signIPA(item: imported, certificate: cert, options: optsKeep, store: store)
        defer { store.deleteIPA(signedKeep) }

        let tmp1 = FileManager.default.temporaryDirectory.appendingPathComponent("verify-sign-keep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp1, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp1) }
        try FileManager.default.unzipItem(at: store.ipaURL(for: signedKeep), to: tmp1)
        let appDir1 = try ArchiveAndDebTool.findPayloadApp(in: tmp1)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: appDir1.appendingPathComponent("embedded.mobileprovision").path),
            "CRITICAL REGRESSION: embedded.mobileprovision missing after signing!"
        )
        let codeRes1URL = appDir1.appendingPathComponent("_CodeSignature/CodeResources")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: codeRes1URL.path),
            "Missing _CodeSignature/CodeResources after signing!"
        )
        let codeRes1Text = try String(contentsOf: codeRes1URL, encoding: .utf8)
        XCTAssertTrue(
            codeRes1Text.contains("embedded.mobileprovision"),
            "CRITICAL REGRESSION: _CodeSignature/CodeResources must hash embedded.mobileprovision!"
        )

        // Verify main executable AND any nested PlugIns/*.appex got concrete per-bundle application-identifier
        // AND zero invalid wildcard templates or profile-only environment arrays were embedded into Mach-O entitlements.
        let mainInfo = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: appDir1.appendingPathComponent("Info.plist")),
                options: [],
                format: nil
            ) as? [String: Any]
        )
        let mainExec = try XCTUnwrap(mainInfo["CFBundleExecutable"] as? String)
        let mainBundleID = try XCTUnwrap(mainInfo["CFBundleIdentifier"] as? String)
        if let explicitID = cert.explicitBundleID {
            XCTAssertEqual(mainBundleID, explicitID, "Explicit cert MUST enforce matching CFBundleIdentifier on signed .app!")
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: appDir1.appendingPathComponent("PlugIns").path),
                "Explicit single-AppID signing MUST remove incompatible PlugIns/*.appex bundles!"
            )
        }

        let mainEntData = try XCTUnwrap(
            MachOPatcher.extractEmbeddedEntitlements(at: appDir1.appendingPathComponent(mainExec)),
            "Signed executable must contain embedded CS_SLOT_ENTITLEMENTS!"
        )
        let mainEnt = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: mainEntData, options: [], format: nil) as? [String: Any]
        )
        if let appID = mainEnt["application-identifier"] as? String {
            XCTAssertEqual(appID, "\(cert.teamID).\(mainBundleID)")
            XCTAssertFalse(appID.hasSuffix(".*"), "application-identifier must be concrete, not wildcard")
        }
        XCTAssertNil(mainEnt["com.apple.developer.associated-domains"], "Wildcard associated-domains '*' must be stripped")
        XCTAssertNil(mainEnt["com.apple.developer.system-extension.install"], "macOS-only system-extension.install must be stripped on iOS")
        XCTAssertNil(mainEnt["com.apple.developer.pass-type-identifiers"], "Wildcard pass-type-identifiers must be stripped")
        XCTAssertNil(mainEnt["com.apple.developer.ubiquity-container-identifiers"], "Wildcard ubiquity-container-identifiers must be stripped")
        if let kvStore = mainEnt["com.apple.developer.ubiquity-kvstore-identifier"] as? String {
            XCTAssertEqual(kvStore, "\(cert.teamID).\(mainBundleID)")
        }
        if let kcGroups = mainEnt["keychain-access-groups"] as? [String] {
            XCTAssertTrue(kcGroups.contains("\(cert.teamID).\(mainBundleID)"))
            XCTAssertFalse(kcGroups.contains(where: { $0 == "*" || $0.hasSuffix(".*") }))
        }
        if let appAttest = mainEnt["com.apple.developer.devicecheck.appattest-environment"] {
            XCTAssertTrue(appAttest is String, "appattest-environment must be a single String in binary entitlements, not Array!")
        }
        if let classKit = mainEnt["com.apple.developer.ClassKit-environment"] {
            XCTAssertTrue(classKit is String, "ClassKit-environment must be a single String in binary entitlements, not Array!")
        }
        for (entKey, entVal) in mainEnt {
            if let s = entVal as? String {
                XCTAssertFalse(s == "*" || s.hasSuffix(".*"), "Unexpected wildcard string in entitlement \(entKey): \(s)")
            } else if let arr = entVal as? [String] {
                XCTAssertFalse(arr.contains(where: { $0 == "*" || $0.hasSuffix(".*") }), "Unexpected wildcard entry in entitlement \(entKey): \(arr)")
            }
        }
        let plugInsDir1 = appDir1.appendingPathComponent("PlugIns")
        if let appexList = try? FileManager.default.contentsOfDirectory(at: plugInsDir1, includingPropertiesForKeys: nil) {
            for appex in appexList where appex.pathExtension.lowercased() == "appex" {
                if let extInfo = try? PropertyListSerialization.propertyList(
                    from: Data(contentsOf: appex.appendingPathComponent("Info.plist")),
                    options: [],
                    format: nil
                ) as? [String: Any],
                   let extExec = extInfo["CFBundleExecutable"] as? String,
                   let extBundleID = extInfo["CFBundleIdentifier"] as? String,
                   let extEntData = MachOPatcher.extractEmbeddedEntitlements(at: appex.appendingPathComponent(extExec)),
                   let extEnt = try? PropertyListSerialization.propertyList(from: extEntData, options: [], format: nil) as? [String: Any] {
                    if cert.isWildcard, let extAppID = extEnt["application-identifier"] as? String {
                        XCTAssertEqual(extAppID, "\(cert.teamID).\(extBundleID)", "Extension must receive its own application-identifier, not the parent app's!")
                    }
                }
            }
        }

        // 2. Explicit removeProvisioningAfterSign = true MUST exclude embedded.mobileprovision
        var optsStrip = SigningOptions()
        optsStrip.removeProvisioningAfterSign = true
        optsStrip.adHocSign = false
        optsStrip.signingMode = .certificate
        let signedStrip = try await TSignEngine.shared.signIPA(item: imported, certificate: cert, options: optsStrip, store: store)
        defer { store.deleteIPA(signedStrip) }

        let tmp2 = FileManager.default.temporaryDirectory.appendingPathComponent("verify-sign-strip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp2) }
        try FileManager.default.unzipItem(at: store.ipaURL(for: signedStrip), to: tmp2)
        let appDir2 = try ArchiveAndDebTool.findPayloadApp(in: tmp2)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: appDir2.appendingPathComponent("embedded.mobileprovision").path),
            "Expected embedded.mobileprovision to be stripped when removeProvisioningAfterSign == true"
        )
        let codeRes2Text = try String(contentsOf: appDir2.appendingPathComponent("_CodeSignature/CodeResources"), encoding: .utf8)
        XCTAssertFalse(
            codeRes2Text.contains("embedded.mobileprovision"),
            "CodeResources must not reference embedded.mobileprovision when stripped"
        )
    }

    // MARK: - Adversarial Hardening Tests (Review Round Fixes)

    func testMachOPatcherEdgeCasesExplicitProfileAndNoSDKDowngrade() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-macho-adv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        func appendLE32(_ v: UInt32, to d: inout Data) {
            var le = v.littleEndian
            d.append(Data(bytes: &le, count: 4))
        }

        // 1. Thin 64-bit arm64e binary missing CPU_SUBTYPE_LIB64 must be patched
        var thinArm64e = Data()
        appendLE32(0xFEEDFACF, to: &thinArm64e) // MH_MAGIC_64
        appendLE32(0x0100000C, to: &thinArm64e) // CPU_TYPE_ARM64
        appendLE32(0x00000002, to: &thinArm64e) // CPU_SUBTYPE_ARM64E (missing 0x80000000)
        appendLE32(0x00000006, to: &thinArm64e) // MH_DYLIB
        appendLE32(1, to: &thinArm64e)          // ncmds = 1
        appendLE32(24, to: &thinArm64e)         // sizeofcmds = 24
        appendLE32(0, to: &thinArm64e)
        appendLE32(0, to: &thinArm64e)
        // LC_BUILD_VERSION with SDK 26.2.0 (0x001A0200) — must NOT be downgraded to 26.0.0!
        appendLE32(0x32, to: &thinArm64e)
        appendLE32(24, to: &thinArm64e)
        appendLE32(2, to: &thinArm64e)
        appendLE32(0x00100000, to: &thinArm64e)
        appendLE32(0x001A0200, to: &thinArm64e) // SDK 26.2
        appendLE32(0, to: &thinArm64e)

        let thinURL = tmp.appendingPathComponent("thin_arm64e.dylib")
        try thinArm64e.write(to: thinURL)

        XCTAssertTrue(MachOPatcher.fixupARM64eSlice(at: thinURL))
        let afterArm64e = try Data(contentsOf: thinURL)
        let subtype = afterArm64e.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self) }
        XCTAssertEqual(subtype, 0x80000002)

        // SDK 26.2 must NOT be downgraded to 26.0
        XCTAssertFalse(MachOPatcher.patchSDKTo26(at: thinURL))
        let afterSDK = try Data(contentsOf: thinURL)
        let sdkVal = afterSDK.withUnsafeBytes { $0.load(fromByteOffset: 32 + 16, as: UInt32.self) }
        XCTAssertEqual(sdkVal, 0x001A0200)

        // 2. Wildcard profile strips invalid "*" associated-domains and "*" icloud containers
        let binEntXML = try PropertyListSerialization.data(
            fromPropertyList: ["keychain-access-groups": ["OLDTEAM123.com.orig.app", "OLDTEAM123.shared"]],
            format: .xml,
            options: 0
        )
        let wildcardMerged = try MachOPatcher.mergeEntitlements(
            binaryEntitlementsXML: binEntXML,
            provisionEntitlements: [
                "application-identifier": "NEWTEAM999.*",
                "keychain-access-groups": ["NEWTEAM999.*"],
                "com.apple.developer.associated-domains": "*",
                "com.apple.developer.icloud-container-identifiers": ["*"]
            ],
            teamID: "NEWTEAM999",
            bundleID: "com.tsign.app"
        )
        let wildcardDict = try XCTUnwrap(PropertyListSerialization.propertyList(from: wildcardMerged, options: [], format: nil) as? [String: Any])
        XCTAssertNil(wildcardDict["com.apple.developer.associated-domains"])
        XCTAssertNil(wildcardDict["com.apple.developer.icloud-container-identifiers"])
        XCTAssertEqual(wildcardDict["application-identifier"] as? String, "NEWTEAM999.com.tsign.app")

        // 3. Explicit App ID profile MUST NOT inject unauthorized binary keychain groups
        let explicitMerged = try MachOPatcher.mergeEntitlements(
            binaryEntitlementsXML: binEntXML,
            provisionEntitlements: [
                "application-identifier": "NEWTEAM999.com.explicit.app",
                "keychain-access-groups": ["NEWTEAM999.com.explicit.app"]
            ],
            teamID: "NEWTEAM999",
            bundleID: "com.explicit.app"
        )
        let explicitDict = try XCTUnwrap(PropertyListSerialization.propertyList(from: explicitMerged, options: [], format: nil) as? [String: Any])
        let explicitGroups = try XCTUnwrap(explicitDict["keychain-access-groups"] as? [String])
        XCTAssertEqual(explicitGroups, ["NEWTEAM999.com.explicit.app"])
        XCTAssertFalse(explicitGroups.contains("NEWTEAM999.com.orig.app"))
        XCTAssertFalse(explicitGroups.contains("NEWTEAM999.shared"))
    }

    @MainActor
    func testLocalOTATailRangeProbeDoesNotPrematurelyComplete() async throws {
        let store = WorkspaceStore.shared
        let dummyID = UUID()
        let fileName = "ota-tail-\(dummyID.uuidString).ipa"
        let ipaURL = store.signedDir.appendingPathComponent(fileName)
        let payload = Data((0..<262_144).map { UInt8($0 % 251) })
        try payload.write(to: ipaURL)
        defer { try? FileManager.default.removeItem(at: ipaURL) }

        let item = LocalIPAItem(
            id: dummyID,
            displayName: "Tail Probe App",
            bundleIdentifier: "com.tsign.tailprobe",
            version: "1.0.0",
            fileSize: Int64(payload.count),
            ipaFileName: fileName,
            isSigned: true
        )

        let server = LocalOTAServer.shared
        try server.start(for: item, mode: .semiLocal, store: store)
        defer { server.stop() }

        for _ in 0..<30 {
            if server.activePort > 0 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(server.activePort, 0)

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        // Simulate iOS installd reading the ZIP EOCD tail (last 4096 bytes) first
        var tailReq = URLRequest(url: URL(string: "http://127.0.0.1:\(server.activePort)/app.ipa")!)
        tailReq.setValue("bytes=\(payload.count - 4096)-\(payload.count - 1)", forHTTPHeaderField: "Range")
        let (tailData, tailResp) = try await session.data(for: tailReq)
        XCTAssertEqual((tailResp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(tailData, payload.suffix(4096))

        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNotEqual(server.state, .installingPrompted, "Tail ZIP EOCD range probe must NOT falsely mark entire IPA as 100% transferred!")

        // Full GET afterward MUST mark installingPrompted
        let (fullData, fullResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(server.activePort)/app.ipa")!)
        XCTAssertEqual((fullResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(fullData, payload)

        for _ in 0..<20 {
            if server.state == .installingPrompted { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(server.state, .installingPrompted)
    }

    @MainActor
    func testWiFiUploaderSanitizesNamesStreamsFileAndRejectsTruncatedUpload() async throws {
        // 1. Filename traversal sanitization
        XCTAssertEqual(WiFiUploaderServer.sanitizeUploadFileName("../../etc/evil.ipa"), "evil.ipa")
        XCTAssertEqual(WiFiUploaderServer.sanitizeUploadFileName("C:\\Users\\test\\Tweak.dylib"), "Tweak.dylib")
        XCTAssertTrue(WiFiUploaderServer.sanitizeUploadFileName("..").hasPrefix("uploaded-"))
        XCTAssertTrue(WiFiUploaderServer.sanitizeUploadFileName("").hasPrefix("uploaded-"))

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-wifi-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let testStore = WorkspaceStore(baseDirectory: tmpRoot)

        let server = WiFiUploaderServer()
        server.start(port: 0, store: testStore)
        defer { server.stop() }

        for _ in 0..<30 {
            if server.activePort > 0 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(server.activePort, 0)

        // 2. Valid multi-chunk streaming upload (512KB .dylib uploaded twice -> deduplicated in tweaks)
        let payload = Data((0..<524_288).map { UInt8($0 % 239) })
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        for _ in 0..<2 {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(server.activePort)/upload")!)
            req.httpMethod = "POST"
            req.setValue("StreamTest.dylib", forHTTPHeaderField: "X-File-Name")
            req.setValue("\(payload.count)", forHTTPHeaderField: "Content-Length")
            req.httpBody = payload
            let (_, resp) = try await session.data(for: req)
            XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        }

        let savedDylib = testStore.tweaksDir.appendingPathComponent("StreamTest.dylib")
        XCTAssertEqual(try Data(contentsOf: savedDylib), payload)
        XCTAssertEqual(testStore.tweaks.filter { $0.fileName == "StreamTest.dylib" }.count, 1, "Re-uploading same tweak filename must upsert, not duplicate")

        // 3. Aborted / truncated upload must NOT be imported into tweaksDir
        let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.activePort)!, using: .tcp)
        let sentTruncated = expectation(description: "truncated upload sent and closed")
        conn.stateUpdateHandler = { state in
            if case .ready = state {
                let rawHTTP = "POST /upload HTTP/1.1\r\nHost: 127.0.0.1\r\nX-File-Name: Truncated.dylib\r\nContent-Length: 50000\r\n\r\nPARTIAL_BYTES_ONLY"
                conn.send(content: Data(rawHTTP.utf8), isComplete: true, completion: .contentProcessed { _ in
                    conn.cancel()
                    sentTruncated.fulfill()
                })
            }
        }
        conn.start(queue: DispatchQueue(label: "test.wifi.truncated"))
        await fulfillment(of: [sentTruncated], timeout: 3.0)
        try? await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: testStore.tweaksDir.appendingPathComponent("Truncated.dylib").path),
            "Truncated/aborted upload must be discarded, not imported!"
        )
    }

    func testPluginPrefixSafetyCustomIconOmitIconNameAndDebLongTarPath() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-prefix-tar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let appDir = tmp.appendingPathComponent("PrefixApp.app", isDirectory: true)
        let pluginGood = appDir.appendingPathComponent("PlugIns/Good.appex", isDirectory: true)
        let pluginUnrelated = appDir.appendingPathComponent("PlugIns/AppleLike.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginGood, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pluginUnrelated, withIntermediateDirectories: true)

        let mainInfo: [String: Any] = [
            "CFBundleDisplayName": "App",
            "CFBundleIdentifier": "com.app",
            "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "App",
            "CFBundleIconName": "AppIcon"
        ]
        try PropertyListSerialization.data(fromPropertyList: mainInfo, format: .xml, options: 0)
            .write(to: appDir.appendingPathComponent("Info.plist"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.app.share"], format: .xml, options: 0)
            .write(to: pluginGood.appendingPathComponent("Info.plist"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.apple.widget"], format: .xml, options: 0)
            .write(to: pluginUnrelated.appendingPathComponent("Info.plist"))

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60))
        let iconPNG = renderer.pngData { ctx in
            UIColor.systemCyan.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        }

        var opts = SigningOptions()
        opts.bundleIdentifier = "com.new"
        opts.customIconData = iconPNG
        _ = try ArchiveAndDebTool.patchAppBundle(at: appDir, options: opts)

        let goodUpdated = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: pluginGood.appendingPathComponent("Info.plist")), options: [], format: nil
        ) as? [String: Any])
        XCTAssertEqual(goodUpdated["CFBundleIdentifier"] as? String, "com.new.share")

        let unrelatedUpdated = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: pluginUnrelated.appendingPathComponent("Info.plist")), options: [], format: nil
        ) as? [String: Any])
        XCTAssertEqual(unrelatedUpdated["CFBundleIdentifier"] as? String, "com.apple.widget", "Prefix rewrite must NOT corrupt com.apple.widget when renaming com.app!")

        let mainUpdated = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: appDir.appendingPathComponent("Info.plist")), options: [], format: nil
        ) as? [String: Any])
        let primaryIcon = try XCTUnwrap((mainUpdated["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertNil(primaryIcon["CFBundleIconName"], "Loose PNG custom icons must omit CFBundleIconName so SpringBoard uses CFBundleIconFiles instead of missing Assets.car entry")
        XCTAssertNil(mainUpdated["CFBundleIconName"])

        // GNU LongLink ('L') >100-char rootless path + traversal rejection in .deb tar
        var tarData = Data()
        func appendTarRecord(name: String, typeFlag: UInt8, content: Data) {
            var hdr = Data(count: 512)
            let nBytes = Array(name.utf8)
            hdr.replaceSubrange(0..<min(100, nBytes.count), with: nBytes.prefix(100))
            let octal = String(format: "%011o", content.count) + "\0"
            hdr.replaceSubrange(124..<(124 + octal.utf8.count), with: Array(octal.utf8))
            hdr[156] = typeFlag
            tarData.append(hdr)
            tarData.append(content)
            let pad = (512 - (content.count % 512)) % 512
            if pad > 0 { tarData.append(Data(count: pad)) }
        }
        let longPath = "var/jb/Library/Application Support/VeryLongRootlessTweakDirectoryNameForTestingExceeding100Chars/LongTweak.bundle/Info.plist"
        XCTAssertGreaterThan(longPath.utf8.count, 100)
        appendTarRecord(name: "././@LongLink", typeFlag: 0x4C, content: Data((longPath + "\0").utf8))
        appendTarRecord(name: String(longPath.prefix(99)), typeFlag: 0x30, content: Data("ok".utf8))
        appendTarRecord(name: "../../escape.dylib", typeFlag: 0x30, content: Data("bad".utf8))
        tarData.append(Data(count: 1024))

        var deb = Data("!<arch>\n".utf8)
        let arName = "data.tar        ".padding(toLength: 16, withPad: " ", startingAt: 0)
        let arMeta = "0           0     0     100644  "
        let arSize = String(tarData.count).padding(toLength: 10, withPad: " ", startingAt: 0)
        deb.append(Data("\(arName)\(arMeta)\(arSize)`\n".utf8))
        deb.append(tarData)

        let debURL = tmp.appendingPathComponent("longpath.deb")
        try deb.write(to: debURL)
        let outDir = tmp.appendingPathComponent("deb-long-out")
        let extracted = try ArchiveAndDebTool.extractTweaksFromDeb(debURL: debURL, into: outDir)
        XCTAssertEqual(extracted.map(\.lastPathComponent), ["LongTweak.bundle"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("escape.dylib").path))
    }

    @MainActor
    func testConvertPEMToPKCS12PreservesIntermediateCAChain() throws {
        let chain = try XCTUnwrap(
            MobileProvisionParser._createTestPEMChainForTesting(leafCN: "*.tsign.local", caCN: "T-Sign Intermediate CA")
        )
        let p12Data = try XCTUnwrap(
            MobileProvisionParser.convertPEMToPKCS12(
                certPEM: chain.certPEM,
                caPEM: chain.caPEM,
                keyPEM: chain.keyPEM,
                password: "tsign"
            )
        )
        var items: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, [kSecImportExportPassphrase as String: "tsign"] as CFDictionary, &items)
        XCTAssertEqual(status, errSecSuccess)
        let arr = try XCTUnwrap(items as? [[String: Any]])
        let first = try XCTUnwrap(arr.first)
        let certChain = try XCTUnwrap(first[kSecImportItemCertChain as String] as? [SecCertificate])
        XCTAssertGreaterThanOrEqual(certChain.count, 2, "PKCS#12 must embed intermediate CA chain alongside leaf cert!")

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tsign-tls-chain-\(UUID().uuidString).p12")
        try p12Data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertNotNil(LocalOTAServer.loadBackloopIdentity(customP12URL: tmp, password: "tsign"))

        // Malformed PEM returns nil cleanly
        XCTAssertNil(MobileProvisionParser.convertPEMToPKCS12(certPEM: "invalid", caPEM: "invalid", keyPEM: "invalid", password: "tsign"))
    }

    @MainActor
    func testImportCertificatePackAsyncSucceedsRejectsNonCertZipAndPromptsUnknownPassword() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("tsign-async-certpack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let store = WorkspaceStore.shared
        let initialCount = store.certificates.count

        let futureDate = Date().addingTimeInterval(60 * 60 * 24 * 180)
        let provDict: [String: Any] = [
            "Name": "T-Sign Async Wildcard Profile",
            "TeamName": "T-Sign Lab",
            "TeamIdentifier": ["TSIGN99999"],
            "AppIDName": "Wildcard",
            "CreationDate": Date(),
            "ExpirationDate": futureDate,
            "ProvisionsAllDevices": false,
            "Entitlements": [
                "application-identifier": "TSIGN99999.*",
                "com.apple.developer.team-identifier": "TSIGN99999"
            ]
        ]
        let provPlist = try PropertyListSerialization.data(fromPropertyList: provDict, format: .xml, options: 0)
        var provData = Data([0x30, 0x82, 0x01, 0x00])
        provData.append(provPlist)

        // 1. Valid async cert pack with PBES2 .p12 + labeled pass.txt + __MACOSX noise + unrelated payload
        let validP12 = try XCTUnwrap(
            MobileProvisionParser._createPBES2PKCS12ForTesting(commonName: "T-Sign Async Cert", password: "async-pw-23")
        )
        let validSrc = tmp.appendingPathComponent("ValidPack", isDirectory: true)
        try fm.createDirectory(at: validSrc.appendingPathComponent("__MACOSX", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: validSrc.appendingPathComponent("Nested", isDirectory: true), withIntermediateDirectories: true)
        try Data([0x00]).write(to: validSrc.appendingPathComponent("__MACOSX/._cert.p12"))
        try validP12.write(to: validSrc.appendingPathComponent("Nested/cert.p12"))
        try provData.write(to: validSrc.appendingPathComponent("Nested/cert.mobileprovision"))
        try "Password: async-pw-23\n".write(to: validSrc.appendingPathComponent("Nested/pass.txt"), atomically: true, encoding: .utf8)
        try Data(repeating: 0xAA, count: 8192).write(to: validSrc.appendingPathComponent("unrelated.bin"))

        let validZip = tmp.appendingPathComponent("valid-pack.zip")
        try ArchiveAndDebTool.compressDirectory(validSrc, to: validZip, level: .fast, shouldKeepParent: true)

        let imported = try await MobileProvisionParser.importCertificatePackAsync(from: validZip, into: store)
        defer { store.deleteCertificate(imported) }
        XCTAssertEqual(imported.name, "T-Sign Async Cert")
        XCTAssertEqual(imported.password, "async-pw-23")
        XCTAssertEqual(imported.teamID, "TSIGN99999")
        XCTAssertTrue(fm.fileExists(atPath: store.p12URL(for: imported).path))
        XCTAssertTrue(fm.fileExists(atPath: store.provisionURL(for: imported).path))
        XCTAssertTrue(store.certificates.contains(where: { $0.id == imported.id }))

        // 2. Non-cert ZIP must reject rapidly with missingFilesInZipPack without touching store
        let nonCertSrc = tmp.appendingPathComponent("NonCert", isDirectory: true)
        try fm.createDirectory(at: nonCertSrc, withIntermediateDirectories: true)
        try "hello world".write(to: nonCertSrc.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        let nonCertZip = tmp.appendingPathComponent("non-cert.zip")
        try ArchiveAndDebTool.compressDirectory(nonCertSrc, to: nonCertZip, level: .fast, shouldKeepParent: true)

        do {
            _ = try await MobileProvisionParser.importCertificatePackAsync(from: nonCertZip, into: store)
            XCTFail("Expected missingFilesInZipPack for non-cert ZIP")
        } catch let err as CertImportError {
            guard case .missingFilesInZipPack = err else {
                XCTFail("Expected missingFilesInZipPack, got \(err)")
                return
            }
        }
        XCTAssertEqual(store.certificates.count, initialCount + 1)

        // 3. Cert pack with unknown password must extract staging files and throw passwordRequiredForPack
        let lockedP12 = try XCTUnwrap(
            MobileProvisionParser._createPBES2PKCS12ForTesting(commonName: "Locked Async Cert", password: "unique-secret-987")
        )
        let lockedSrc = tmp.appendingPathComponent("LockedPack", isDirectory: true)
        try fm.createDirectory(at: lockedSrc, withIntermediateDirectories: true)
        try lockedP12.write(to: lockedSrc.appendingPathComponent("locked.p12"))
        try provData.write(to: lockedSrc.appendingPathComponent("locked.mobileprovision"))
        let lockedZip = tmp.appendingPathComponent("locked-pack.zip")
        try ArchiveAndDebTool.compressDirectory(lockedSrc, to: lockedZip, level: .fast, shouldKeepParent: true)

        do {
            _ = try await MobileProvisionParser.importCertificatePackAsync(from: lockedZip, into: store)
            XCTFail("Expected passwordRequiredForPack for locked cert pack")
        } catch CertImportError.passwordRequiredForPack(let savedP12, let savedProv) {
            defer {
                try? fm.removeItem(at: savedP12)
                try? fm.removeItem(at: savedProv)
            }
            XCTAssertTrue(fm.fileExists(atPath: savedP12.path))
            XCTAssertTrue(fm.fileExists(atPath: savedProv.path))
        }
    }

    @MainActor
    func testModifyOnlyModeRepacksUnsignedIPAWithoutCodeSigning() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("tsign-modify-only-\(UUID().uuidString)", isDirectory: true)
        let appDir = tmp.appendingPathComponent("Payload/SampleApp.app", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let info: [String: Any] = [
            "CFBundleDisplayName": "Original App",
            "CFBundleName": "SampleApp",
            "CFBundleIdentifier": "com.example.sample",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "CFBundleExecutable": "SampleApp"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: appDir.appendingPathComponent("Info.plist"))
        // Minimal non-Mach-O placeholder executable (Modify-Only skips Zsign code signing)
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]).write(to: appDir.appendingPathComponent("SampleApp"))

        let srcIPA = tmp.appendingPathComponent("SampleApp.ipa")
        try ArchiveAndDebTool.compressDirectory(tmp.appendingPathComponent("Payload"), to: srcIPA, level: .fast, shouldKeepParent: true)

        let store = WorkspaceStore.shared
        let imported = try await ArchiveAndDebTool.importIPAAsync(from: srcIPA, into: store, isSigned: false)
        defer { store.deleteIPA(imported) }

        var opts = SigningOptions()
        opts.signingMode = .onlyModify
        opts.adHocSign = false
        opts.displayName = "Patched Name"
        opts.bundleIdentifier = "com.example.sample.mod"
        opts.fixupARM64eSlices = false
        XCTAssertEqual(opts.effectiveExecutionMode, .onlyModify)

        let modified = try await TSignEngine.shared.signIPA(item: imported, certificate: nil, options: opts, store: store)
        defer { store.deleteIPA(modified) }

        XCTAssertFalse(modified.isSigned, "Modify-Only output must remain unsigned so UI never triggers OTA install")
        XCTAssertEqual(modified.displayName, "Patched Name")
        XCTAssertEqual(modified.bundleIdentifier, "com.example.sample.mod")
        XCTAssertEqual(modified.signedWithCertName, "Modified")
        XCTAssertTrue(fm.fileExists(atPath: store.ipaURL(for: modified).path))
        XCTAssertTrue(store.ipaURL(for: modified).path.hasPrefix(store.ipasDir.path))
    }

    @MainActor
    func testImportCertificatePackAsyncHardeningOversizedP12BackslashTraversalAndNoTempLeak() async throws {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("tsign-cert-adv-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }
        let isolatedStore = WorkspaceStore(baseDirectory: tmpRoot.appendingPathComponent("ws", isDirectory: true))

        // 1. Oversized bogus .p12 (> 8 MB) inside a .zip must be rejected by central-directory pre-scan without OOM
        let bigSrc = tmpRoot.appendingPathComponent("BigBogus", isDirectory: true)
        try fm.createDirectory(at: bigSrc, withIntermediateDirectories: true)
        try Data(repeating: 0x00, count: 9 * 1024 * 1024).write(to: bigSrc.appendingPathComponent("huge.p12"))
        try Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict/></plist>".utf8)
            .write(to: bigSrc.appendingPathComponent("a.mobileprovision"))
        let bigZip = tmpRoot.appendingPathComponent("big-bogus.zip")
        try ArchiveAndDebTool.compressDirectory(bigSrc, to: bigZip, level: .fast, shouldKeepParent: false)

        do {
            _ = try await MobileProvisionParser.importCertificatePackAsync(from: bigZip, into: isolatedStore)
            XCTFail("Expected missingFilesInZipPack when .p12 exceeds safe size cap")
        } catch let err as CertImportError {
            guard case .missingFilesInZipPack = err else {
                XCTFail("Expected missingFilesInZipPack, got \(err)")
                return
            }
        }

        // 2. WiFiUploaderServer receiving a password-locked cert pack must NOT leak pack-* temp files
        let provDict: [String: Any] = [
            "Name": "Locked Profile",
            "TeamName": "Lab",
            "TeamIdentifier": ["LAB1234567"],
            "AppIDName": "Wildcard",
            "ExpirationDate": Date().addingTimeInterval(86400 * 90),
            "Entitlements": ["application-identifier": "LAB1234567.*"]
        ]
        let provData = try PropertyListSerialization.data(fromPropertyList: provDict, format: .xml, options: 0)
        let lockedP12 = try XCTUnwrap(
            MobileProvisionParser._createPBES2PKCS12ForTesting(commonName: "WiFi Locked Cert", password: "unlisted-pw-777")
        )
        let lockedSrc = tmpRoot.appendingPathComponent("WiFiLocked", isDirectory: true)
        try fm.createDirectory(at: lockedSrc, withIntermediateDirectories: true)
        try lockedP12.write(to: lockedSrc.appendingPathComponent("cert.p12"))
        try provData.write(to: lockedSrc.appendingPathComponent("cert.mobileprovision"))
        let lockedZip = tmpRoot.appendingPathComponent("locked-wifi.zip")
        try ArchiveAndDebTool.compressDirectory(lockedSrc, to: lockedZip, level: .fast, shouldKeepParent: false)
        let lockedBytes = try Data(contentsOf: lockedZip)

        let wifi = WiFiUploaderServer()
        wifi.start(port: 0, store: isolatedStore)
        defer { wifi.stop() }
        for _ in 0..<30 {
            if wifi.activePort > 0 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(wifi.activePort, 0)

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(wifi.activePort)/upload")!)
        req.httpMethod = "POST"
        req.setValue("locked-wifi.zip", forHTTPHeaderField: "X-File-Name")
        req.setValue("\(lockedBytes.count)", forHTTPHeaderField: "Content-Length")
        req.httpBody = lockedBytes
        let (_, resp) = try await session.data(for: req)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)

        let remainingTemps = (try? fm.contentsOfDirectory(at: isolatedStore.tempDir, includingPropertiesForKeys: nil)) ?? []
        let leakedPacks = remainingTemps.filter { $0.lastPathComponent.hasPrefix("pack-") }
        XCTAssertTrue(leakedPacks.isEmpty, "WiFiUploaderServer leaked staged pack-* temp files: \(leakedPacks)")
        XCTAssertTrue(fm.fileExists(atPath: isolatedStore.downloadsDir.appendingPathComponent("locked-wifi.zip").path))

        // 3. Off-main copy helper returns valid sandboxed copy
        let copied = await TSignDocumentPicker.copyToTempSandboxAsync(lockedZip, tempDir: isolatedStore.tempDir)
        defer { try? fm.removeItem(at: copied) }
        XCTAssertTrue(fm.fileExists(atPath: copied.path))
        XCTAssertTrue(copied.path.hasPrefix(isolatedStore.tempDir.path))
    }

    // MARK: - v2.4.0 Feature Verification Tests

    func testAPTPackagesParserPlainGzipDedupAndJSONFeed() throws {
        let packagesText = """
        Package: com.poomsmart.youpip
        Name: YouPiP
        Version: 1.8.0
        Section: Tweaks
        Author: PoomSmart
        Description: Native Picture in Picture for YouTube
         Supports iOS 17+
        Size: 52400
        Filename: ./debs/youpip_1.8.0.deb

        Package: com.poomsmart.youpip
        Name: YouPiP
        Version: 1.9.2
        Section: Tweaks
        Author: PoomSmart
        Description: Native Picture in Picture for YouTube (Updated)
        Size: 61200
        Filename: debs/youpip_1.9.2.deb

        Package: com.example.abs
        Name: DirectTweak
        Version: 2.0
        Filename: https://cdn.example.com/direct.deb
        """

        let parsed = APTPackagesParser.parse(text: packagesText, repoName: "PoomSmart", baseURL: "https://poomsmart.github.io/repo")
        XCTAssertEqual(parsed.count, 2)

        let youpip = try XCTUnwrap(parsed.first(where: { $0.packageID == "com.poomsmart.youpip" }))
        XCTAssertEqual(youpip.version, "1.9.2", "Expected newer SemVer stanza to supersede older duplicate")
        XCTAssertEqual(youpip.downloadURL, "https://poomsmart.github.io/repo/debs/youpip_1.9.2.deb")
        XCTAssertEqual(youpip.size, 61200)

        let absPkg = try XCTUnwrap(parsed.first(where: { $0.packageID == "com.example.abs" }))
        XCTAssertEqual(absPkg.downloadURL, "https://cdn.example.com/direct.deb")

        // Real gzip round-trip using zlib deflate
        let plainData = Data(packagesText.utf8)
        var z = z_stream()
        XCTAssertEqual(deflateInit2_(&z, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)), Z_OK)
        defer { deflateEnd(&z) }
        var gzData = Data(count: plainData.count + 256)
        let gzLen: Int = plainData.withUnsafeBytes { inPtr in
            gzData.withUnsafeMutableBytes { outPtr in
                z.next_in = UnsafeMutablePointer(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress!)
                z.avail_in = uInt(plainData.count)
                z.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress!
                z.avail_out = uInt(outPtr.count)
                let rc = deflate(&z, Z_FINISH)
                XCTAssertEqual(rc, Z_STREAM_END)
                return Int(z.total_out)
            }
        }
        gzData.count = gzLen
        let inflated = try XCTUnwrap(APTPackagesParser.gunzipIfNeeded(gzData))
        XCTAssertEqual(inflated, plainData)

        // JSON tweak feed support
        let jsonFeed = #"{"tweaks":[{"id":"com.test.satella","name":"Satella","version":"2.5","downloadURL":"https://repo.test/satella.deb","size":44000}]}"#
        let jsonParsed = try XCTUnwrap(APTPackagesParser.parseJSON(Data(jsonFeed.utf8), repoName: "JSONRepo", repoURL: "https://repo.test/"))
        XCTAssertEqual(jsonParsed.count, 1)
        XCTAssertEqual(jsonParsed.first?.name, "Satella")
        XCTAssertEqual(jsonParsed.first?.downloadURL, "https://repo.test/satella.deb")
    }

    @MainActor
    func testAntiRevokeDNSGeneratorProfilesAndLoopbackServer() async throws {
        // 1. Local Blackhole mode produces EvaluateConnection + ConnectIfNeeded on OCSP domains + Disconnect fallback
        let blackholeData = try AntiRevokeDNSGenerator.generateProfileData(
            provider: .localBlackhole,
            blockedDomains: ["ocsp.apple.com", "ppq.apple.com"]
        )
        let bhPlist = try XCTUnwrap(PropertyListSerialization.propertyList(from: blackholeData, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(bhPlist["PayloadType"] as? String, "Configuration")
        let bhContent = try XCTUnwrap(bhPlist["PayloadContent"] as? [[String: Any]])
        XCTAssertEqual(bhContent.first?["PayloadType"] as? String, "com.apple.dnsSettings.managed")
        let bhRules = try XCTUnwrap(bhContent.first?["OnDemandRules"] as? [[String: Any]])
        XCTAssertEqual(bhRules.first?["Action"] as? String, "EvaluateConnection")
        XCTAssertEqual(bhRules.last?["Action"] as? String, "Disconnect")

        // 2. NextDNS custom ID mode builds exact DoH URL and routes all DNS via Connect
        let nextData = try AntiRevokeDNSGenerator.generateProfileData(
            provider: .nextdns,
            customEndpointOrID: "ab12cd"
        )
        let nextPlist = try XCTUnwrap(PropertyListSerialization.propertyList(from: nextData, options: [], format: nil) as? [String: Any])
        let nextContent = try XCTUnwrap(nextPlist["PayloadContent"] as? [[String: Any]])
        let dnsSettings = try XCTUnwrap(nextContent.first?["DNSSettings"] as? [String: Any])
        XCTAssertEqual(dnsSettings["ServerURL"] as? String, "https://dns.nextdns.io/ab12cd")

        // 3. Loopback .mobileconfig install server responds with Apple configuration profile MIME type
        let server = MobileConfigInstallServer.shared
        let url = try await server.serve(profileData: blackholeData, fileName: "test-dns.mobileconfig")
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (respData, resp) = try await session.data(from: url)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "application/x-apple-aspen-config")
        XCTAssertEqual(respData, blackholeData)
    }

    func testSourceEngineMirrorGroupingAndMultiFormatScreenshots() throws {
        let repoAJSON = """
        {
          "name": "Repo Alpha",
          "apps": [
            {
              "name": "SpotC",
              "bundleIdentifier": "com.spotify.client",
              "developerName": "Alpha",
              "localizedDescription": "Short",
              "screenshots": ["https://cdn.example.com/s1.png"],
              "versions": [{"version": "8.9.10", "date": "2026-10-01", "downloadURL": "https://alpha.test/spot.ipa"}]
            }
          ]
        }
        """
        let repoBJSON = """
        {
          "name": "Repo Beta",
          "apps": [
            {
              "name": "SpotC",
              "bundleIdentifier": "com.spotify.client",
              "developerName": "Beta",
              "localizedDescription": "Much richer description from Repo Beta",
              "screenshots": { "iphone": ["https://cdn.example.com/b1.png", "https://cdn.example.com/b2.png"] },
              "versions": [{"version": "9.0.1", "date": "2026-12-01", "downloadURL": "https://beta.test/spot.ipa"}]
            }
          ]
        }
        """

        let resA = try XCTUnwrap(SourceEngine.decodeRepoData(Data(repoAJSON.utf8), sourceID: UUID(), fallbackName: "Alpha", sourceURL: "https://alpha.test/repo.json"))
        let resB = try XCTUnwrap(SourceEngine.decodeRepoData(Data(repoBJSON.utf8), sourceID: UUID(), fallbackName: "Beta", sourceURL: "https://beta.test/repo.json"))
        XCTAssertEqual(resA.apps.first?.screenshotURLs, ["https://cdn.example.com/s1.png"])
        XCTAssertEqual(resB.apps.first?.screenshotURLs.count, 2)

        let merged = SourceEngine.deduplicateAndSort(resA.apps + resB.apps)
        XCTAssertEqual(merged.count, 1, "Same bundleIdentifier across 2 repos must collapse into 1 app with 2 mirrors")
        let primary = try XCTUnwrap(merged.first)
        XCTAssertEqual(primary.latestVersion?.version, "9.0.1")
        XCTAssertEqual(primary.sourceName, "Repo Beta")
        XCTAssertEqual(primary.mirrors.count, 2)
        XCTAssertEqual(primary.screenshotURLs.count, 2)
        XCTAssertEqual(primary.localizedDescription, "Much richer description from Repo Beta")
    }

    func testSourceBundleQRDeepLinkRoundTrip() throws {
        let sources = [
            RepoSource(name: "A", url: "https://apps.altstore.io", isEnabled: true),
            RepoSource(name: "B", url: "https://ipa.cypwn.xyz/cypwn.json", isEnabled: true),
            RepoSource(name: "Disabled", url: "https://repository.apptesters.org", isEnabled: false)
        ]
        let linkString = SourceEngine.exportSourcesDeepLink(sources: sources)
        XCTAssertTrue(linkString.hasPrefix("tsign://import-sources?data="))

        let url = try XCTUnwrap(URL(string: linkString))
        guard case .importSources(let rawData) = ShareDeepLinkParser.parse(url) else {
            XCTFail("Expected .importSources deep link")
            return
        }
        let decoded = SourceEngine.decodeSourcesDeepLinkPayload(rawData)
        let parsed = SourceImportParser.parse(decoded)
        XCTAssertEqual(parsed.urls, ["https://apps.altstore.io", "https://ipa.cypwn.xyz/cypwn.json"])
    }

    @MainActor
    func testWorkspaceBackupExportAndImportRestoreRoundTrip() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("tsign-backup-rt-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let storeA = WorkspaceStore(baseDirectory: tmp.appendingPathComponent("wsA", isDirectory: true))
        let tweakFile = storeA.tweaksDir.appendingPathComponent("DemoTweak.dylib")
        try Data("dylib-bytes".utf8).write(to: tweakFile)
        storeA.upsertTweak(name: "DemoTweak.dylib", fileName: "DemoTweak.dylib", kind: .dylib, fileSize: 11)
        storeA.presets.append(SigningPreset(name: "GamePreset", options: SigningOptions()))
        storeA.savePresets()

        let backupZip = try storeA.exportWorkspaceBackup()
        XCTAssertTrue(fm.fileExists(atPath: backupZip.path))

        let storeB = WorkspaceStore(baseDirectory: tmp.appendingPathComponent("wsB", isDirectory: true))
        XCTAssertTrue(storeB.tweaks.isEmpty)
        XCTAssertTrue(storeB.presets.isEmpty)

        let summary = try await storeB.importWorkspaceBackupAsync(from: backupZip)
        XCTAssertEqual(summary.restoredTweaks, 1)
        XCTAssertEqual(summary.restoredPresets, 1)
        XCTAssertEqual(storeB.tweaks.first?.fileName, "DemoTweak.dylib")
        XCTAssertTrue(fm.fileExists(atPath: storeB.tweaksDir.appendingPathComponent("DemoTweak.dylib").path))

        // Invalid non-T-Sign zip must throw BackupRestoreError.invalidArchive
        let junkDir = tmp.appendingPathComponent("junk", isDirectory: true)
        try fm.createDirectory(at: junkDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: junkDir.appendingPathComponent("readme.txt"))
        let junkZip = tmp.appendingPathComponent("junk.zip")
        try ArchiveAndDebTool.compressDirectory(junkDir, to: junkZip, level: .fast, shouldKeepParent: false)
        do {
            _ = try await storeB.importWorkspaceBackupAsync(from: junkZip)
            XCTFail("Expected invalidArchive error for non-T-Sign ZIP")
        } catch {
            // Expected
        }
    }

    @MainActor
    func testBundledDefaultSourcesAndTweakReposIntegrity() throws {
        let sourcesURL = try XCTUnwrap(Bundle.main.url(forResource: "DefaultSources", withExtension: "json"))
        let sourcesObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: sourcesURL)) as? [String: Any])
        let sourceEntries = try XCTUnwrap(sourcesObj["sources"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(sourceEntries.count, 25)
        let mega = sourceEntries.first(where: { ($0["url"] as? String)?.contains("apptesters.org") == true })
        XCTAssertEqual(mega?["enabled"] as? Bool, false, "AppTesters 11 MB Mega Repo must default to disabled for instant startup")

        let tweaksURL = try XCTUnwrap(Bundle.main.url(forResource: "DefaultTweakRepos", withExtension: "json"))
        let tweaksObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tweaksURL)) as? [String: Any])
        let tweakEntries = try XCTUnwrap(tweaksObj["repos"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(tweakEntries.count, 8)
        for entry in tweakEntries {
            let pkgURL = try XCTUnwrap(entry["packagesURL"] as? String)
            XCTAssertTrue(pkgURL.hasPrefix("https://"), "Tweak repo must use HTTPS: \(pkgURL)")
        }
    }

    func testLegacyRepoSourceAndStoreAppCodableBackwardCompat() throws {
        let legacySourceJSON = #"{"id":"11111111-1111-1111-1111-111111111111","name":"AltStore","url":"https://apps.altstore.io","category":"Official","isEnabled":true,"appCount":10}"#
        let src = try JSONDecoder().decode(RepoSource.self, from: Data(legacySourceJSON.utf8))
        XCTAssertEqual(src.name, "AltStore")
        XCTAssertNil(src.latencyMs)

        let legacyAppJSON = #"{"name":"Delta","bundleIdentifier":"com.rileytestut.Delta","screenshotURLs":[],"versions":[{"version":"1.6","downloadURL":"https://example.com/delta.ipa"}],"sourceName":"AltStore","sourceURL":"https://apps.altstore.io"}"#
        let app = try JSONDecoder().decode(StoreApp.self, from: Data(legacyAppJSON.utf8))
        XCTAssertEqual(app.mirrors.count, 1)
        XCTAssertEqual(app.mirrors.first?.sourceName, "AltStore")
    }

    func testShareOpenURLDispatcherObjCBlockABISafety() throws {
        final class MockApplicationResponder: NSObject {
            var receivedURL: URL?
            var receivedOptions: [AnyHashable: Any]?

            @objc(openURL:options:completionHandler:)
            func openURL(_ url: NSURL, options: NSDictionary, completionHandler: (@convention(block) (Bool) -> Void)?) {
                receivedURL = url as URL
                receivedOptions = options as? [AnyHashable: Any]
                completionHandler?(true)
            }
        }

        let mock = MockApplicationResponder()
        let targetURL = try XCTUnwrap(URL(string: "tsign://share-import?port=51234&token=abc123&mode=confirm&count=1"))
        let exp = expectation(description: "Obj-C block completion called")
        var callbackResult = false

        let dispatched = ShareOpenURLDispatcher.invokeOpenURL(on: mock, url: targetURL, options: ["fromTest": true]) { ok in
            callbackResult = ok
            exp.fulfill()
        }

        wait(for: [exp], timeout: 2.0)
        XCTAssertTrue(dispatched)
        XCTAssertTrue(callbackResult)
        XCTAssertEqual(mock.receivedURL, targetURL)
        XCTAssertEqual(mock.receivedOptions?["fromTest"] as? Bool, true)

        // Non-conforming responder must return false cleanly
        let dummy = NSObject()
        XCTAssertFalse(ShareOpenURLDispatcher.invokeOpenURL(on: dummy, url: targetURL) { _ in })

        // Verify `.confirm` mode round-trips through ShareDeepLinkParser
        guard case .shareImport(let port, let token, let mode, let count) = ShareDeepLinkParser.parse(targetURL) else {
            XCTFail("Expected .shareImport with .confirm mode")
            return
        }
        XCTAssertEqual(port, 51234)
        XCTAssertEqual(token, "abc123")
        XCTAssertEqual(mode, .confirm)
        XCTAssertEqual(count, 1)
    }

    func testExplicitCertificateBundleIDParsingAndLegacyFallback() {
        let explicitDirect = CertificateRecord(
            name: "Explicit Cert",
            teamName: "Team",
            teamID: "HH34UVC32L",
            appIDName: "Pisces9618Dusk5616",
            applicationIdentifier: "HH34UVC32L.app.pisces9618.dusk5616",
            expirationDate: Date().addingTimeInterval(86400 * 30),
            isWildcard: false,
            p12FileName: "a.p12",
            provisionFileName: "a.mobileprovision",
            password: "1"
        )
        XCTAssertEqual(explicitDirect.explicitBundleID, "app.pisces9618.dusk5616")

        // Pre-v2.4.1 cert without applicationIdentifier field falls back to entitlementsSummary["application-identifier"]
        let explicitLegacy = CertificateRecord(
            name: "Legacy Explicit Cert",
            teamName: "Team",
            teamID: "HH34UVC32L",
            appIDName: "Pisces9618Dusk5616",
            applicationIdentifier: nil,
            expirationDate: Date().addingTimeInterval(86400 * 30),
            isWildcard: false,
            p12FileName: "b.p12",
            provisionFileName: "b.mobileprovision",
            password: "1",
            entitlementsSummary: ["application-identifier": "HH34UVC32L.app.pisces9618.dusk5616"]
        )
        XCTAssertEqual(explicitLegacy.explicitBundleID, "app.pisces9618.dusk5616")

        let wildcardCert = CertificateRecord(
            name: "Wildcard Cert",
            teamName: "Team",
            teamID: "HH34UVC32L",
            appIDName: "*",
            applicationIdentifier: "HH34UVC32L.*",
            expirationDate: Date().addingTimeInterval(86400 * 30),
            isWildcard: true,
            p12FileName: "c.p12",
            provisionFileName: "c.mobileprovision",
            password: "1"
        )
        XCTAssertNil(wildcardCert.explicitBundleID)
    }

    func testMachOPatcherSanitizesExplicitProfileWildcardsAndArrayEnvs() throws {
        let binEntXML = try PropertyListSerialization.data(
            fromPropertyList: ["application-identifier": "OLDTEAM123.com.tapps.tbrowser.companion"],
            format: .xml,
            options: 0
        )
        let explicitProvEntitlements: [String: Any] = [
            "application-identifier": "HH34UVC32L.app.pisces9618.dusk5616",
            "com.apple.developer.team-identifier": "HH34UVC32L",
            "com.apple.developer.associated-domains": "*",
            "com.apple.developer.ClassKit-environment": ["production"],
            "com.apple.developer.devicecheck.appattest-environment": ["development", "production"],
            "com.apple.developer.in-app-payments": [String](),
            "com.apple.developer.pass-type-identifiers": ["HH34UVC32L.*"],
            "com.apple.developer.ubiquity-container-identifiers": ["HH34UVC32L.*"],
            "com.apple.developer.ubiquity-kvstore-identifier": "HH34UVC32L.*",
            "com.apple.developer.system-extension.install": true,
            "com.apple.security.application-groups": ["group.f1d50a4227e914cd.1"],
            "keychain-access-groups": ["HH34UVC32L.*", "com.apple.token"]
        ]

        let merged = try MachOPatcher.mergeEntitlements(
            binaryEntitlementsXML: binEntXML,
            provisionEntitlements: explicitProvEntitlements,
            teamID: "HH34UVC32L",
            bundleID: "app.pisces9618.dusk5616"
        )
        let dict = try XCTUnwrap(PropertyListSerialization.propertyList(from: merged, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(dict["application-identifier"] as? String, "HH34UVC32L.app.pisces9618.dusk5616")
        XCTAssertEqual(dict["com.apple.developer.ubiquity-kvstore-identifier"] as? String, "HH34UVC32L.app.pisces9618.dusk5616")
        XCTAssertEqual(dict["com.apple.developer.ClassKit-environment"] as? String, "production")
        XCTAssertEqual(dict["com.apple.developer.devicecheck.appattest-environment"] as? String, "production")
        XCTAssertNil(dict["com.apple.developer.associated-domains"])
        XCTAssertNil(dict["com.apple.developer.in-app-payments"])
        XCTAssertNil(dict["com.apple.developer.pass-type-identifiers"])
        XCTAssertNil(dict["com.apple.developer.ubiquity-container-identifiers"])
        XCTAssertNil(dict["com.apple.developer.system-extension.install"])
        XCTAssertEqual(dict["com.apple.security.application-groups"] as? [String], ["group.f1d50a4227e914cd.1"])
        XCTAssertEqual(dict["keychain-access-groups"] as? [String], ["HH34UVC32L.app.pisces9618.dusk5616", "com.apple.token"])
    }
}
