// language: Swift, file: TSignCoreTests.swift, target: T-SignTests

import Foundation
import Security
import UniformTypeIdentifiers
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
}
