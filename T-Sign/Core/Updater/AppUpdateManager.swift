// language: Swift, file: AppUpdateManager.swift, target: iOS 17+ / Swift 5.9

import Foundation
import SwiftUI
import UIKit
import UserNotifications

public enum UpdateInstallStage: Equatable, Sendable {
    case idle
    case downloading(Double)
    case signing(String)
    case hostingOTA
    case readyToInstall(itmsURL: URL, signedIPAURL: URL)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .downloading, .signing, .hostingOTA:
            return true
        default:
            return false
        }
    }
}

public enum UpdateCheckError: LocalizedError {
    case invalidResponse
    case missingIPAAsset

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Phản hồi kiểm tra cập nhật không hợp lệ."
        case .missingIPAAsset:
            return "Bản phát hành chưa đính kèm tệp cài đặt .ipa."
        }
    }
}

@MainActor
public final class AppUpdateManager: ObservableObject {
    public static let shared = AppUpdateManager()

    public static let githubLatestReleaseURL = URL(string: "https://api.github.com/repos/DrStrangeVN/T-Sign-iOS/releases/latest")!
    public static let fallbackRepoURL = URL(string: "https://raw.githubusercontent.com/DrStrangeVN/T-Sign-iOS/main/app-repo.json")!

    @Published public var availableUpdate: AppReleaseUpdate?
    @Published public var isChecking: Bool = false
    @Published public var lastCheckedDate: Date?
    @Published public var lastCheckError: String?
    @Published public var updateStage: UpdateInstallStage = .idle
    @Published public var showUpdateSheet: Bool = false

