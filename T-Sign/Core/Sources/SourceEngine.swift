// language: Swift, file: SourceEngine.swift, target: iOS 17+ / Swift 5.9

import Foundation

public enum SourceImportParser {
    public struct ParsedImport: Sendable, Equatable {
        public let urls: [String]
        public let inlineRepoJSON: Data?
    }

    /// Parses single URL, bulk newline/comma/space URLs, ESign `source[...]` (base64 or raw), or raw JSON repo.
    public static func parse(_ rawInput: String) -> ParsedImport {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ParsedImport(urls: [], inlineRepoJSON: nil) }

        // 1. Direct JSON object
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return ParsedImport(urls: [], inlineRepoJSON: data)
        }

        // 2. ESign `source[...]` format (can wrap base64 or plaintext URLs)
        var working = trimmed
        if working.lowercased().hasPrefix("source["), working.hasSuffix("]") {
            let start = working.index(working.startIndex, offsetBy: 7)
            let end = working.index(before: working.endIndex)
            let inner = String(working[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let decodedData = Data(base64Encoded: inner, options: .ignoreUnknownCharacters),
               let decodedText = String(data: decodedData, encoding: .utf8),
               decodedText.contains("http") {
                working = decodedText
            } else {
                working = inner
            }
        } else if !working.contains("http"),
                  let decodedData = Data(base64Encoded: working, options: .ignoreUnknownCharacters),
                  let decodedText = String(data: decodedData, encoding: .utf8),
                  decodedText.contains("http") {
            working = decodedText
        }

        // 3. Extract all http/https URLs cleanly and deduplicate preserving order
        let pattern = #"https?://[^\s,\"'<>\]\[\(\)]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return ParsedImport(urls: [], inlineRepoJSON: nil)
        }
        let range = NSRange(working.startIndex..<working.endIndex, in: working)
        var seen = Set<String>()
        var results: [String] = []
        for match in regex.matches(in: working, options: [], range: range) {
            if let r = Range(match.range, in: working) {
                var urlStr = String(working[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".;,"))
                if urlStr.hasSuffix("/"), urlStr.filter({ $0 == "/" }).count > 3 {
                    urlStr.removeLast()
                }
                let key = urlStr.lowercased()
                if !seen.contains(key), let u = URL(string: urlStr), u.host != nil {
                    seen.insert(key)
                    results.append(urlStr)
                }
            }
        }
        return ParsedImport(urls: results, inlineRepoJSON: nil)
    }
}

public struct RepoFetchResult: Sendable {
    public let sourceID: UUID
    public let sourceName: String
    public let sourceIconURL: String?
    public let sourceSubtitle: String?
    public let apps: [StoreApp]
    public let news: [StoreNewsItem]
    public let error: String?
}

@MainActor
public final class SourceEngine: ObservableObject {
    public static let shared = SourceEngine()

    @Published public var apps: [StoreApp] = []
    @Published public var news: [StoreNewsItem] = []
    @Published public var cachedAppUpdates: [InstalledAppUpdate] = []
    @Published public var isRefreshing: Bool = false
    @Published public var refreshProgress: Double = 0
    @Published public var lastRefreshDate: Date?

    private let cacheDir: URL
    private let session: URLSession

