// language: Swift, file: WorkspaceStore.swift, target: iOS 17+ / Swift 5.9

import Foundation
import SwiftUI
import ZIPFoundation

@MainActor
public final class WorkspaceStore: ObservableObject {
    public static let shared = WorkspaceStore()

    // MARK: - Published State
    @Published public var sources: [RepoSource] = []
    @Published public var tweakRepos: [TweakRepoSource] = []
    @Published public var localIPAs: [LocalIPAItem] = []
    @Published public var certificates: [CertificateRecord] = []
    @Published public var selectedCertificateID: UUID?
    @Published public var tweaks: [TweakItem] = []
    @Published public var presets: [SigningPreset] = []
    @Published public var logs: [ConsoleLogEntry] = []
    @Published public var favoriteAppIDs: Set<String> = []
    @Published public var signingDefaults: SigningDefaults = SigningDefaults() {
        didSet { writeJSON(signingDefaults, to: "signing_defaults.json") }
    }

    // Settings
    @Published public var themeStyle: TAppIOSThemeStyle = .system {
        didSet { UserDefaults.standard.set(themeStyle.rawValue, forKey: "tsign.themeStyle") }
    }
    @Published public var language: AppLanguage = .vi {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "tsign.language") }
    }
    @Published public var biometricLockEnabled: Bool = false {
        didSet { UserDefaults.standard.set(biometricLockEnabled, forKey: "tsign.biometricLock") }
    }
    @Published public var keepAliveEnabled: Bool = true {
        didSet { UserDefaults.standard.set(keepAliveEnabled, forKey: "tsign.keepAlive") }
    }
    @Published public var autoInstallAfterSign: Bool = true {
        didSet { UserDefaults.standard.set(autoInstallAfterSign, forKey: "tsign.autoInstall") }
    }
    @Published public var autoInstallOnShare: Bool = true {
        didSet { UserDefaults.standard.set(autoInstallOnShare, forKey: "tsign.autoInstallOnShare") }
    }
    @Published public var autoTriggerITMSPrompt: Bool = true {
        didSet { UserDefaults.standard.set(autoTriggerITMSPrompt, forKey: "tsign.autoTriggerITMSPrompt") }
    }
    @Published public var autoCheckUpdates: Bool = true {
        didSet { UserDefaults.standard.set(autoCheckUpdates, forKey: "tsign.autoCheckUpdates") }
    }
    @Published public var skippedUpdateVersion: String = "" {
        didSet { UserDefaults.standard.set(skippedUpdateVersion, forKey: "tsign.skippedUpdateVersion") }
    }
    @Published public var activeIconName: String? = nil {
        didSet { UserDefaults.standard.set(activeIconName, forKey: "tsign.activeIcon") }
    }
    @Published public var customBackloopP12FileName: String? = nil {
        didSet { UserDefaults.standard.set(customBackloopP12FileName, forKey: "tsign.customBackloopP12") }
    }
    @Published public var customBackloopDomain: String? = nil {
        didSet { UserDefaults.standard.set(customBackloopDomain, forKey: "tsign.customBackloopDomain") }
    }
    @Published public var hasCompletedOnboarding: Bool = false {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: "tsign.hasCompletedOnboarding") }
    }

    // MARK: - Directories
    public let rootDir: URL
    public let ipasDir: URL
    public let signedDir: URL
    public let certsDir: URL
    public let tweaksDir: URL
    public let downloadsDir: URL
    public let iconsDir: URL
    public let backupsDir: URL
    public let extractedDir: URL
    public let tempDir: URL
    public let logsDir: URL
    private let stateDir: URL

    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(baseDirectory: URL? = nil) {
        let docs = baseDirectory ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.rootDir = docs.appendingPathComponent("T-Sign", isDirectory: true)
        self.ipasDir = rootDir.appendingPathComponent("IPAs", isDirectory: true)
        self.signedDir = rootDir.appendingPathComponent("Signed", isDirectory: true)
        self.certsDir = rootDir.appendingPathComponent("Certificates", isDirectory: true)
        self.tweaksDir = rootDir.appendingPathComponent("Tweaks", isDirectory: true)
        self.downloadsDir = rootDir.appendingPathComponent("Downloads", isDirectory: true)
        self.iconsDir = rootDir.appendingPathComponent("Icons", isDirectory: true)
        self.backupsDir = rootDir.appendingPathComponent("Backups", isDirectory: true)
        self.extractedDir = rootDir.appendingPathComponent("Extracted", isDirectory: true)
        self.tempDir = rootDir.appendingPathComponent("Temp", isDirectory: true)
        self.logsDir = rootDir.appendingPathComponent("Logs", isDirectory: true)
        self.stateDir = rootDir.appendingPathComponent(".state", isDirectory: true)

        createDirectories()
        loadUserDefaults()
        loadPersistedState()
    }

    private func createDirectories() {
        for dir in [rootDir, ipasDir, signedDir, certsDir, tweaksDir, downloadsDir, iconsDir, backupsDir, extractedDir, tempDir, logsDir, stateDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func loadUserDefaults() {
        if let rawTheme = UserDefaults.standard.string(forKey: "tsign.themeStyle"),
           let parsedTheme = TAppIOSThemeStyle(rawValue: rawTheme) {
            themeStyle = parsedTheme
        }
        if let rawLang = UserDefaults.standard.string(forKey: "tsign.language"),
           let parsedLang = AppLanguage(rawValue: rawLang) {
            language = parsedLang
        }
        biometricLockEnabled = UserDefaults.standard.bool(forKey: "tsign.biometricLock")
        if UserDefaults.standard.object(forKey: "tsign.keepAlive") != nil {
            keepAliveEnabled = UserDefaults.standard.bool(forKey: "tsign.keepAlive")
        }
        if UserDefaults.standard.object(forKey: "tsign.autoInstall") != nil {
            autoInstallAfterSign = UserDefaults.standard.bool(forKey: "tsign.autoInstall")
        }
        if UserDefaults.standard.object(forKey: "tsign.autoInstallOnShare") != nil {
            autoInstallOnShare = UserDefaults.standard.bool(forKey: "tsign.autoInstallOnShare")
        }
        if UserDefaults.standard.object(forKey: "tsign.autoTriggerITMSPrompt") != nil {
            autoTriggerITMSPrompt = UserDefaults.standard.bool(forKey: "tsign.autoTriggerITMSPrompt")
        }
        if UserDefaults.standard.object(forKey: "tsign.autoCheckUpdates") != nil {
            autoCheckUpdates = UserDefaults.standard.bool(forKey: "tsign.autoCheckUpdates")
        }
        skippedUpdateVersion = UserDefaults.standard.string(forKey: "tsign.skippedUpdateVersion") ?? ""
        activeIconName = UserDefaults.standard.string(forKey: "tsign.activeIcon")
        customBackloopP12FileName = UserDefaults.standard.string(forKey: "tsign.customBackloopP12")
        customBackloopDomain = UserDefaults.standard.string(forKey: "tsign.customBackloopDomain")
        hasCompletedOnboarding = UserDefaults.standard.bool(forKey: "tsign.hasCompletedOnboarding")
    }

    private func loadPersistedState() {
        sources = readJSON("sources.json") ?? []
        if sources.isEmpty {
            sources = loadBundledDefaultSources()
            saveSources()
        } else {
            mergeMissingBundledSources()
        }
        tweakRepos = readJSON("tweak_repos.json") ?? []
        if tweakRepos.isEmpty {
            tweakRepos = loadBundledDefaultTweakRepos()
            saveTweakRepos()
        } else {
            mergeMissingBundledTweakRepos()
        }
        localIPAs = readJSON("ipas.json") ?? []
        certificates = readJSON("certs.json") ?? []
        tweaks = readJSON("tweaks.json") ?? []
        presets = readJSON("presets.json") ?? []
        logs = readJSON("logs.json") ?? []
        if let favs: [String] = readJSON("favorites.json") {
            favoriteAppIDs = Set(favs)
        }
        if let defaults: SigningDefaults = readJSON("signing_defaults.json") {
            signingDefaults = defaults
        }

        if let savedCertID = UserDefaults.standard.string(forKey: "tsign.selectedCertID"),
           let uuid = UUID(uuidString: savedCertID),
           certificates.contains(where: { $0.id == uuid }) {
            selectedCertificateID = uuid
        } else {
            selectedCertificateID = certificates.first?.id
        }
    }

    private struct BundledSourcesFile: Codable {
        struct Entry: Codable {
            let name: String
            let url: String
            let category: String?
            let description: String?
            let enabled: Bool?
        }
        let sources: [Entry]
    }

    private struct BundledTweakReposFile: Codable {
        struct Entry: Codable {
            let name: String
            let baseURL: String
            let packagesURL: String
            let description: String?
            let enabled: Bool?
        }
        let repos: [Entry]
    }

    private func loadBundledDefaultSources() -> [RepoSource] {
        guard let url = Bundle.main.url(forResource: "DefaultSources", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(BundledSourcesFile.self, from: data) else {
            return []
        }
        return parsed.sources.map {
            RepoSource(
                name: $0.name,
                url: $0.url,
                subtitle: $0.description,
                category: $0.category ?? "Community",
                isEnabled: $0.enabled ?? true
            )
        }
    }

    private func loadBundledDefaultTweakRepos() -> [TweakRepoSource] {
        guard let url = Bundle.main.url(forResource: "DefaultTweakRepos", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(BundledTweakReposFile.self, from: data) else {
            return []
        }
        return parsed.repos.map {
            TweakRepoSource(
                name: $0.name,
                baseURL: $0.baseURL,
                packagesURL: $0.packagesURL,
                description: $0.description,
                isEnabled: $0.enabled ?? true
            )
        }
    }

    /// Ensures newly added official repos are merged on upgrade without losing user customizations.
    private func mergeMissingBundledSources() {
        let bundled = loadBundledDefaultSources()
        var mutated = false
        // Upgrade legacy swaggyP36000 apps.json URL to the fuller apps_esign.json feed seamlessly
        let legacySwaggy = "https://raw.githubusercontent.com/swaggyP36000/TrollStore-IPAs/main/apps.json"
        let fullSwaggy = "https://raw.githubusercontent.com/swaggyP36000/TrollStore-IPAs/main/apps_esign.json"
        if let idx = sources.firstIndex(where: { $0.url.caseInsensitiveCompare(legacySwaggy) == .orderedSame }),
           !sources.contains(where: { $0.url.caseInsensitiveCompare(fullSwaggy) == .orderedSame }) {
            sources[idx].url = fullSwaggy
            mutated = true
        }
        let existing = Set(sources.map { $0.url.lowercased() })
        for src in bundled where !existing.contains(src.url.lowercased()) {
            sources.append(src)
            mutated = true
        }
        if mutated { saveSources() }
    }

    private func mergeMissingBundledTweakRepos() {
        let bundled = loadBundledDefaultTweakRepos()
        let existing = Set(tweakRepos.map { $0.packagesURL.lowercased() })
        var added = false
        for repo in bundled where !existing.contains(repo.packagesURL.lowercased()) {
            tweakRepos.append(repo)
            added = true
        }
        if added { saveTweakRepos() }
    }

    // MARK: - Persistence Helpers
    private func readJSON<T: Decodable>(_ fileName: String) -> T? {
        let url = stateDir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    private func writeJSON<T: Encodable>(_ value: T, to fileName: String) {
        let url = stateDir.appendingPathComponent(fileName)
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private let logIOQueue = DispatchQueue(label: "com.tsign.log.io", qos: .utility)
    private var logPersistWorkItem: DispatchWorkItem?
    private static let sharedISOFormatter = ISO8601DateFormatter()

    public func saveSources() { writeJSON(sources, to: "sources.json") }
    public func saveTweakRepos() { writeJSON(tweakRepos, to: "tweak_repos.json") }
    public func saveIPAs() {
        writeJSON(localIPAs, to: "ipas.json")
        SourceEngine.shared.recomputeAppUpdates(for: localIPAs)
    }
    public func saveCertificates() {
        writeJSON(certificates, to: "certs.json")
        if let id = selectedCertificateID {
            UserDefaults.standard.set(id.uuidString, forKey: "tsign.selectedCertID")
        }
    }
    public func saveTweaks() { writeJSON(tweaks, to: "tweaks.json") }

    /// Inserts a tweak or updates an existing record with the same filename (prevents duplicate Tweak Vault entries).
    public func upsertTweak(name: String, fileName: String, kind: TweakKind, fileSize: Int64) {
        if let idx = tweaks.firstIndex(where: { $0.fileName.caseInsensitiveCompare(fileName) == .orderedSame }) {
            tweaks[idx].name = name
            tweaks[idx].fileName = fileName
            tweaks[idx].kind = kind
            tweaks[idx].fileSize = fileSize
            tweaks[idx].addedAt = Date()
        } else {
            tweaks.insert(TweakItem(name: name, fileName: fileName, kind: kind, fileSize: fileSize), at: 0)
        }
        saveTweaks()
    }
    public func savePresets() { writeJSON(presets, to: "presets.json") }

    // MARK: - Favorites
    public func isFavorite(_ bundleID: String) -> Bool {
        favoriteAppIDs.contains(bundleID.lowercased())
    }

    public func toggleFavorite(_ bundleID: String) {
        let key = bundleID.lowercased()
        if favoriteAppIDs.contains(key) {
            favoriteAppIDs.remove(key)
        } else {
            favoriteAppIDs.insert(key)
        }
        writeJSON(Array(favoriteAppIDs).sorted(), to: "favorites.json")
    }

    // MARK: - Logging & Diagnostics
    public func appendLog(_ category: String, _ message: String, level: ConsoleLogEntry.Level = .info) {
        let entry = ConsoleLogEntry(category: category, message: message, level: level)
        logs.insert(entry, at: 0)
        if logs.count > 400 {
            logs = Array(logs.prefix(400))
        }

        // Debounce JSON state write + move file append off MainActor for zero UI hitching
        let snapshot = logs
        let stateURL = stateDir.appendingPathComponent("logs.json")
        let logFile = logsDir.appendingPathComponent("tsign.log")
        let line = "[\(Self.sharedISOFormatter.string(from: entry.timestamp))] [\(entry.level.rawValue.uppercased())] [\(entry.category)] \(entry.message)\n"

        logPersistWorkItem?.cancel()
        let work = DispatchWorkItem { [encoder] in
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: stateURL, options: .atomic)
            }
        }
        logPersistWorkItem = work
        logIOQueue.asyncAfter(deadline: .now() + 0.35, execute: work)

        logIOQueue.async {
            Self.appendRotatingLogLineStatic(line, to: logFile)
        }
    }

    nonisolated private static func appendRotatingLogLineStatic(_ line: String, to logFile: URL) {
        guard let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: logFile.path) {
            if let attrs = try? fm.attributesOfItem(atPath: logFile.path),
               let size = attrs[.size] as? Int64, size > 2_000_000 {
                try? fm.removeItem(at: logFile)
            }
            if let handle = try? FileHandle(forWritingTo: logFile) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
                return
            }
        }
        try? data.write(to: logFile, options: .atomic)
    }

    public var logFileURL: URL {
        logsDir.appendingPathComponent("tsign.log")
    }

    public func clearLogs() {
        logs.removeAll()
        writeJSON(logs, to: "logs.json")
        try? fm.removeItem(at: logFileURL)
    }

    public var activeCertificate: CertificateRecord? {
        certificates.first(where: { $0.id == selectedCertificateID }) ?? certificates.first
    }

    // MARK: - Path Resolvers
    public func ipaURL(for item: LocalIPAItem) -> URL {
        (item.isSigned ? signedDir : ipasDir).appendingPathComponent(item.ipaFileName)
    }

    public func iconURL(for item: LocalIPAItem) -> URL? {
        guard let name = item.iconFileName else { return nil }
        return iconsDir.appendingPathComponent(name)
    }

    public func p12URL(for cert: CertificateRecord) -> URL {
        certsDir.appendingPathComponent(cert.p12FileName)
    }

    public func provisionURL(for cert: CertificateRecord) -> URL {
        certsDir.appendingPathComponent(cert.provisionFileName)
    }

    public func tweakURL(for tweak: TweakItem) -> URL {
        tweaksDir.appendingPathComponent(tweak.fileName)
    }

    public var customBackloopP12URL: URL? {
        guard let name = customBackloopP12FileName else { return nil }
        let url = certsDir.appendingPathComponent(name)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Deletions & Maintenance
    public func deleteIPA(_ item: LocalIPAItem) {
        let fileURL = ipaURL(for: item)
        try? fm.removeItem(at: fileURL)
        if let iconURL = iconURL(for: item) {
            try? fm.removeItem(at: iconURL)
        }
        localIPAs.removeAll { $0.id == item.id }
        saveIPAs()
    }

    public func deleteCertificate(_ cert: CertificateRecord) {
        try? fm.removeItem(at: p12URL(for: cert))
        try? fm.removeItem(at: provisionURL(for: cert))
        certificates.removeAll { $0.id == cert.id }
        if selectedCertificateID == cert.id {
            selectedCertificateID = certificates.first?.id
        }
        saveCertificates()
    }

    public func deleteTweak(_ tweak: TweakItem) {
        try? fm.removeItem(at: tweakURL(for: tweak))
        tweaks.removeAll { $0.id == tweak.id }
        saveTweaks()
    }

    public func restoreDefaultSources() {
        let bundled = loadBundledDefaultSources()
        let existing = Set(sources.map { $0.url.lowercased() })
        for src in bundled where !existing.contains(src.url.lowercased()) {
            sources.append(src)
        }
        saveSources()
    }

    public func restoreDefaultTweakRepos() {
        let bundled = loadBundledDefaultTweakRepos()
        let existing = Set(tweakRepos.map { $0.packagesURL.lowercased() })
        for repo in bundled where !existing.contains(repo.packagesURL.lowercased()) {
            tweakRepos.append(repo)
        }
        saveTweakRepos()
    }

    public func clearDirectory(_ dir: URL) -> Int64 {
        var reclaimed: Int64 = 0
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
            for url in items {
                reclaimed += directoryOrFileSize(url)
                try? fm.removeItem(at: url)
            }
        }
        return reclaimed
    }

    public func clearTempAndDownloadsCache() -> Int64 {
        AppIconCache.shared.clear()
        return clearDirectory(tempDir) + clearDirectory(downloadsDir)
    }

    public func resetSigningDefaults() {
        signingDefaults = SigningDefaults()
    }

    public func resetAllData() {
        for dir in [ipasDir, signedDir, certsDir, tweaksDir, downloadsDir, iconsDir, backupsDir, extractedDir, tempDir, logsDir] {
            _ = clearDirectory(dir)
        }
        localIPAs.removeAll()
        certificates.removeAll()
        selectedCertificateID = nil
        tweaks.removeAll()
        presets.removeAll()
        logs.removeAll()
        favoriteAppIDs.removeAll()
        sources = loadBundledDefaultSources()
        tweakRepos = loadBundledDefaultTweakRepos()
        signingDefaults = SigningDefaults()
        skippedUpdateVersion = ""
        customBackloopP12FileName = nil
        customBackloopDomain = nil
        saveSources()
        saveTweakRepos()
        saveIPAs()
        saveCertificates()
        saveTweaks()
        savePresets()
        writeJSON([String](), to: "favorites.json")
        writeJSON(logs, to: "logs.json")
    }

    public struct StorageBucket: Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let url: URL
        public let bytes: Int64
    }

    public func storageBreakdown() -> [StorageBucket] {
        let pairs: [(String, URL)] = [
            ("IPA Library", ipasDir),
            ("Signed IPAs", signedDir),
            ("Tweak Vault", tweaksDir),
            ("Certificates", certsDir),
            ("Downloads & Cache", downloadsDir),
            ("Extracted Files", extractedDir),
            ("Backups & Logs", backupsDir)
        ]
        return pairs.map { StorageBucket(name: $0.0, url: $0.1, bytes: Self.computeDirectoryOrFileSize($0.1)) }
    }

    public func storageBreakdownAsync() async -> [StorageBucket] {
        let pairs: [(String, URL)] = [
            ("IPA Library", ipasDir),
            ("Signed IPAs", signedDir),
            ("Tweak Vault", tweaksDir),
            ("Certificates", certsDir),
            ("Downloads & Cache", downloadsDir),
            ("Extracted Files", extractedDir),
            ("Backups & Logs", backupsDir)
        ]
        return await Task.detached(priority: .utility) {
            pairs.map { StorageBucket(name: $0.0, url: $0.1, bytes: Self.computeDirectoryOrFileSize($0.1)) }
        }.value
    }

    public func totalWorkspaceSizeAsync() async -> Int64 {
        let root = rootDir
        return await Task.detached(priority: .utility) {
            Self.computeDirectoryOrFileSize(root)
        }.value
    }

    nonisolated public static func computeDirectoryOrFileSize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    public func directoryOrFileSize(_ url: URL) -> Int64 {
        Self.computeDirectoryOrFileSize(url)
    }

    public func totalWorkspaceSize() -> Int64 {
        directoryOrFileSize(rootDir)
    }

    public func exportWorkspaceBackup() throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let zipName = "T-Sign-Backup-\(formatter.string(from: Date())).zip"
        let destURL = backupsDir.appendingPathComponent(zipName)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        let stage = tempDir.appendingPathComponent("backup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }

        for sub in ["Certificates", "Tweaks", ".state"] {
            let src = rootDir.appendingPathComponent(sub)
            if fm.fileExists(atPath: src.path) {
                try fm.copyItem(at: src, to: stage.appendingPathComponent(sub))
            }
        }
        try fm.zipItem(at: stage, to: destURL, shouldKeepParent: false)
        return destURL
    }

    public struct BackupRestoreSummary: Sendable, Equatable {
        public let restoredCertificates: Int
        public let restoredTweaks: Int
        public let restoredSources: Int
        public let restoredPresets: Int
    }

    public enum BackupRestoreError: LocalizedError {
        case invalidArchive(String)
        case unsafeEntryPath(String)

        public var errorDescription: String? {
            switch self {
            case .invalidArchive(let detail):
                return "Tệp sao lưu không hợp lệ: \(detail)"
            case .unsafeEntryPath(let path):
                return "Đường dẫn không an toàn trong tệp sao lưu: \(path)"
            }
        }
    }

    /// Safely extracts a `T-Sign-Backup-*.zip` off the main thread, merges `Certificates/`, `Tweaks/`, and `.state/`,
    /// and reloads `WorkspaceStore` state on `@MainActor`.
    public func importWorkspaceBackupAsync(from zipURL: URL) async throws -> BackupRestoreSummary {
        let rootDir = self.rootDir
        let tempDir = self.tempDir

        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard fm.fileExists(atPath: zipURL.path) else {
                throw BackupRestoreError.invalidArchive("Không tìm thấy tệp ZIP.")
            }

            // Inspect ZIP entries before extracting to prevent zip-slip path traversal
            guard let archive = try? Archive(url: zipURL, accessMode: .read) else {
                throw BackupRestoreError.invalidArchive("Không thể mở tệp ZIP sao lưu.")
            }
            var hasExpectedFolder = false
            for entry in archive {
                let p = entry.path
                if p.hasPrefix("/") || p.contains("..") {
                    throw BackupRestoreError.unsafeEntryPath(p)
                }
                if p.hasPrefix(".state/") || p.hasPrefix("Certificates/") || p.hasPrefix("Tweaks/") {
                    hasExpectedFolder = true
                }
            }
            guard hasExpectedFolder else {
                throw BackupRestoreError.invalidArchive("Không tìm thấy cấu trúc sao lưu T-Sign (.state / Certificates / Tweaks).")
            }

            let stage = tempDir.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stage) }

            try fm.unzipItem(at: zipURL, to: stage)

            for sub in ["Certificates", "Tweaks", ".state"] {
                let srcDir = stage.appendingPathComponent(sub, isDirectory: true)
                guard fm.fileExists(atPath: srcDir.path) else { continue }
                let dstDir = rootDir.appendingPathComponent(sub, isDirectory: true)
                try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

                if let items = try? fm.contentsOfDirectory(at: srcDir, includingPropertiesForKeys: nil) {
                    for item in items {
                        // Preserve existing local IPA catalog metadata if backup does not include IPAs directory
                        if sub == ".state" && item.lastPathComponent == "ipas.json" {
                            continue
                        }
                        let target = dstDir.appendingPathComponent(item.lastPathComponent)
                        if fm.fileExists(atPath: target.path) {
                            try? fm.removeItem(at: target)
                        }
                        try fm.copyItem(at: item, to: target)
                    }
                }
            }
        }.value

        loadPersistedState()
        appendLog(
            "Backup",
            "Đã khôi phục sao lưu: \(certificates.count) chứng chỉ, \(tweaks.count) tweaks, \(sources.count) nguồn, \(presets.count) preset",
            level: .success
        )
        return BackupRestoreSummary(
            restoredCertificates: certificates.count,
            restoredTweaks: tweaks.count,
            restoredSources: sources.count,
            restoredPresets: presets.count
        )
    }
}
