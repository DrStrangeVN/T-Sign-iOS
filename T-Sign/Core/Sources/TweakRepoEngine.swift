// language: Swift, file: TweakRepoEngine.swift, target: iOS 17+ / Swift 5.9

import Foundation
import zlib

public struct TweakRepoSource: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var baseURL: String
    public var packagesURL: String
    public var description: String?
    public var isEnabled: Bool
    public var packageCount: Int
    public var lastError: String?
    public var lastRefreshedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        packagesURL: String,
        description: String? = nil,
        isEnabled: Bool = true,
        packageCount: Int = 0,
        lastError: String? = nil,
        lastRefreshedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.packagesURL = packagesURL
        self.description = description
        self.isEnabled = isEnabled
        self.packageCount = packageCount
        self.lastError = lastError
        self.lastRefreshedAt = lastRefreshedAt
    }
}

public struct RemoteTweakPackage: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(repoURL)::\(packageID)::\(version)" }
    public let packageID: String
    public let name: String
    public let version: String
    public let section: String
    public let author: String?
    public let summary: String?
    public let architecture: String?
    public let size: Int64?
    public let downloadURL: String
    public let iconURL: String?
    public let repoName: String
    public let repoURL: String

    public var formattedSize: String {
        guard let size, size > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

public enum APTPackagesParser {
    /// Decompresses a gzip (`.gz`) payload using native system `zlib` (`16 + MAX_WBITS`).
    /// Returns original data if it is already uncompressed UTF-8 text.
    public static func gunzipIfNeeded(_ data: Data) -> Data? {
        guard data.count >= 2 else { return data }
        let isGzip = (data[0] == 0x1F && data[1] == 0x8B)
        guard isGzip else { return data }

        var stream = z_stream()
        let status = inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(data.count * 4, 8 * 1024 * 1024))
        let chunkSize = 65_536
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = data.withUnsafeBytes { rawPtr -> Bool in
            guard let base = rawPtr.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)

            while true {
                let res: Int32 = buffer.withUnsafeMutableBytes { outPtr in
                    stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
                if res == Z_STREAM_END {
                    return true
                }
                if res != Z_OK {
                    return false
                }
                // Guard against decompression bombs (>32 MB)
                if output.count > 32 * 1024 * 1024 {
                    return false
                }
            }
        }
        return ok ? output : nil
    }

    /// Parses standard Debian / APT RFC-822 `Packages` text into deduplicated `RemoteTweakPackage` entries.
    public static func parse(text: String, repoName: String, baseURL: String) -> [RemoteTweakPackage] {
        let normalizedBase = baseURL.hasSuffix("/") ? baseURL : "\(baseURL)/"
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let stanzas = normalized.components(separatedBy: "\n\n")

        var bestByPkgID: [String: RemoteTweakPackage] = [:]
        bestByPkgID.reserveCapacity(min(stanzas.count, 512))

        for rawStanza in stanzas {
            let trimmed = rawStanza.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            var fields: [String: String] = [:]
            var currentKey: String?

            for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
                if line.first == " " || line.first == "\t", let key = currentKey {
                    let cont = line.trimmingCharacters(in: .whitespaces)
                    if cont != "." {
                        fields[key] = (fields[key] ?? "") + "\n" + cont
                    }
                    continue
                }
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fields[key] = value
                currentKey = key
            }

            guard let pkgID = fields["package"], !pkgID.isEmpty,
                  let filename = fields["filename"], !filename.isEmpty else {
                continue
            }

            // Skip commercial/DRM packages that require authenticated purchase tokens when no direct .deb path exists
            let cleanFile = filename.hasPrefix("./") ? String(filename.dropFirst(2)) : filename
            let downloadURL: String
            if cleanFile.lowercased().hasPrefix("http://") || cleanFile.lowercased().hasPrefix("https://") {
                downloadURL = cleanFile
            } else {
                let encodedPath = cleanFile
                    .split(separator: "/")
                    .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                    .joined(separator: "/")
                downloadURL = normalizedBase + encodedPath
            }

            let name = fields["name"]?.isEmpty == false ? fields["name"]! : pkgID
            let version = fields["version"] ?? "1.0"
            let section = fields["section"] ?? "Tweaks"
            let author = fields["author"] ?? fields["maintainer"]
            let summary = fields["description"]
            let arch = fields["architecture"]
            let size = fields["size"].flatMap(Int64.init)
            let icon = fields["icon"]

            let candidate = RemoteTweakPackage(
                packageID: pkgID,
                name: name,
                version: version,
                section: section,
                author: author,
                summary: summary,
                architecture: arch,
                size: size,
                downloadURL: downloadURL,
                iconURL: icon,
                repoName: repoName,
                repoURL: normalizedBase
            )

            let dedupKey = pkgID.lowercased()
            if let existing = bestByPkgID[dedupKey] {
                if SemVer.isNewer(remote: candidate.version, than: existing.version) {
                    bestByPkgID[dedupKey] = candidate
                }
            } else {
                bestByPkgID[dedupKey] = candidate
            }
        }

        return bestByPkgID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Supports optional JSON tweak feeds (`{ "tweaks": [ { "name", "version", "downloadURL", ... } ] }`).
    public static func parseJSON(_ data: Data, repoName: String, repoURL: String) -> [RemoteTweakPackage]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = (obj["tweaks"] as? [[String: Any]]) ?? (obj["packages"] as? [[String: Any]]) else {
            return nil
        }
        var out: [RemoteTweakPackage] = []
        for item in list {
            guard let name = item["name"] as? String,
                  let dl = item["downloadURL"] as? String ?? item["url"] as? String,
                  !dl.isEmpty else { continue }
            let pkgID = (item["id"] as? String) ?? (item["bundleID"] as? String) ?? name.lowercased().replacingOccurrences(of: " ", with: ".")
            let version = (item["version"] as? String) ?? "1.0"
            let section = (item["section"] as? String) ?? "Tweaks"
            let size: Int64? = (item["size"] as? Int64) ?? (item["size"] as? Int).map(Int64.init)
            out.append(RemoteTweakPackage(
                packageID: pkgID,
                name: name,
                version: version,
                section: section,
                author: item["author"] as? String,
                summary: item["description"] as? String,
                architecture: item["architecture"] as? String,
                size: size,
                downloadURL: dl,
                iconURL: item["iconURL"] as? String,
                repoName: repoName,
                repoURL: repoURL
            ))
        }
        return out
    }
}

