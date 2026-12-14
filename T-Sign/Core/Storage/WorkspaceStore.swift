// language: Swift, file: WorkspaceStore.swift, target: iOS 17+ / Swift 5.9

import Foundation
import SwiftUI
import ZIPFoundation

@MainActor
public final class WorkspaceStore: ObservableObject {
    public static let shared = WorkspaceStore()

    // MARK: - Published State
    @Published public var sources: [RepoSource] = []
    @Published public var localIPAs: [LocalIPAItem] = []
    @Published public var certificates: [CertificateRecord] = []
    @Published public var selectedCertificateID: UUID?
    @Published public var tweaks: [TweakItem] = []
    @Published public var presets: [SigningPreset] = []
    @Published public var logs: [ConsoleLogEntry] = []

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
    @Published public var activeIconName: String? = nil {
        didSet { UserDefaults.standard.set(activeIconName, forKey: "tsign.activeIcon") }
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
    public let tempDir: URL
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
        self.tempDir = rootDir.appendingPathComponent("Temp", isDirectory: true)
        self.stateDir = rootDir.appendingPathComponent(".state", isDirectory: true)

        createDirectories()
        loadUserDefaults()
        loadPersistedState()
    }

    private func createDirectories() {
        for dir in [rootDir, ipasDir, signedDir, certsDir, tweaksDir, downloadsDir, iconsDir, backupsDir, tempDir, stateDir] {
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
        activeIconName = UserDefaults.standard.string(forKey: "tsign.activeIcon")
    }

    private func loadPersistedState() {
        sources = readJSON("sources.json") ?? []
        if sources.isEmpty {
            sources = loadBundledDefaultSources()
            saveSources()
        }
        localIPAs = readJSON("ipas.json") ?? []
        certificates = readJSON("certs.json") ?? []
        tweaks = readJSON("tweaks.json") ?? []
        presets = readJSON("presets.json") ?? []
        logs = readJSON("logs.json") ?? []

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
        }
        let sources: [Entry]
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
                isEnabled: true
            )
        }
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

    public func saveSources() { writeJSON(sources, to: "sources.json") }
    public func saveIPAs() { writeJSON(localIPAs, to: "ipas.json") }
    public func saveCertificates() {
        writeJSON(certificates, to: "certs.json")
        if let id = selectedCertificateID {
            UserDefaults.standard.set(id.uuidString, forKey: "tsign.selectedCertID")
        }
    }
    public func saveTweaks() { writeJSON(tweaks, to: "tweaks.json") }
    public func savePresets() { writeJSON(presets, to: "presets.json") }

    public func appendLog(_ category: String, _ message: String, level: ConsoleLogEntry.Level = .info) {
        let entry = ConsoleLogEntry(category: category, message: message, level: level)
        logs.insert(entry, at: 0)
        if logs.count > 400 {
            logs = Array(logs.prefix(400))
        }
        writeJSON(logs, to: "logs.json")
    }

    public func clearLogs() {
        logs.removeAll()
        writeJSON(logs, to: "logs.json")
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

    public func clearTempAndDownloadsCache() -> Int64 {
        var reclaimed: Int64 = 0
        for dir in [tempDir, downloadsDir] {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for url in items {
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    reclaimed += Int64(size)
                    try? fm.removeItem(at: url)
                }
            }
        }
        return reclaimed
    }

    public func totalWorkspaceSize() -> Int64 {
        guard let enumerator = fm.enumerator(at: rootDir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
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
}
