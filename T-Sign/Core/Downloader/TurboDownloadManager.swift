// language: Swift, file: TurboDownloadManager.swift, target: iOS 17+ / Swift 5.9

import CryptoKit
import Foundation

@MainActor
public final class TurboDownloadManager: NSObject, ObservableObject {
    public static let shared = TurboDownloadManager()

    @Published public var tasks: [DownloadTaskItem] = []

    private var urlSession: URLSession!
    private var activeDownloadTasks: [Int: URLSessionDownloadTask] = [:]
    private var taskIDMap: [Int: UUID] = [:]
    private var resumeDataMap: [UUID: Data] = [:]
    private var lastSampleTime: [UUID: Date] = [:]
    private var lastSampleBytes: [UUID: Int64] = [:]
    private var completionHandlers: [UUID: (LocalIPAItem) -> Void] = [:]

    public override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 1800
        config.allowsCellularAccess = true
        self.urlSession = URLSession(configuration: config, delegate: self, delegateQueue: .main)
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
        req.setValue("T-Sign/2.3 (iOS)", forHTTPHeaderField: "User-Agent")
        let dlTask = urlSession.downloadTask(with: req)
        activeDownloadTasks[dlTask.taskIdentifier] = dlTask
        taskIDMap[dlTask.taskIdentifier] = id
        lastSampleTime[id] = Date()
        lastSampleBytes[id] = 0
        dlTask.resume()

        WorkspaceStore.shared.appendLog("Download", "Bắt đầu tải \(title) từ \(url.host ?? url.absoluteString)", level: .info)
    }

    public func pause(id: UUID) {
        guard let pair = taskIDMap.first(where: { $0.value == id }),
              let dlTask = activeDownloadTasks[pair.key] else { return }
        dlTask.cancel { [weak self] data in
            Task { @MainActor in
                if let data {
                    self?.resumeDataMap[id] = data
                }
                if let idx = self?.tasks.firstIndex(where: { $0.id == id }) {
                    self?.tasks[idx].state = .paused
                    self?.tasks[idx].bytesPerSecond = 0
                }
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
        if let resumeData = resumeDataMap.removeValue(forKey: id) {
            dlTask = urlSession.downloadTask(withResumeData: resumeData)
        } else {
            dlTask = urlSession.downloadTask(with: tasks[idx].sourceURL)
        }
        activeDownloadTasks[dlTask.taskIdentifier] = dlTask
        taskIDMap[dlTask.taskIdentifier] = id
        lastSampleTime[id] = Date()
        lastSampleBytes[id] = tasks[idx].bytesReceived
        dlTask.resume()
    }

    public func cancel(id: UUID) {
        if let pair = taskIDMap.first(where: { $0.value == id }),
           let dlTask = activeDownloadTasks[pair.key] {
            dlTask.cancel()
            activeDownloadTasks.removeValue(forKey: pair.key)
            taskIDMap.removeValue(forKey: pair.key)
        }
        resumeDataMap.removeValue(forKey: id)
        completionHandlers.removeValue(forKey: id)
        tasks.removeAll { $0.id == id }
        BackgroundKeepAlive.shared.release(reason: "download-\(id.uuidString)")
    }

    public func clearCompleted() {
        tasks.removeAll { $0.state == .completed || $0.state == .failed }
    }
}

extension TurboDownloadManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        Task { @MainActor in
            guard let id = taskIDMap[downloadTask.taskIdentifier],
                  let idx = tasks.firstIndex(where: { $0.id == id }) else { return }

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
        let httpStatus = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let suggestedFilename = downloadTask.response?.suggestedFilename
        Task { @MainActor in
            guard let id = taskIDMap[taskKey],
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
                    store.appendLog("Download", "Đã tải Tweak \(destName) vào Kho Tweak", level: .success)
                } else if detectedExt == "zip" || detectedExt == "ksign" || detectedExt == "esigncert" {
                    do {
                        let cert = try await MobileProvisionParser.importCertificatePackAsync(from: destURL, into: store)
                        try? fm.removeItem(at: destURL)
                        if let liveIdx = tasks.firstIndex(where: { $0.id == id }) {
                            tasks[liveIdx].state = .completed
                            tasks[liveIdx].bytesPerSecond = 0
                        }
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
        Task { @MainActor in
            guard let id = taskIDMap[taskKey],
                  let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
            tasks[idx].state = .failed
            tasks[idx].bytesPerSecond = 0
            tasks[idx].errorMessage = error.localizedDescription
            WorkspaceStore.shared.appendLog("Download", "Lỗi tải \(tasks[idx].title): \(error.localizedDescription)", level: .error)
            activeDownloadTasks.removeValue(forKey: taskKey)
            taskIDMap.removeValue(forKey: taskKey)
            BackgroundKeepAlive.shared.release(reason: "download-\(id.uuidString)")
        }
    }
}