@MainActor
public final class TweakRepoEngine: ObservableObject {
    public static let shared = TweakRepoEngine()

    @Published public var packages: [RemoteTweakPackage] = []
    @Published public var isRefreshing: Bool = false
    @Published public var refreshProgress: Double = 0

    private let cacheDir: URL
    private let session: URLSession

    public init() {
        let store = WorkspaceStore.shared
        self.cacheDir = store.rootDir.appendingPathComponent(".tweak_repo_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 25
        config.httpAdditionalHeaders = ["User-Agent": "T-Sign/2.4 Sileo/2.5 (iOS)"]
        self.session = URLSession(configuration: config)

        loadDiskCache()
    }

    public func refreshAll(store: WorkspaceStore = .shared) async {
        let enabled = store.tweakRepos.filter(\.isEnabled)
        guard !enabled.isEmpty else {
            packages = []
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
        var collectedByRepo: [UUID: [RemoteTweakPackage]] = [:]
        var done = 0
        let total = enabled.count

        for start in stride(from: 0, to: total, by: 3) {
            let batch = Array(enabled[start..<min(start + 3, total)])
            let results: [(UUID, [RemoteTweakPackage], String?)] = await withTaskGroup(of: (UUID, [RemoteTweakPackage], String?).self) { group in
                for repo in batch {
                    group.addTask {
                        await Self.fetchOne(repo: repo, session: session, cacheDir: cacheDir)
                    }
                }
                var out: [(UUID, [RemoteTweakPackage], String?)] = []
                for await r in group { out.append(r) }
                return out
            }

            for (repoID, pkgs, err) in results {
                done += 1
                collectedByRepo[repoID] = pkgs
                if let idx = store.tweakRepos.firstIndex(where: { $0.id == repoID }) {
                    store.tweakRepos[idx].lastError = err
                    if err == nil {
                        store.tweakRepos[idx].packageCount = pkgs.count
                        store.tweakRepos[idx].lastRefreshedAt = Date()
                    }
                }
            }

            packages = collectedByRepo.values
                .flatMap { $0 }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            refreshProgress = Double(done) / Double(total)
        }

        store.saveTweakRepos()
        store.appendLog("Tweaks", "Đã đồng bộ \(enabled.count) kho Tweak — \(packages.count) gói .deb/.dylib", level: .success)
    }

    public func addCustomRepo(rawURL: String, name: String? = nil, store: WorkspaceStore = .shared) async -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: trimmed), let host = u.host else {
            return "URL kho Tweak không hợp lệ."
        }
        let base: String
        let pkgsURL: String
        if trimmed.hasSuffix(".json") || trimmed.hasSuffix("Packages") || trimmed.hasSuffix("Packages.gz") {
            pkgsURL = trimmed
            base = u.deletingLastPathComponent().absoluteString
        } else {
            base = trimmed.hasSuffix("/") ? trimmed : "\(trimmed)/"
            pkgsURL = base + "Packages.gz"
        }

        if store.tweakRepos.contains(where: { $0.packagesURL.caseInsensitiveCompare(pkgsURL) == .orderedSame }) {
            return "Kho Tweak này đã tồn tại."
        }

        let repo = TweakRepoSource(
            name: (name?.isEmpty == false) ? name! : host,
            baseURL: base,
            packagesURL: pkgsURL,
            description: "Custom APT / JSON Tweak Repo"
        )
        store.tweakRepos.insert(repo, at: 0)
        store.saveTweakRepos()
        await refreshAll(store: store)
        return nil
    }

