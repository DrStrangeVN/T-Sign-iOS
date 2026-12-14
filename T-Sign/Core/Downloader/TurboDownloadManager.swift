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
        req.setValue("T-Sign/1.0", forHTTPHeaderField: "User-Agent")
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
        Task { @MainActor in
            guard let id = taskIDMap[taskKey],
                  let idx = tasks.firstIndex(where: { $0.id == id }) else {
                try? fm.removeItem(at: tempCopy)
                return
            }

            let store = WorkspaceStore.shared
            let safeName = tasks[idx].title
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            let destName = "\(safeName)-\(UUID().uuidString.prefix(6)).ipa"
            let destURL = store.downloadsDir.appendingPathComponent(destName)
            try? fm.removeItem(at: destURL)
            try? fm.moveItem(at: tempCopy, to: destURL)

            do {
                let imported = try ArchiveAndDebTool.importIPA(from: destURL, into: store)
                try? fm.removeItem(at: destURL)
                tasks[idx].state = .completed
                tasks[idx].bytesPerSecond = 0
                tasks[idx].destinationURL = store.ipaURL(for: imported)
                store.appendLog("Download", "Tải & nhập thành công \(imported.displayName) (\(imported.formattedSize))", level: .success)

                let handler = completionHandlers.removeValue(forKey: id)
                handler?(imported)
            } catch {
                tasks[idx].state = .failed
                tasks[idx].errorMessage = error.localizedDescription
                store.appendLog("Download", "Lỗi nhập IPA \(tasks[idx].title): \(error.localizedDescription)", level: .error)
            }

            activeDownloadTasks.removeValue(forKey: taskKey)
            taskIDMap.removeValue(forKey: taskKey)
            BackgroundKeepAlive.shared.release(reason: "download-\(id.uuidString)")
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
