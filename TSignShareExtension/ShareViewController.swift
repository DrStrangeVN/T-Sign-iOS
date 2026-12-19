// language: Swift, file: ShareViewController.swift, target: iOS 17+ / ShareExtension

import SwiftUI
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
public final class ShareViewController: UIViewController {
    private var stagingDir: URL?
    private var server: ShareLoopbackHTTPServer?
    private var pendingDeepLinkURL: URL?
    private var expiringReleaseSemaphore: DispatchSemaphore?
    private var timeoutWorkItem: DispatchWorkItem?
    private var model = ShareExtensionViewModel()

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let host = UIHostingController(rootView: ShareExtensionCardView(
            model: model,
            onAction: { [weak self] mode in
                self?.dispatchToMainApp(mode: mode)
            },
            onRetryOpen: { [weak self] in
                self?.retryOpenHostApp()
            },
            onCancel: { [weak self] in
                self?.finishAndDismiss()
            }
        ))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)

        scheduleSafetyTimeout(seconds: 180)
        extractAttachments()
    }

    private func extractAttachments() {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else {
            model.errorText = "Không nhận được tệp hoặc liên kết nào."
            model.isLoading = false
            return
        }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("tsign-share-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        self.stagingDir = staging

        Task {
            var collectedFiles: [URL] = []
            var firstWebURL: URL?

            for provider in providers {
                if let fileURL = await Self.copyProviderFile(provider, to: staging) {
                    collectedFiles.append(fileURL)
                } else if firstWebURL == nil, let webURL = await Self.loadProviderWebURL(provider) {
                    firstWebURL = webURL
                }
            }

            await MainActor.run {
                self.model.isLoading = false
                if !collectedFiles.isEmpty {
                    self.model.sharedFiles = collectedFiles
                    self.model.totalBytes = collectedFiles.reduce(Int64(0)) { partial, url in
                        let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                        return partial + sz
                    }
                    let hasIPA = collectedFiles.contains { ["ipa", "tipa"].contains($0.pathExtension.lowercased()) }
                    self.model.containsIPA = hasIPA

                    // Immediately hand off straight into T-Sign's full Quick Install confirmation modal (LCSign-style)
                    // for IPAs, or auto-import for certificate packs / tweaks.
                    self.dispatchToMainApp(mode: hasIPA ? .confirm : .import)
                } else if let webURL = firstWebURL {
                    self.model.sharedWebURL = webURL
                    self.model.containsIPA = true
                    self.dispatchToMainApp(mode: .confirm)
                } else {
                    self.model.errorText = "Định dạng chia sẻ chưa được hỗ trợ."
                }
            }
        }
    }

    private func dispatchToMainApp(mode: IncomingShareMode) {
        model.errorText = nil
        model.needsManualOpenTap = false

        if let webURL = model.sharedWebURL, model.sharedFiles.isEmpty {
            var comps = URLComponents(string: "tsign://open-url")!
            comps.queryItems = [
                URLQueryItem(name: "url", value: webURL.absoluteString),
                URLQueryItem(name: "mode", value: mode.rawValue)
            ]
            if let target = comps.url {
                pendingDeepLinkURL = target
                model.isTransferring = true
                model.statusText = "Đang chuyển sang T-Sign..."
                openHostApp(target) { [weak self] opened in
                    guard let self else { return }
                    if opened {
                        self.scheduleAutoDismiss(after: 0.6)
                    } else {
                        self.model.isTransferring = false
                        self.model.needsManualOpenTap = true
                    }
                }
            }
            return
        }

        guard !model.sharedFiles.isEmpty else { return }
        model.isTransferring = true
        model.statusText = "Đang chuyển tệp sang T-Sign..."

        // If loopback server is already bound (e.g. user chose another mode), reuse its port immediately.
        if let existing = server, existing.port > 0 {
            let target = Self.buildShareImportURL(port: existing.port, token: existing.token, mode: mode, count: model.sharedFiles.count)
            pendingDeepLinkURL = target
            openHostApp(target) { [weak self] opened in
                guard let self else { return }
                if !opened {
                    self.model.isTransferring = false
                    self.model.needsManualOpenTap = true
                }
            }
            return
        }

        beginExpiringTransferKeepAlive()

        let loopback = ShareLoopbackHTTPServer(fileURLs: model.sharedFiles)
        self.server = loopback
        loopback.start(onReady: { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let port):
                    let target = Self.buildShareImportURL(port: port, token: loopback.token, mode: mode, count: self.model.sharedFiles.count)
                    self.pendingDeepLinkURL = target
                    self.model.statusText = "Đang mở T-Sign..."
                    self.openHostApp(target) { opened in
                        if !opened {
                            self.model.isTransferring = false
                            self.model.needsManualOpenTap = true
                        }
                    }
                case .failure(let error):
                    self.endExpiringTransferKeepAlive()
                    self.model.isTransferring = false
                    self.model.errorText = error.localizedDescription
                }
            }
        }, onDone: { [weak self] in
            Task { @MainActor in
                self?.finishAndDismiss()
            }
        })
    }

    private func retryOpenHostApp() {
        guard let target = pendingDeepLinkURL else {
            dispatchToMainApp(mode: model.containsIPA ? .confirm : .import)
            return
        }
        model.errorText = nil
        model.isTransferring = true
        model.needsManualOpenTap = false
        model.statusText = "Đang mở T-Sign..."
        openHostApp(target) { [weak self] opened in
            guard let self else { return }
            if !opened {
                self.model.isTransferring = false
                self.model.needsManualOpenTap = true
                self.model.errorText = "iOS chặn mở tự động — chạm lại nút bên dưới hoặc mở T-Sign trực tiếp."
            }
        }
    }

    private static func buildShareImportURL(port: UInt16, token: String, mode: IncomingShareMode, count: Int) -> URL {
        var comps = URLComponents(string: "tsign://share-import")!
        comps.queryItems = [
            URLQueryItem(name: "port", value: "\(port)"),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "mode", value: mode.rawValue),
            URLQueryItem(name: "count", value: "\(count)")
        ]
        return comps.url!
    }

    private func openHostApp(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) {
        var responder: UIResponder? = self
        while let current = responder {
            let dispatched = ShareOpenURLDispatcher.invokeOpenURL(on: current, url: url) { success in
                Task { @MainActor in completion(success) }
            }
            if dispatched {
                return
            }
            responder = current.next
        }

        if let context = extensionContext {
            context.open(url) { success in
                Task { @MainActor in completion(success) }
            }
        } else {
            Task { @MainActor in completion(false) }
        }
    }

    private func beginExpiringTransferKeepAlive() {
        endExpiringTransferKeepAlive()
        let sem = DispatchSemaphore(value: 0)
        expiringReleaseSemaphore = sem
        ProcessInfo.processInfo.performExpiringActivity(withReason: "T-Sign Share Transfer") { expired in
            if expired {
                sem.signal()
            } else {
                _ = sem.wait(timeout: .now() + 45)
            }
        }
    }

    private func endExpiringTransferKeepAlive() {
        expiringReleaseSemaphore?.signal()
        expiringReleaseSemaphore = nil
    }

    private func scheduleSafetyTimeout(seconds: TimeInterval) {
        timeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.finishAndDismiss()
        }
        timeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func scheduleAutoDismiss(after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.finishAndDismiss()
        }
    }

    private func finishAndDismiss() {
        timeoutWorkItem?.cancel()
        endExpiringTransferKeepAlive()
        server?.stop()
        server = nil
        pendingDeepLinkURL = nil
        if let stagingDir {
            try? FileManager.default.removeItem(at: stagingDir)
        }
        stagingDir = nil
        extensionContext?.completeRequest(returningItems: nil)
    }

    private static func copyProviderFile(_ provider: NSItemProvider, to folder: URL) async -> URL? {
        let preferredTypes: [String] = [
            "com.apple.itunes.ipa",
            "com.tsign.ios.tipa",
            "com.rsa.pkcs-12",
            "com.apple.mobileprovision",
            "org.debian.deb-archive",
            "com.apple.mach-o-dylib",
            UTType.zip.identifier,
            UTType.archive.identifier,
            UTType.fileURL.identifier,
            UTType.data.identifier,
            UTType.item.identifier
        ]

        let matchingType = preferredTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0) })
            ?? provider.registeredTypeIdentifiers.first
        guard let typeID = matchingType else { return nil }

        // Handle pure file URLs first when advertised explicitly
        if typeID == UTType.fileURL.identifier {
            let loadedURL: URL? = await withCheckedContinuation { cont in
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let url = item as? URL {
                        cont.resume(returning: url)
                    } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        cont.resume(returning: url)
                    } else {
                        cont.resume(returning: nil)
                    }
                }
            }
            if let loadedURL, loadedURL.isFileURL {
                let accessed = loadedURL.startAccessingSecurityScopedResource()
                defer { if accessed { loadedURL.stopAccessingSecurityScopedResource() } }
                let dest = uniqueDestination(named: loadedURL.lastPathComponent, in: folder)
                if (try? FileManager.default.copyItem(at: loadedURL, to: dest)) != nil {
                    return dest
                }
            }
        }

        guard typeID != UTType.url.identifier else { return nil }

        return await withCheckedContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: typeID) { tempURL, _ in
                guard let tempURL else {
                    cont.resume(returning: nil)
                    return
                }
                let fallbackExt = UTType(typeID)?.preferredFilenameExtension ?? "bin"
                let baseName = tempURL.lastPathComponent.isEmpty
                    ? (provider.suggestedName ?? "shared.\(fallbackExt)")
                    : tempURL.lastPathComponent
                let dest = uniqueDestination(named: baseName, in: folder)
                do {
                    try FileManager.default.copyItem(at: tempURL, to: dest)
                    cont.resume(returning: dest)
                } catch {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private static func loadProviderWebURL(_ provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) else { return nil }
        return await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL, !url.isFileURL {
                    cont.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str), !url.isFileURL {
                    cont.resume(returning: url)
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private static func uniqueDestination(named fileName: String, in folder: URL) -> URL {
        let candidate = folder.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        return folder.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(fileName)")
    }
}

@MainActor
private final class ShareExtensionViewModel: ObservableObject {
    @Published var isLoading = true
    @Published var isTransferring = false
    @Published var needsManualOpenTap = false
    @Published var sharedFiles: [URL] = []
    @Published var sharedWebURL: URL?
    @Published var totalBytes: Int64 = 0
    @Published var containsIPA = false
    @Published var statusText = "Đang đọc tệp chia sẻ..."
    @Published var errorText: String?
}

private struct ShareExtensionCardView: View {
    @ObservedObject var model: ShareExtensionViewModel
    let onAction: (IncomingShareMode) -> Void
    let onRetryOpen: () -> Void
    let onCancel: () -> Void

    private var iconImage: UIImage? {
        if let path = Bundle.main.path(forResource: "TSignDefault@3x", ofType: "png"),
           let img = UIImage(contentsOfFile: path) {
            return img
        }
        return UIImage(named: "TSignDefault")
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }

            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    if let iconImage {
                        Image(uiImage: iconImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("T-Sign")
                            .font(.system(size: 17, weight: .bold))
                        Text(summaryTitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if model.isLoading || model.isTransferring {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(model.statusText)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                } else {
                    if let error = model.errorText {
                        Text(error)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 4)
                    }

                    if model.needsManualOpenTap {
                        Button(action: onRetryOpen) {
                            Label("Mở T-Sign để Cài đặt", systemImage: "bolt.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Color(red: 0.02, green: 0.71, blue: 0.83))
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    } else if model.containsIPA {
                        VStack(spacing: 10) {
                            Button {
                                onAction(.confirm)
                            } label: {
                                Label("Mở trong T-Sign", systemImage: "bolt.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(Color(red: 0.02, green: 0.71, blue: 0.83))
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            HStack(spacing: 10) {
                                Button {
                                    onAction(.studio)
                                } label: {
                                    Label("Tuỳ chỉnh & Ký", systemImage: "slider.horizontal.3")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 11)
                                        .background(Color.secondary.opacity(0.14))
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    onAction(.import)
                                } label: {
                                    Label("Chỉ nhập", systemImage: "tray.and.arrow.down")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 11)
                                        .background(Color.secondary.opacity(0.14))
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(18)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
            .padding(.horizontal, 20)
        }
    }

    private var summaryTitle: String {
        if let webURL = model.sharedWebURL, model.sharedFiles.isEmpty {
            return webURL.lastPathComponent.isEmpty ? webURL.host ?? webURL.absoluteString : webURL.lastPathComponent
        }
        if model.sharedFiles.count == 1, let first = model.sharedFiles.first {
            let size = ByteCountFormatter.string(fromByteCount: model.totalBytes, countStyle: .file)
            return "\(first.lastPathComponent) · \(size)"
        }
        if model.sharedFiles.count > 1 {
            let size = ByteCountFormatter.string(fromByteCount: model.totalBytes, countStyle: .file)
            return "\(model.sharedFiles.count) tệp · \(size)"
        }
        return "Chuẩn bị tệp..."
    }
}