    private func loadDiskCache() {
        let store = WorkspaceStore.shared
        var loaded: [RemoteTweakPackage] = []
        for repo in store.tweakRepos where repo.isEnabled {
            let file = cacheDir.appendingPathComponent("\(repo.id.uuidString).cache")
            if let data = try? Data(contentsOf: file) {
                loaded.append(contentsOf: Self.decodePackages(data, repo: repo))
            }
        }
        if !loaded.isEmpty {
            packages = loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    nonisolated private static func decodePackages(_ data: Data, repo: TweakRepoSource) -> [RemoteTweakPackage] {
        if let jsonPkgs = APTPackagesParser.parseJSON(data, repoName: repo.name, repoURL: repo.baseURL) {
            return jsonPkgs
        }
        guard let unzipped = APTPackagesParser.gunzipIfNeeded(data),
              let text = String(data: unzipped, encoding: .utf8) ?? String(data: unzipped, encoding: .isoLatin1) else {
            return []
        }
        return APTPackagesParser.parse(text: text, repoName: repo.name, baseURL: repo.baseURL)
    }

    nonisolated private static func fetchOne(repo: TweakRepoSource, session: URLSession, cacheDir: URL) async -> (UUID, [RemoteTweakPackage], String?) {
        let candidateURLs: [String] = {
            if repo.packagesURL.hasSuffix("Packages.gz") {
                return [repo.packagesURL, String(repo.packagesURL.dropLast(3))]
            }
            return [repo.packagesURL]
        }()

        var lastErr = "Không thể kết nối"
        for raw in candidateURLs {
            guard let url = URL(string: raw) else { continue }
            do {
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    lastErr = "HTTP \(http.statusCode)"
                    continue
                }
                let parsed = decodePackages(data, repo: repo)
                if !parsed.isEmpty {
                    let cacheFile = cacheDir.appendingPathComponent("\(repo.id.uuidString).cache")
                    try? data.write(to: cacheFile, options: .atomic)
                    return (repo.id, parsed, nil)
                }
                lastErr = "Không có gói hợp lệ"
            } catch {
                lastErr = error.localizedDescription
            }
        }

        let cacheFile = cacheDir.appendingPathComponent("\(repo.id.uuidString).cache")
        if let data = try? Data(contentsOf: cacheFile) {
            let cached = decodePackages(data, repo: repo)
            if !cached.isEmpty {
                return (repo.id, cached, "Offline (cache)")
            }
        }
        return (repo.id, [], lastErr)
    }
}
