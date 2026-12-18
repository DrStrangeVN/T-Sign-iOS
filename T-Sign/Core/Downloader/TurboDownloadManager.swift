// language: Swift, file: TurboDownloadManager.swift, target: iOS 17+ / Swift 5.9

import CryptoKit
import Foundation

private struct PersistedDownloadRecord: Codable {
    let id: UUID
    let title: String
    let subtitle: String
    let sourceURL: String
    let iconURL: String?
    let bytesReceived: Int64
    let totalBytes: Int64
    let autoSignAfterDownload: Bool
    let hasResumeBlob: Bool
}

@MainActor
public final class TurboDownloadManager: NSObject, ObservableObject {
    public static let shared = TurboDownloadManager()
    public static let backgroundSessionIdentifier = "com.tsign.ios.bgdownload"

    @Published public var tasks: [DownloadTaskItem] = []

    /// Invoked by `TSignAppDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`
    /// so iOS wakes and finishes background downloads cleanly even when suspended.
    public var backgroundCompletionHandler: (() -> Void)?

    private var urlSession: URLSession!
    private var activeDownloadTasks: [Int: URLSessionDownloadTask] = [:]
    private var taskIDMap: [Int: UUID] = [:]
    private var resumeDataMap: [UUID: Data] = [:]
    private var lastSampleTime: [UUID: Date] = [:]
    private var lastSampleBytes: [UUID: Int64] = [:]
    private var completionHandlers: [UUID: (LocalIPAItem) -> Void] = [:]

    private let resumeDir: URL
    private let queueStateURL: URL

    public override init() {
        let store = WorkspaceStore.shared
        self.resumeDir = store.tempDir.appendingPathComponent("download_resume", isDirectory: true)
        self.queueStateURL = store.rootDir.appendingPathComponent(".state/downloads_queue.json")
        try? FileManager.default.createDirectory(at: resumeDir, withIntermediateDirectories: true)

        super.init()

        let isUnitTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let config: URLSessionConfiguration
        if isUnitTest {
            config = URLSessionConfiguration.default
        } else {
            config = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
            config.sessionSendsLaunchEvents = true
            config.isDiscretionary = false
        }
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        config.allowsCellularAccess = true
        self.urlSession = URLSession(configuration: config, delegate: self, delegateQueue: .main)

        restorePersistedQueue()
    }

    public var activeTasks: [DownloadTaskItem] {
        tasks.filter { $0.state == .downloading || $0.state == .queued }
    }

    public func activeDownload(for urlString: String?) -> DownloadTaskItem? {
        guard let urlString, !urlString.isEmpty else { return nil }
        return tasks.first {
            $0.sourceURL.absoluteString.caseInsensitiveCompare(urlString) == .orderedSame
                && ($0.state == .downloading || $0.state == .queued || $0.state == .paused)
        }
    }

    public func enqueue(
        title: String,
        subtitle: String,
        url: URL,
        iconURL: String? = nil,
        autoSignAfterDownload: Bool = false,
        onImported: ((LocalIPAItem) -> Void)? = nil
    ) {
        if let existing = tasks.first(where: { $0.sourceURL == url && ($0.state == .downloading || $0.state == .queued) }) {
            if let onImported {
                completionHandlers[existing.id] = onImported
            }
            return
        }
        if let paused = tasks.first(where: { $0.sourceURL == url && $0.state == .paused }) {
            if let onImported {
                completionHandlers[paused.id] = onImported
            }
            resume(id: paused.id)
            return
        }

        let id = UUID()
        let item = DownloadTaskItem(
            id: id,
            title: title,
            subtitle: subtitle,
            sourceURL: url,
            iconURL: iconURL,
            state: .downloading,
            bytesReceived: 0,
            totalBytes: 0,
            bytesPerSecond: 0,
            errorMessage: nil,
            autoSignAfterDownload: autoSignAfterDownload,
            destinationURL: nil
        )
        tasks.insert(item, at: 0)
        if let onImported {
            completionHandlers[id] = onImported
        }

        BackgroundKeepAlive.shared.retain(reason: "download-\(id.uuidString)", enabled: WorkspaceStore.shared.keepAliveEnabled)

        var req = URLRequest(url: url)
        req.setValue("T-Sign/2.4 (iOS)", forHTTPHeaderField: "User-Agent")
        let dlTask = urlSession.downloadTask(with: req)
        dlTask.taskDescription = id.uuidString
        activeDownloadTasks[dlTask.taskIdentifier] = dlTask
        taskIDMap[dlTask.taskIdentifier] = id
        lastSampleTime[id] = Date()
        lastSampleBytes[id] = 0
        dlTask.resume()
        persistQueue()

        WorkspaceStore.shared.appendLog("Download", "Bắt đầu tải nền \(title) từ \(url.host ?? url.absoluteString)", level: .info)
    }

