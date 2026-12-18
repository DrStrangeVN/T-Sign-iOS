// language: Swift, file: AppUpdateManager.swift, target: iOS 17+ / Swift 5.9

import Foundation
import SwiftUI
import UIKit
import UserNotifications

public enum SelfUpdateStrategy: String, CaseIterable, Sendable {
    case inPlaceOTA
    case sideBySideOTA
    case exportIPA

    public func label(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.inPlaceOTA, .vi): return "Cập nhật đè qua OTA (Giữ dữ liệu)"
        case (.inPlaceOTA, .en): return "In-Place OTA Update (Keep Data)"
        case (.sideBySideOTA, .vi): return "Cài song song (Đổi Bundle ID)"
        case (.sideBySideOTA, .en): return "Install Side-by-Side (New ID)"
        case (.exportIPA, .vi): return "Tải & Chia sẻ IPA (TrollStore)"
        case (.exportIPA, .en): return "Download & Share IPA (TrollStore)"
        }
    }
}

public enum UpdateInstallStage: Equatable, Sendable {
    case idle
    case downloading(progress: Double, bytesPerSecond: Double)
    case verifying
    case signing(String)
    case hostingOTA
    case readyToInstall(itmsURL: URL?, installPageURL: URL?, signedIPAURL: URL)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .signing, .hostingOTA:
            return true
        default:
            return false
        }
    }
}

public enum UpdateCheckError: LocalizedError {
    case invalidResponse
    case missingIPAAsset
    case checksumMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Phản hồi kiểm tra cập nhật không hợp lệ."
        case .missingIPAAsset:
            return "Bản phát hành chưa đính kèm tệp cài đặt .ipa."
        case .checksumMismatch(let expected, let actual):
            return "Tệp cập nhật không khớp SHA-256 (kỳ vọng \(expected.prefix(12))…, nhận \(actual.prefix(12))…)."
        }
    }
}