    public var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
    }

    public var currentBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "2"
    }

    private init() {}

    // MARK: - Pure Testable Parsers

    nonisolated public static func parseGitHubReleaseJSON(_ data: Data) throws -> AppReleaseUpdate {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = obj["tag_name"] as? String else {
            throw UpdateCheckError.invalidResponse
        }
        let cleanVersion = SemVer.clean(tagName)
        let title = (obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "T-Sign \(tagName)"
        let body = (obj["body"] as? String) ?? ""
        let publishedAt = obj["published_at"] as? String
        let htmlURL = (obj["html_url"] as? String).flatMap(URL.init(string:))

        let assets = (obj["assets"] as? [[String: Any]]) ?? []
        guard let ipaAsset = assets.first(where: { asset in
            let name = (asset["name"] as? String ?? "").lowercased()
            return name.hasSuffix(".ipa")
        }),
        let dlString = ipaAsset["browser_download_url"] as? String,
        let dlURL = URL(string: dlString) else {
            throw UpdateCheckError.missingIPAAsset
        }

        let size: Int64?
        if let s = ipaAsset["size"] as? Int64 { size = s }
        else if let s = ipaAsset["size"] as? Int { size = Int64(s) }
        else { size = nil }

        return AppReleaseUpdate(
            version: cleanVersion,
            tagName: tagName,
            title: title,
            releaseNotes: body,
            downloadURL: dlURL,
            publishedAt: publishedAt,
            fileSize: size,
            htmlURL: htmlURL
        )
    }

    nonisolated public static func parseRepoFallbackJSON(_ data: Data) throws -> AppReleaseUpdate? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apps = obj["apps"] as? [[String: Any]],
              let tsignApp = apps.first(where: {
                  (($0["bundleIdentifier"] as? String) ?? "").lowercased() == "com.tsign.ios" ||
                  (($0["name"] as? String) ?? "").lowercased().contains("t-sign")
              }) ?? apps.first,
              let versions = tsignApp["versions"] as? [[String: Any]],
              let latest = versions.first,
              let version = latest["version"] as? String,
              let dlStr = latest["downloadURL"] as? String,
              let dlURL = URL(string: dlStr) else {
            return nil
        }

        let size: Int64?
        if let s = latest["size"] as? Int64 { size = s }
        else if let s = latest["size"] as? Int { size = Int64(s) }
        else { size = nil }

        return AppReleaseUpdate(
            version: SemVer.clean(version),
            tagName: "v\(SemVer.clean(version))",
            title: "T-Sign v\(SemVer.clean(version))",
            releaseNotes: (latest["localizedDescription"] as? String) ?? "",
            downloadURL: dlURL,
            publishedAt: latest["date"] as? String,
            fileSize: size,
            htmlURL: URL(string: "https://github.com/DrStrangeVN/T-Sign-iOS/releases")
        )
    }

    // MARK: - Update Check

    public func checkForUpdates(manual: Bool = false, store: WorkspaceStore = .shared) async {
        guard !isChecking else { return }
        if !manual && !store.autoCheckUpdates { return }

        isChecking = true
        lastCheckError = nil
        defer {
            isChecking = false
            lastCheckedDate = Date()
        }

        var foundUpdate: AppReleaseUpdate?

        // Primary: GitHub Releases Latest API
        do {
            var req = URLRequest(url: Self.githubLatestReleaseURL)
            req.timeoutInterval = 10
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("T-Sign/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                foundUpdate = try Self.parseGitHubReleaseJSON(data)
            }
        } catch {
            // Fall through to app-repo.json fallback
        }

        // Fallback: app-repo.json on main
        if foundUpdate == nil {
            do {
                var req = URLRequest(url: Self.fallbackRepoURL)
                req.timeoutInterval = 10
                req.cachePolicy = .reloadIgnoringLocalCacheData
                req.setValue("T-Sign/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    foundUpdate = try Self.parseRepoFallbackJSON(data)
                }
            } catch {
                if manual {
                    lastCheckError = error.localizedDescription
                }
            }
        }

        guard let candidate = foundUpdate else {
            if manual && lastCheckError == nil {
                lastCheckError = store.language == .vi ? "Không kết nối được máy chủ phát hành." : "Unable to reach update server."
            }
            return
        }

        if SemVer.isNewer(remote: candidate.version, than: currentVersion) {
            if !manual && store.skippedUpdateVersion == candidate.version {
                return
            }
            let wasNil = (availableUpdate == nil)
            availableUpdate = candidate
            store.appendLog("Updater", "Phát hiện bản mới T-Sign \(candidate.tagName) (hiện tại \(currentVersion))", level: .info)
            if wasNil {
                await sendUpdateLocalNotification(for: candidate, lang: store.language)
            }
            if manual {
                showUpdateSheet = true
            }
        } else {
            availableUpdate = nil
            store.appendLog("Updater", "T-Sign \(currentVersion) là phiên bản mới nhất", level: .success)
        }
    }

    public func skipUpdate(_ update: AppReleaseUpdate, store: WorkspaceStore = .shared) {
        store.skippedUpdateVersion = update.version
        availableUpdate = nil
        showUpdateSheet = false
    }

    // MARK: - 1-Tap Self-OTA Download -> Sign -> Install

    public func performSelfOTAUpdate(
        update: AppReleaseUpdate,
        certificate: CertificateRecord?,
        adhoc: Bool,
        store: WorkspaceStore = .shared
    ) async {
        guard !updateStage.isBusy else { return }
        updateStage = .downloading(0.0)
        store.appendLog("Updater", "Bắt đầu tải T-Sign \(update.tagName) cho cập nhật OTA...", level: .info)

        do {
            let downloadedURL = try await downloadReleaseIPA(from: update.downloadURL, version: update.version, store: store)
            updateStage = .signing(store.language == .vi ? "Đang giải nén & bảo toàn Bundle ID..." : "Preparing bundle...")

            let importedRaw = try ArchiveAndDebTool.importIPA(from: downloadedURL, into: store, isSigned: false)

            var signOptions = SigningOptions.fromDefaults(store.signingDefaults)
            signOptions.displayName = "T-Sign"
            // Preserve current running bundle identifier so iOS performs an in-place OTA overwrite keeping app data!
            signOptions.bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.tsign.ios"
            signOptions.version = update.version
            signOptions.adHocSign = adhoc || (certificate == nil)
            signOptions.ppqProtection = false
            signOptions.ppqRandomSuffix = false
            signOptions.removePlugIns = false
            signOptions.removeWatchApp = false

            updateStage = .signing(store.language == .vi ? "Đang ký T-Sign \(update.version)..." : "Signing T-Sign \(update.version)...")
            let signedItem = try await TSignEngine.shared.signIPA(
                item: importedRaw,
                certificate: signOptions.adHocSign ? nil : certificate,
                options: signOptions,
                store: store
            )
            let signedIPAURL = store.ipaURL(for: signedItem)

            updateStage = .hostingOTA
            try LocalOTAServer.shared.start(for: signedItem, store: store)

            // Wait briefly for NWListener to bind active port and mint itms-services URL
            for _ in 0..<25 {
                if LocalOTAServer.shared.itmsURL != nil { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }

            guard let itmsURL = LocalOTAServer.shared.itmsURL else {
                throw TSignError.zsignFailed("Máy chủ OTA nội bộ chưa khởi động kịp.")
            }

            updateStage = .readyToInstall(itmsURL: itmsURL, signedIPAURL: signedIPAURL)
            store.appendLog("Updater", "Sẵn sàng tự cập nhật OTA T-Sign \(update.tagName) tại cổng \(LocalOTAServer.shared.activePort)", level: .success)

            await MainActor.run {
                UIApplication.shared.open(itmsURL)
            }
        } catch {
            updateStage = .failed(error.localizedDescription)
            store.appendLog("Updater", "Cập nhật OTA thất bại: \(error.localizedDescription)", level: .error)
        }
    }

    private func downloadReleaseIPA(from url: URL, version: String, store: WorkspaceStore) async throws -> URL {
        let destURL = store.downloadsDir.appendingPathComponent("T-Sign-\(version)-update.ipa")
        try? FileManager.default.removeItem(at: destURL)

        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        req.setValue("T-Sign/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (asyncBytes, response) = try await URLSession.shared.bytes(for: req)
        let expectedLength = response.expectedContentLength

        FileManager.default.createFile(atPath: destURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var received: Int64 = 0
        var lastReportTime = Date()

        for try await byte in asyncBytes {
            buffer.append(byte)
            received += 1
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                let now = Date()
                if now.timeIntervalSince(lastReportTime) >= 0.08, expectedLength > 0 {
                    updateStage = .downloading(min(0.99, Double(received) / Double(expectedLength)))
                    lastReportTime = now
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
        }
        updateStage = .downloading(1.0)
        return destURL
    }

    // MARK: - Local Notifications (Updates & Cert Expiry)

    public func requestNotificationPermissionIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            return true
        }
        if settings.authorizationStatus == .notDetermined {
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
        return false
    }

    private func sendUpdateLocalNotification(for update: AppReleaseUpdate, lang: AppLanguage) async {
        guard await requestNotificationPermissionIfNeeded() else { return }
        let content = UNMutableNotificationContent()
        content.title = lang == .vi ? "T-Sign \(update.tagName) đã có bản cập nhật" : "T-Sign \(update.tagName) Available"
        content.body = lang == .vi
            ? "Mở T-Sign và chạm Cập nhật ngay để nâng cấp trực tiếp qua OTA."
            : "Open T-Sign and tap Update Now for 1-tap Self-OTA upgrade."
        content.sound = .default

        let req = UNNotificationRequest(identifier: "tsign.update.\(update.version)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(req)
    }

    public func scheduleCertExpiryNotification(for cert: CertificateRecord, lang: AppLanguage = .vi) {
        Task {
            guard await requestNotificationPermissionIfNeeded() else { return }
            let center = UNUserNotificationCenter.current()
            let now = Date()

            for daysBefore in [7, 1] {
                guard let fireDate = Calendar.current.date(byAdding: .day, value: -daysBefore, to: cert.expirationDate),
                      fireDate > now else { continue }
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
                let content = UNMutableNotificationContent()
                content.title = lang == .vi ? "Chứng chỉ sắp hết hạn" : "Certificate Expiring Soon"
                content.body = lang == .vi
                    ? "Chứng chỉ \(cert.name) sẽ hết hạn sau \(daysBefore) ngày."
                    : "\(cert.name) expires in \(daysBefore) day(s)."
                content.sound = .default

                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let id = "tsign.cert.expiry.\(cert.id.uuidString).\(daysBefore)d"
                let req = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
                try? await center.add(req)
            }
        }
    }
}