    public func pause(id: UUID) {
        guard let pair = taskIDMap.first(where: { $0.value == id }),
              let dlTask = activeDownloadTasks[pair.key] else { return }
        dlTask.cancel { [weak self] data in
            Task { @MainActor in
                if let data {
                    self?.resumeDataMap[id] = data
                    self?.writeResumeBlob(data, for: id)
                }
                if let idx = self?.tasks.firstIndex(where: { $0.id == id }) {
                    self?.tasks[idx].state = .paused
                    self?.tasks[idx].bytesPerSecond = 0
                }
                self?.activeDownloadTasks.removeValue(forKey: pair.key)
                self?.taskIDMap.removeValue(forKey: pair.key)
                self?.persistQueue()
                BackgroundKeepAlive.shared.release(reason: "download-\(id.uuidString)")
            }
        }
    }

    public func resume(id: UUID) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].state = .downloading
        tasks[idx].errorMessage = nil
        BackgroundKeepAlive.shared.retain(reason: "download-\(id.uuidString)", enabled: WorkspaceStore.shared.keepAliveEnabled)

        let dlTask: URLSessionDownloadTask
        if let resumeData = resumeDataMap.removeValue(forKey: id) ?? readResumeBlob(for: id) {
            removeResumeBlob(for: id)
            dlTask = urlSession.downloadTask(withResumeData: resumeData)
        } else {
            var req = URLRequest(url: tasks[idx].sourceURL)
            req.setValue("T-Sign/2.4 (iOS)", forHTTPHeaderField: "User-Agent")
            dlTask = urlSession.downloadTask(with: req)
        }
        dlTask.taskDescription = id.uuidString
        activeDownloadTasks[dlTask.taskIdentifier] = dlTask
        taskIDMap[dlTask.taskIdentifier] = id
        lastSampleTime[id] = Date()
        lastSampleBytes[id] = tasks[idx].bytesReceived
        dlTask.resume()
        persistQueue()
    }

    public func cancel(id: UUID) {
        if let pair = taskIDMap.first(where: { $0.value == id }),
           let dlTask = activeDownloadTasks[pair.key] {
            dlTask.cancel()
            activeDownloadTasks.removeValue(forKey: pair.key)
            taskIDMap.removeValue(forKey: pair.key)
        }
        resumeDataMap.removeValue(forKey: id)
        removeResumeBlob(for: id)
        completionHandlers.removeValue(forKey: id)
        tasks.removeAll { $0.id == id }
        persistQueue()
        BackgroundKeepAlive.shared.release(reason: "download-\(id.uuidString)")
    }

    public func clearCompleted() {
        tasks.removeAll { $0.state == .completed || $0.state == .failed }
        persistQueue()
    }

    // MARK: - Persistence & Background Reconnect

    private func resumeBlobURL(for id: UUID) -> URL {
        resumeDir.appendingPathComponent("\(id.uuidString).resume")
    }

    private func writeResumeBlob(_ data: Data, for id: UUID) {
        try? data.write(to: resumeBlobURL(for: id), options: .atomic)
    }

    private func readResumeBlob(for id: UUID) -> Data? {
        try? Data(contentsOf: resumeBlobURL(for: id))
    }

    private func removeResumeBlob(for id: UUID) {
        try? FileManager.default.removeItem(at: resumeBlobURL(for: id))
    }

    private func persistQueue() {
        let records = tasks
            .filter { $0.state == .downloading || $0.state == .queued || $0.state == .paused }
            .map { item in
                PersistedDownloadRecord(
                    id: item.id,
                    title: item.title,
                    subtitle: item.subtitle,
                    sourceURL: item.sourceURL.absoluteString,
                    iconURL: item.iconURL,
                    bytesReceived: item.bytesReceived,
                    totalBytes: item.totalBytes,
                    autoSignAfterDownload: item.autoSignAfterDownload,
                    hasResumeBlob: resumeDataMap[item.id] != nil || FileManager.default.fileExists(atPath: resumeBlobURL(for: item.id).path)
                )
            }
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: queueStateURL, options: .atomic)
        }
    }

    private func restorePersistedQueue() {
        guard let data = try? Data(contentsOf: queueStateURL),
              let records = try? JSONDecoder().decode([PersistedDownloadRecord].self, from: data),
              !records.isEmpty else { return }

        var restored: [DownloadTaskItem] = []
        for rec in records {
            guard let url = URL(string: rec.sourceURL) else { continue }
            restored.append(DownloadTaskItem(
                id: rec.id,
                title: rec.title,
                subtitle: rec.subtitle,
                sourceURL: url,
                iconURL: rec.iconURL,
                state: .paused,
                bytesReceived: rec.bytesReceived,
                totalBytes: rec.totalBytes,
                bytesPerSecond: 0,
                errorMessage: nil,
                autoSignAfterDownload: rec.autoSignAfterDownload,
                destinationURL: nil
            ))
        }
        tasks = restored

        // Re-attach any background download tasks still running in URLSession daemon
        urlSession.getTasksWithCompletionHandler { [weak self] _, _, downloadTasks in
            Task { @MainActor in
                guard let self else { return }
                for dlTask in downloadTasks {
                    if let desc = dlTask.taskDescription,
                       let uuid = UUID(uuidString: desc),
                       let idx = self.tasks.firstIndex(where: { $0.id == uuid }) {
                        self.activeDownloadTasks[dlTask.taskIdentifier] = dlTask
                        self.taskIDMap[dlTask.taskIdentifier] = uuid
                        self.tasks[idx].state = (dlTask.state == .running) ? .downloading : .paused
                    }
                }
            }
        }
    }
}