/// High-speed native `URLSessionDownloadDelegate` wrapper for streaming release IPAs to disk without blocking MainActor.
private final class ReleaseStreamDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var onProgress: (@Sendable (Double, Double) -> Void)?
    private var destinationURL: URL?
    private var lastTime = Date()
    private var lastBytes: Int64 = 0
    private var session: URLSession?

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        onProgress = nil
        lock.unlock()

        activeSession?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }

    private func cancelActiveSession() {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        onProgress = nil
        lock.unlock()

        activeSession?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    func download(
        url: URL,
        userAgent: String,
        to destURL: URL,
        onProgress: @escaping @Sendable (Double, Double) -> Void
    ) async throws -> URL {
        lock.lock()
        self.destinationURL = destURL
        self.onProgress = onProgress
        self.lastTime = Date()
        self.lastBytes = 0
        lock.unlock()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.timeoutIntervalForResource = 600
                let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)

                lock.lock()
                self.continuation = cont
                self.session = urlSession
                lock.unlock()

                var req = URLRequest(url: url)
                req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                urlSession.downloadTask(with: req).resume()
            }
        } onCancel: { [weak self] in
            self?.cancelActiveSession()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        let elapsed = now.timeIntervalSince(lastTime)
        var callback: (@Sendable (Double, Double) -> Void)?
        var speed: Double = 0
        if elapsed >= 0.12 {
            speed = Double(max(0, totalBytesWritten - lastBytes)) / elapsed
            lastTime = now
            lastBytes = totalBytesWritten
            callback = onProgress
        }
        lock.unlock()

        if let callback {
            let pct = totalBytesExpectedToWrite > 0
                ? min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
                : 0
            callback(pct, speed)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock()
        let destURL = destinationURL
        lock.unlock()

        guard let destURL else {
            finish(with: .failure(URLError(.cannotCreateFile)))
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(URLError(.badServerResponse)))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destURL)
            try FileManager.default.moveItem(at: location, to: destURL)
            finish(with: .success(destURL))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        finish(with: .failure(error))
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
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.3.0"
    }

    public var currentBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "6"
    }

    private init() {}

    // MARK: - Pure Testable Parsers

    nonisolated public static func extractSHA256(from text: String) -> String? {
        let pattern = #"(?i)sha-?256[:\s`]*([0-9a-f]{64})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range]).lowercased()
    }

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

        let digestFromAsset: String? = (ipaAsset["digest"] as? String).flatMap { raw in
            let stripped = raw.replacingOccurrences(of: "sha256:", with: "")
            return stripped.count == 64 ? stripped.lowercased() : nil
        }
        let sha256 = digestFromAsset ?? extractSHA256(from: body)

        return AppReleaseUpdate(
            version: cleanVersion,
            tagName: tagName,
            title: title,
            releaseNotes: body,
            downloadURL: dlURL,
            publishedAt: publishedAt,
            fileSize: size,
            htmlURL: htmlURL,
            sha256: sha256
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

        let sha = (latest["sha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return AppReleaseUpdate(
            version: SemVer.clean(version),
            tagName: "v\(SemVer.clean(version))",
            title: "T-Sign v\(SemVer.clean(version))",
            releaseNotes: (latest["localizedDescription"] as? String) ?? "",
            downloadURL: dlURL,
            publishedAt: latest["date"] as? String,
            fileSize: size,
            htmlURL: URL(string: "https://github.com/DrStrangeVN/T-Sign-iOS/releases"),
            sha256: (sha?.count == 64) ? sha : nil
        )
    }

    /// Selects the newest candidate from GitHub Releases and `app-repo.json` (resilient to API rate limits or CDN lag).
    nonisolated public static func pickNewestRelease(_ candidates: [AppReleaseUpdate]) -> AppReleaseUpdate? {
        candidates.max { a, b in
            SemVer.compare(a.version, b.version) == .orderedAscending
        }
    }

    // MARK: - Update Check

    public func checkForUpdatesIfStale(minInterval: TimeInterval = 1800, store: WorkspaceStore = .shared) async {
        if let last = lastCheckedDate, Date().timeIntervalSince(last) < minInterval {
            return
        }
        await checkForUpdates(manual: false, store: store)
    }

    public func checkForUpdates(manual: Bool = false, store: WorkspaceStore = .shared) async {
        guard !isChecking else { return }
        if !manual && !store.autoCheckUpdates { return }

        isChecking = true
        lastCheckError = nil
        defer {
            isChecking = false
            lastCheckedDate = Date()
        }

        let ua = "T-Sign/\(currentVersion)"
        var candidates: [AppReleaseUpdate] = []
        var networkError: String?

        async let ghResult: AppReleaseUpdate? = {
            do {
                var req = URLRequest(url: Self.githubLatestReleaseURL)
                req.timeoutInterval = 10
                req.cachePolicy = .reloadIgnoringLocalCacheData
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                req.setValue(ua, forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    return try Self.parseGitHubReleaseJSON(data)
                }
            } catch {}
            return nil
        }()

        async let repoResult: (update: AppReleaseUpdate?, err: String?) = {
            do {
                var req = URLRequest(url: Self.fallbackRepoURL)
                req.timeoutInterval = 10
                req.cachePolicy = .reloadIgnoringLocalCacheData
                req.setValue(ua, forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    return (try Self.parseRepoFallbackJSON(data), nil)
                }
            } catch {
                return (nil, error.localizedDescription)
            }
            return (nil, nil)
        }()

        if let gh = await ghResult { candidates.append(gh) }
        let repo = await repoResult
        if let r = repo.update { candidates.append(r) }
        networkError = repo.err

        guard let candidate = Self.pickNewestRelease(candidates) else {
            if manual {
                lastCheckError = networkError ?? (store.language == .vi ? "Không kết nối được máy chủ phát hành." : "Unable to reach update server.")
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

    public func resetStage() {
        updateStage = .idle
    }

    // MARK: - 1-Tap Self-OTA Download -> Verify -> Sign -> Install

    public func performSelfOTAUpdate(
        update: AppReleaseUpdate,
        certificate: CertificateRecord?,
        adhoc: Bool,
        strategy: SelfUpdateStrategy = .inPlaceOTA,
        store: WorkspaceStore = .shared
    ) async {
        guard !updateStage.isBusy else { return }
        updateStage = .downloading(progress: 0.0, bytesPerSecond: 0)
        store.appendLog("Updater", "Bắt đầu tải T-Sign \(update.tagName) (\(strategy.rawValue))...", level: .info)

        BackgroundKeepAlive.shared.retain(reason: "self-update", enabled: store.keepAliveEnabled)
        defer {
            BackgroundKeepAlive.shared.release(reason: "self-update")
        }

        do {
            let destURL = store.downloadsDir.appendingPathComponent("T-Sign-\(update.version)-update.ipa")
            let downloader = ReleaseStreamDownloader()
            let downloadedURL = try await downloader.download(
                url: update.downloadURL,
                userAgent: "T-Sign/\(currentVersion)",
                to: destURL
            ) { [weak self] pct, speed in
                Task { @MainActor in
                    guard let self, case .downloading = self.updateStage else { return }
                    self.updateStage = .downloading(progress: pct, bytesPerSecond: speed)
                }
            }

            if let expectedSHA = update.sha256, !expectedSHA.isEmpty {
                updateStage = .verifying
                let actualSHA = await Task.detached(priority: .userInitiated) {
                    ArchiveAndDebTool.sha256Hex(of: downloadedURL) ?? ""
                }.value
                if actualSHA.isEmpty || actualSHA.lowercased() != expectedSHA.lowercased() {
                    try? FileManager.default.removeItem(at: downloadedURL)
                    throw UpdateCheckError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
                }
            }

            updateStage = .signing(store.language == .vi ? "Đang nhập & chuẩn bị gói cập nhật..." : "Preparing update package...")
            let importedRaw = try await ArchiveAndDebTool.importIPAAsync(from: downloadedURL, into: store, isSigned: false)
            try? FileManager.default.removeItem(at: downloadedURL)

            if strategy == .exportIPA && (adhoc || certificate == nil) {
                // Export raw unsigned/ad-hoc IPA immediately for TrollStore
                let rawURL = store.ipaURL(for: importedRaw)
                updateStage = .readyToInstall(itmsURL: nil, installPageURL: nil, signedIPAURL: rawURL)
                store.appendLog("Updater", "Đã tải xong T-Sign \(update.tagName) để chia sẻ/TrollStore", level: .success)
                return
            }

            let baseBundleID = Bundle.main.bundleIdentifier ?? "com.tsign.ios"
            let cleanVerSlug = update.version.replacingOccurrences(of: ".", with: "")
            let targetBundleID = (strategy == .sideBySideOTA) ? "\(baseBundleID).v\(cleanVerSlug)" : baseBundleID
            let targetName = (strategy == .sideBySideOTA) ? "T-Sign \(update.version)" : "T-Sign"

            var signOptions = SigningOptions.fromDefaults(store.signingDefaults)
            signOptions.displayName = targetName
            signOptions.bundleIdentifier = targetBundleID
            signOptions.version = update.version
            signOptions.adHocSign = adhoc || (certificate == nil)
            signOptions.signingMode = signOptions.adHocSign ? .adHoc : .certificate
            signOptions.ppqProtection = false
            signOptions.ppqRandomSuffix = false
            signOptions.removePlugIns = false
            signOptions.removeWatchApp = false
            signOptions.removeProvisioningAfterSign = false

            updateStage = .signing(store.language == .vi ? "Đang ký T-Sign \(update.version)..." : "Signing T-Sign \(update.version)...")
            let signedItem = try await TSignEngine.shared.signIPA(
                item: importedRaw,
                certificate: signOptions.adHocSign ? nil : certificate,
                options: signOptions,
                store: store
            )
            // Remove temporary unsigned self-update IPA so the Library doesn't accumulate duplicates.
            store.deleteIPA(importedRaw)
            let signedIPAURL = store.ipaURL(for: signedItem)

            if strategy == .exportIPA {
                updateStage = .readyToInstall(itmsURL: nil, installPageURL: nil, signedIPAURL: signedIPAURL)
                store.appendLog("Updater", "Sẵn sàng chia sẻ T-Sign \(update.tagName) đã ký", level: .success)
                return
            }

            updateStage = .hostingOTA
            try LocalOTAServer.shared.start(for: signedItem, store: store)

            for _ in 0..<30 {
                if LocalOTAServer.shared.itmsURL != nil { break }
                if case .failed(let msg) = LocalOTAServer.shared.state {
                    throw TSignError.zsignFailed(msg)
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }

            if case .failed(let msg) = LocalOTAServer.shared.state {
                throw TSignError.zsignFailed(msg)
            }
            guard let itmsURL = LocalOTAServer.shared.itmsURL else {
                throw TSignError.zsignFailed("Máy chủ OTA nội bộ chưa khởi động kịp.")
            }

            let installPage = LocalOTAServer.shared.installPageURL
            updateStage = .readyToInstall(itmsURL: itmsURL, installPageURL: installPage, signedIPAURL: signedIPAURL)
            store.appendLog("Updater", "Sẵn sàng tự cập nhật OTA T-Sign \(update.tagName) tại cổng \(LocalOTAServer.shared.activePort)", level: .success)

            _ = await UIApplication.shared.open(itmsURL)
        } catch {
            updateStage = .failed(error.localizedDescription)
            store.appendLog("Updater", "Cập nhật OTA thất bại: \(error.localizedDescription)", level: .error)
        }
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
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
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