    public init() {
        let store = WorkspaceStore.shared
        self.cacheDir = store.rootDir.appendingPathComponent(".repo_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.httpAdditionalHeaders = ["User-Agent": "T-Sign/2.3 (iOS; AltStore/Feather Compatible)"]
        self.session = URLSession(configuration: config)

        loadDiskCache()
        recomputeAppUpdates(for: store.localIPAs)
    }

    /// Recomputes cached updates once whenever catalog or local library changes (eliminates O(N*M) scans inside SwiftUI body).
    public func recomputeAppUpdates(for localIPAs: [LocalIPAItem]) {
        cachedAppUpdates = Self.matchAppUpdates(localIPAs: localIPAs, catalog: apps)
    }

    public func refreshAll(store: WorkspaceStore = .shared, batchSize: Int = 4) async {
        let enabledSources = store.sources.filter(\.isEnabled)
        guard !enabledSources.isEmpty else {
            apps = []
            news = []
            cachedAppUpdates = []
            return
        }
        guard !isRefreshing else { return }
        isRefreshing = true
        refreshProgress = 0
        defer {
            isRefreshing = false
            refreshProgress = 1.0
        }

        let session = self.session
        let cacheDir = self.cacheDir
        var resultsBySourceID: [UUID: RepoFetchResult] = [:]
        var completedCount = 0
        let totalCount = enabledSources.count

        // Progressive batched fetching (4 concurrent repos per batch) so the UI populates within <500ms
        // instead of stalling on the slowest timeout across 17+ sources.
        for startIndex in stride(from: 0, to: totalCount, by: max(1, batchSize)) {
            let endIndex = min(startIndex + max(1, batchSize), totalCount)
            let batch = Array(enabledSources[startIndex..<endIndex])

            let batchResults: [RepoFetchResult] = await withTaskGroup(of: RepoFetchResult.self) { group in
                for source in batch {
                    group.addTask {
                        await Self.fetchOne(source: source, session: session, cacheDir: cacheDir)
                    }
                }
                var collected: [RepoFetchResult] = []
                for await r in group {
                    collected.append(r)
                }
                return collected
            }

            for result in batchResults {
                resultsBySourceID[result.sourceID] = result
                completedCount += 1
                if let idx = store.sources.firstIndex(where: { $0.id == result.sourceID }) {
                    if let err = result.error {
                        store.sources[idx].lastError = err
                    } else {
                        store.sources[idx].lastError = nil
                        store.sources[idx].lastRefreshedAt = Date()
                        store.sources[idx].appCount = result.apps.count
                        if store.sources[idx].name.isEmpty || store.sources[idx].name == store.sources[idx].url {
                            store.sources[idx].name = result.sourceName
                        }
                        if let icon = result.sourceIconURL, !icon.isEmpty {
                            store.sources[idx].iconURL = icon
                        }
                        if let sub = result.sourceSubtitle, !sub.isEmpty, store.sources[idx].subtitle == nil {
                            store.sources[idx].subtitle = sub
                        }
                    }
                }
            }

            let snapshotApps = resultsBySourceID.values.flatMap(\.apps)
            let snapshotNews = resultsBySourceID.values.flatMap(\.news)
            apps = Self.deduplicateAndSort(snapshotApps)
            news = snapshotNews
            refreshProgress = Double(completedCount) / Double(totalCount)
        }

        store.saveSources()
        recomputeAppUpdates(for: store.localIPAs)
        lastRefreshDate = Date()
        store.appendLog("Sources", "Đã đồng bộ \(enabledSources.count) nguồn — \(apps.count) ứng dụng", level: .success)
    }

    /// Exports all configured HTTP source URLs in ESign `source[base64]` format.
    nonisolated public static func exportESignSourceString(sources: [RepoSource]) -> String {
        let joined = sources
            .map(\.url)
            .filter { $0.lowercased().hasPrefix("http") }
            .joined(separator: "\n")
        return "source[\(Data(joined.utf8).base64EncodedString())]"
    }

    /// Matches locally imported/signed IPAs against live repository apps where a newer version is available.
    public func availableAppUpdates(for localIPAs: [LocalIPAItem]) -> [InstalledAppUpdate] {
        Self.matchAppUpdates(localIPAs: localIPAs, catalog: apps)
    }

    nonisolated public static func matchAppUpdates(localIPAs: [LocalIPAItem], catalog: [StoreApp]) -> [InstalledAppUpdate] {
        var bestByBundleID: [String: StoreApp] = [:]
        for app in catalog {
            let key = app.bundleIdentifier.lowercased()
            if let existing = bestByBundleID[key] {
                let vNew = app.latestVersion?.version ?? "0"
                let vOld = existing.latestVersion?.version ?? "0"
                if SemVer.isNewer(remote: vNew, than: vOld) {
                    bestByBundleID[key] = app
                }
            } else {
                bestByBundleID[key] = app
            }
        }

        var updates: [InstalledAppUpdate] = []
        var seenBundleIDs = Set<String>()
        for local in localIPAs {
            let key = local.bundleIdentifier.lowercased()
            guard !seenBundleIDs.contains(key),
                  let remote = bestByBundleID[key],
                  let latestVer = remote.latestVersion?.version,
                  let dlURL = remote.primaryDownloadURL,
                  SemVer.isNewer(remote: latestVer, than: local.version) else {
                continue
            }
            seenBundleIDs.insert(key)
            updates.append(InstalledAppUpdate(
                localIPA: local,
                remoteApp: remote,
                latestVersion: latestVer,
                downloadURL: dlURL
            ))
        }
        return updates
    }

    public func importSources(rawInput: String, store: WorkspaceStore = .shared) async -> (added: Int, error: String?) {
        let parsed = SourceImportParser.parse(rawInput)
        if let inlineData = parsed.inlineRepoJSON {
            let dummyURL = "local://inline-\(UUID().uuidString.prefix(8))"
            if let decoded = Self.decodeRepoData(inlineData, sourceID: UUID(), fallbackName: "Inline JSON", sourceURL: dummyURL) {
                let src = RepoSource(name: decoded.sourceName, url: dummyURL, subtitle: decoded.sourceSubtitle, iconURL: decoded.sourceIconURL, appCount: decoded.apps.count, lastRefreshedAt: Date())
                store.sources.insert(src, at: 0)
                store.saveSources()
                apps = Self.deduplicateAndSort(apps + decoded.apps)
                return (1, nil)
            }
            return (0, "JSON không đúng định dạng AltStore / Feather / ESign.")
        }

        guard !parsed.urls.isEmpty else {
            return (0, "Không tìm thấy URL hợp lệ hoặc JSON nguồn.")
        }

        var existing = Set(store.sources.map { $0.url.lowercased() })
        var addedCount = 0
        for url in parsed.urls where !existing.contains(url.lowercased()) {
            existing.insert(url.lowercased())
            let hostTitle = URL(string: url)?.host ?? url
            store.sources.insert(RepoSource(name: hostTitle, url: url), at: 0)
            addedCount += 1
        }
        if addedCount > 0 {
            store.saveSources()
            await refreshAll(store: store)
        }
        return (addedCount, nil)
    }

    private func loadDiskCache() {
        let store = WorkspaceStore.shared
        var cachedApps: [StoreApp] = []
        var cachedNews: [StoreNewsItem] = []
        for source in store.sources where source.isEnabled {
            let file = cacheDir.appendingPathComponent("\(source.id.uuidString).json")
            if let data = try? Data(contentsOf: file),
               let parsed = Self.decodeRepoData(data, sourceID: source.id, fallbackName: source.name, sourceURL: source.url) {
                cachedApps.append(contentsOf: parsed.apps)
                cachedNews.append(contentsOf: parsed.news)
            }
        }
        if !cachedApps.isEmpty {
            apps = Self.deduplicateAndSort(cachedApps)
            news = cachedNews
        }
    }

    private static func deduplicateAndSort(_ list: [StoreApp]) -> [StoreApp] {
        list.sorted {
            let d0 = $0.latestVersion?.date ?? ""
            let d1 = $1.latestVersion?.date ?? ""
            if d0 != d1 { return d0 > d1 }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    nonisolated private static func fetchOne(source: RepoSource, session: URLSession, cacheDir: URL) async -> RepoFetchResult {
        guard let url = URL(string: source.url), source.url.lowercased().hasPrefix("http") else {
            let cacheFile = cacheDir.appendingPathComponent("\(source.id.uuidString).json")
            if let data = try? Data(contentsOf: cacheFile),
               let parsed = decodeRepoData(data, sourceID: source.id, fallbackName: source.name, sourceURL: source.url) {
                return parsed
            }
            return RepoFetchResult(sourceID: source.id, sourceName: source.name, sourceIconURL: source.iconURL, sourceSubtitle: source.subtitle, apps: [], news: [], error: "URL không hợp lệ")
        }

        do {
            let (data, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return RepoFetchResult(sourceID: source.id, sourceName: source.name, sourceIconURL: source.iconURL, sourceSubtitle: source.subtitle, apps: [], news: [], error: "HTTP \(http.statusCode)")
            }
            guard let parsed = decodeRepoData(data, sourceID: source.id, fallbackName: source.name, sourceURL: source.url) else {
                return RepoFetchResult(sourceID: source.id, sourceName: source.name, sourceIconURL: source.iconURL, sourceSubtitle: source.subtitle, apps: [], news: [], error: "Không parse được JSON")
            }
            let cacheFile = cacheDir.appendingPathComponent("\(source.id.uuidString).json")
            try? data.write(to: cacheFile, options: .atomic)
            return parsed
        } catch {
            // Fall back to disk cache if offline
            let cacheFile = cacheDir.appendingPathComponent("\(source.id.uuidString).json")
            if let data = try? Data(contentsOf: cacheFile),
               let parsed = decodeRepoData(data, sourceID: source.id, fallbackName: source.name, sourceURL: source.url) {
                return RepoFetchResult(sourceID: source.id, sourceName: parsed.sourceName, sourceIconURL: parsed.sourceIconURL, sourceSubtitle: parsed.sourceSubtitle, apps: parsed.apps, news: parsed.news, error: "Offline (cache)")
            }
            return RepoFetchResult(sourceID: source.id, sourceName: source.name, sourceIconURL: source.iconURL, sourceSubtitle: source.subtitle, apps: [], news: [], error: error.localizedDescription)
        }
    }

    nonisolated public static func decodeRepoData(_ data: Data, sourceID: UUID, fallbackName: String, sourceURL: String) -> RepoFetchResult? {
        guard let rawObj = try? JSONSerialization.jsonObject(with: data) else { return nil }

        // Support both standard AltStore/Feather dict and Scarlet/ESign root array
        let dict: [String: Any]
        let rawApps: [[String: Any]]
        if let topDict = rawObj as? [String: Any] {
            dict = topDict
            rawApps = (topDict["apps"] as? [[String: Any]]) ?? []
        } else if let topArray = rawObj as? [[String: Any]] {
            dict = [:]
            rawApps = topArray
        } else {
            return nil
        }

        let repoName = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalRepoName = (repoName?.isEmpty == false) ? repoName! : fallbackName
        let repoSubtitle = dict["subtitle"] as? String ?? dict["description"] as? String
        let repoIcon = dict["iconURL"] as? String ?? dict["icon"] as? String

        var parsedApps: [StoreApp] = []
        parsedApps.reserveCapacity(rawApps.count)

        for appObj in rawApps {
            guard let name = (appObj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }

            let bundleID = (appObj["bundleIdentifier"] as? String)
                ?? (appObj["bundleID"] as? String)
                ?? "app.\(name.lowercased().replacingOccurrences(of: " ", with: "."))"

            let devName = appObj["developerName"] as? String ?? appObj["developer"] as? String
            let subtitle = appObj["subtitle"] as? String
            let desc = appObj["localizedDescription"] as? String ?? appObj["description"] as? String
            let iconURL = appObj["iconURL"] as? String ?? appObj["icon"] as? String
            let tint = appObj["tintColor"] as? String
            let category = appObj["category"] as? String

            var screenshots: [String] = []
            if let directShots = appObj["screenshotURLs"] as? [String] {
                screenshots = directShots
            } else if let shotsDict = appObj["screenshots"] as? [String: Any],
                      let iphone = shotsDict["iphone"] as? [[String: Any]] {
                screenshots = iphone.compactMap { $0["imageURL"] as? String }
            }

            var versions: [StoreAppVersion] = []
            if let rawVersions = appObj["versions"] as? [[String: Any]] {
                for v in rawVersions {
                    let vStr = (v["version"] as? String) ?? "1.0"
                    let vDate = (v["date"] as? String) ?? (v["versionDate"] as? String)
                    let vDesc = v["localizedDescription"] as? String ?? v["versionDescription"] as? String
                    let vURL = v["downloadURL"] as? String
                    let vSize = Self.parseInt64(v["size"])
                    let minOS = v["minOSVersion"] as? String
                    let sha = v["sha256"] as? String
                    versions.append(StoreAppVersion(version: vStr, date: vDate, localizedDescription: vDesc, downloadURL: vURL, size: vSize, minOSVersion: minOS, sha256: sha))
                }
            } else if let directDownload = appObj["downloadURL"] as? String ?? appObj["down"] as? String {
                let vStr = (appObj["version"] as? String) ?? "1.0"
                let vDate = (appObj["versionDate"] as? String) ?? (appObj["date"] as? String)
                let vDesc = appObj["versionDescription"] as? String ?? desc
                let vSize = Self.parseInt64(appObj["size"])
                versions.append(StoreAppVersion(version: vStr, date: vDate, localizedDescription: vDesc, downloadURL: directDownload, size: vSize, minOSVersion: appObj["minOSVersion"] as? String, sha256: nil))
            }

            guard !versions.isEmpty else { continue }

            parsedApps.append(
                StoreApp(
                    name: name,
                    bundleIdentifier: bundleID,
                    developerName: devName,
                    subtitle: subtitle,
                    localizedDescription: desc,
                    iconURL: iconURL,
                    tintColor: tint,
                    category: category,
                    screenshotURLs: screenshots,
                    versions: versions,
                    sourceName: finalRepoName,
                    sourceURL: sourceURL
                )
            )
        }

        var parsedNews: [StoreNewsItem] = []
        if let rawNews = dict["news"] as? [[String: Any]] {
            for item in rawNews {
                guard let title = item["title"] as? String,
                      let identifier = item["identifier"] as? String else { continue }
                parsedNews.append(
                    StoreNewsItem(
                        identifier: identifier,
                        title: title,
                        caption: item["caption"] as? String,
                        date: item["date"] as? String,
                        imageURL: item["imageURL"] as? String,
                        url: item["url"] as? String,
                        appID: item["appID"] as? String,
                        sourceName: finalRepoName
                    )
                )
            }
        }

        return RepoFetchResult(
            sourceID: sourceID,
            sourceName: finalRepoName,
            sourceIconURL: repoIcon,
            sourceSubtitle: repoSubtitle,
            apps: parsedApps,
            news: parsedNews,
            error: nil
        )
    }

    nonisolated private static func parseInt64(_ val: Any?) -> Int64? {
        if let n = val as? Int64 { return n }
        if let n = val as? Int { return Int64(n) }
        if let n = val as? Double { return Int64(n) }
        if let s = val as? String { return Int64(s) }
        return nil
    }
}