extension TurboDownloadManager: URLSessionDownloadDelegate {
    nonisolated public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            let handler = backgroundCompletionHandler
            backgroundCompletionHandler = nil
            handler?()
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskKey = downloadTask.taskIdentifier
        let taskDesc = downloadTask.taskDescription
        Task { @MainActor in
            let resolvedID = taskIDMap[taskKey] ?? taskDesc.flatMap(UUID.init)
            guard let id = resolvedID,
                  let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
            if taskIDMap[taskKey] == nil {
                taskIDMap[taskKey] = id
                activeDownloadTasks[taskKey] = downloadTask
            }

            let now = Date()
            let prevTime = lastSampleTime[id] ?? now
            let elapsed = now.timeIntervalSince(prevTime)
            if elapsed >= 0.4 {
                let prevBytes = lastSampleBytes[id] ?? 0
                let delta = max(0, totalBytesWritten - prevBytes)
                tasks[idx].bytesPerSecond = Double(delta) / elapsed
                lastSampleTime[id] = now
                lastSampleBytes[id] = totalBytesWritten
            }
            tasks[idx].bytesReceived = totalBytesWritten
            if totalBytesExpectedToWrite > 0 {
                tasks[idx].totalBytes = totalBytesExpectedToWrite
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let fm = FileManager.default
        let tempCopy = fm.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString).ipa")
        try? fm.removeItem(at: tempCopy)
        do {
            try fm.moveItem(at: location, to: tempCopy)
        } catch {
            try? fm.copyItem(at: location, to: tempCopy)
        }

        let taskKey = downloadTask.taskIdentifier
        let taskDesc = downloadTask.taskDescription
        let httpStatus = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let suggestedFilename = downloadTask.response?.suggestedFilename
        Task { @MainActor in
            let resolvedID = taskIDMap[taskKey] ?? taskDesc.flatMap(UUID.init)
            guard let id = resolvedID,
                  let idx = tasks.firstIndex(where: { $0.id == id }) else {
                try? fm.removeItem(at: tempCopy)
                return
            }

            let taskTitle = tasks[idx].title
            let sourceExt = tasks[idx].sourceURL.pathExtension.lowercased()
            let titleExt = URL(fileURLWithPath: taskTitle).pathExtension.lowercased()
            let suggestedExt = suggestedFilename.map { URL(fileURLWithPath: $0).pathExtension.lowercased() } ?? ""
            let detectedExt = [titleExt, suggestedExt, sourceExt].first(where: { !$0.isEmpty }) ?? "ipa"

            defer {
                activeDownloadTasks.removeValue(forKey: taskKey)
                taskIDMap.removeValue(forKey: taskKey)
                removeResumeBlob(for: id)
                persistQueue()
                BackgroundKeepAlive.shared.release(reason: "download-\(id.uuidString)")
            }

            if !(200...299).contains(httpStatus) {
                try? fm.removeItem(at: tempCopy)
                tasks[idx].state = .failed
                tasks[idx].bytesPerSecond = 0
                tasks[idx].errorMessage = "HTTP \(httpStatus)"
                WorkspaceStore.shared.appendLog("Download", "Lỗi tải \(taskTitle): HTTP \(httpStatus)", level: .error)
                return
            }

            let store = WorkspaceStore.shared
            let safeBase = taskTitle
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            let hasExtSuffix = safeBase.lowercased().hasSuffix(".\(detectedExt)")
            let destName = hasExtSuffix ? safeBase : "\(safeBase)-\(UUID().uuidString.prefix(6)).\(detectedExt)"
            let destURL = store.downloadsDir.appendingPathComponent(destName)
            try? fm.removeItem(at: destURL)
            try? fm.moveItem(at: tempCopy, to: destURL)

            do {
                if detectedExt == "deb" || detectedExt == "dylib" {
                    let tweakDest = store.tweaksDir.appendingPathComponent(destName)
                    try? fm.removeItem(at: tweakDest)
                    try fm.moveItem(at: destURL, to: tweakDest)
                    let size = store.directoryOrFileSize(tweakDest)
                    let kind: TweakKind = (detectedExt == "deb") ? .deb : .dylib
                    store.upsertTweak(name: destName, fileName: destName, kind: kind, fileSize: size)
                    if let liveIdx = tasks.firstIndex(where: { $0.id == id }) {
                        tasks[liveIdx].state = .completed
                        tasks[liveIdx].bytesPerSecond = 0
                        tasks[liveIdx].destinationURL = tweakDest
                    }
                    TSignHaptics.success()
                    store.appendLog("Download", "Đã tải Tweak \(destName) vào Kho Tweak", level: .success)
                } else if detectedExt == "zip" || detectedExt == "ksign" || detectedExt == "esigncert" {
                    do {
                        let cert = try await MobileProvisionParser.importCertificatePackAsync(from: destURL, into: store)
                        try? fm.removeItem(at: destURL)
                        if let liveIdx = tasks.firstIndex(where: { $0.id == id }) {
                            tasks[liveIdx].state = .completed
                            tasks[liveIdx].bytesPerSecond = 0
                        }
                        TSignHaptics.success()
                        store.appendLog("Download", "Đã tải & nhập chứng chỉ \(cert.name)", level: .success)
                    } catch CertImportError.passwordRequiredForPack(let p12URL, let provURL) {
                        try? fm.removeItem(at: p12URL)
                        try? fm.removeItem(at: provURL)
                        if let liveIdx = tasks.firstIndex(where: { $0.id == id }) {
                            tasks[liveIdx].state = .completed
                            tasks[liveIdx].bytesPerSecond = 0
                            tasks[liveIdx].destinationURL = destURL
                        }
                        store.appendLog("Download", "Đã tải gói chứng chỉ \(destName) (cần mật khẩu P12 — mở tab Tệp để nhập)", level: .warning)
                    } catch {
                        if let liveIdx = tasks.firstIndex(where: { $0.id == id }) {
                            tasks[liveIdx].state = .completed
                            tasks[liveIdx].bytesPerSecond = 0
                            tasks[liveIdx].destinationURL = destURL
                        }
                        store.appendLog("Download", "Đã tải gói \(destName) vào Downloads", level: .success)
                    }
                } else if detectedExt == "p12" || detectedExt == "pfx" || detectedExt == "mobileprovision" {
                    let extractedDest = store.extractedDir.appendingPathComponent(destName)
                    try? fm.removeItem(at: extractedDest)
                    try fm.moveItem(at: destURL, to: extractedDest)
                    if let liveIdx = tasks.firstIndex(where: { $0.id == id }) {
                        tasks[liveIdx].state = .completed
                        tasks[liveIdx].bytesPerSecond = 0
                        tasks[liveIdx].destinationURL = extractedDest
                    }
                    store.appendLog("Download", "Đã tải tệp chứng chỉ \(destName) vào Extracted", level: .success)
                } else {
                    let imported = try await ArchiveAndDebTool.importIPAAsync(from: destURL, into: store)
                    try? fm.removeItem(at: destURL)
                    if let liveIdx = tasks.firstIndex(where: { $0.id == id }) {
                        tasks[liveIdx].state = .completed
                        tasks[liveIdx].bytesPerSecond = 0
                        tasks[liveIdx].destinationURL = store.ipaURL(for: imported)
                    }
                    TSignHaptics.success()
                    store.appendLog("Download", "Tải & nhập thành công \(imported.displayName) (\(imported.formattedSize))", level: .success)

                    let handler = completionHandlers.removeValue(forKey: id)
                    handler?(imported)
                }
            } catch {
                try? fm.removeItem(at: destURL)
                if let liveIdx = tasks.firstIndex(where: { $0.id == id }) {
                    tasks[liveIdx].state = .failed
                    tasks[liveIdx].errorMessage = error.localizedDescription
                }
                TSignHaptics.error()
                store.appendLog("Download", "Lỗi nhập \(taskTitle): \(error.localizedDescription)", level: .error)
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        let taskKey = task.taskIdentifier
        let taskDesc = task.taskDescription
        let resumeBlob = nsErr.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in
            let resolvedID = taskIDMap[taskKey] ?? taskDesc.flatMap(UUID.init)
            guard let id = resolvedID,
                  let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
            if let resumeBlob {
                resumeDataMap[id] = resumeBlob
                writeResumeBlob(resumeBlob, for: id)
                tasks[idx].state = .paused
            } else {
                tasks[idx].state = .failed
            }
            tasks[idx].bytesPerSecond = 0
            tasks[idx].errorMessage = error.localizedDescription
            WorkspaceStore.shared.appendLog("Download", "Lỗi tải \(tasks[idx].title): \(error.localizedDescription)", level: .error)
            activeDownloadTasks.removeValue(forKey: taskKey)
            taskIDMap.removeValue(forKey: taskKey)
            persistQueue()
            BackgroundKeepAlive.shared.release(reason: "download-\(id.uuidString)")
        }
    }
}
