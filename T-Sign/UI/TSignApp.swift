// language: Swift, file: TSignApp.swift, target: iOS 17+ / Swift 5.9

import LocalAuthentication
import SwiftUI
import UIKit

final class TSignAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        if identifier == TurboDownloadManager.backgroundSessionIdentifier {
            Task { @MainActor in
                TurboDownloadManager.shared.backgroundCompletionHandler = completionHandler
            }
        } else {
            completionHandler()
        }
    }
}

extension Notification.Name {
    static let tsignShowOnboarding = Notification.Name("tsign.showOnboarding")
}

@main
struct TSignApp: App {
    @UIApplicationDelegateAdaptor(TSignAppDelegate.self) private var appDelegate

    @StateObject private var store = WorkspaceStore.shared
    @StateObject private var sourceEngine = SourceEngine.shared
    @StateObject private var tweakRepoEngine = TweakRepoEngine.shared
    @StateObject private var downloader = TurboDownloadManager.shared
    @StateObject private var signer = TSignEngine.shared
    @StateObject private var otaServer = LocalOTAServer.shared
    @StateObject private var wifiServer = WiFiUploaderServer.shared
    @StateObject private var updater = AppUpdateManager.shared

    var body: some Scene {
        WindowGroup {
            TSignRootView()
                .environmentObject(store)
                .environmentObject(sourceEngine)
                .environmentObject(tweakRepoEngine)
                .environmentObject(downloader)
                .environmentObject(signer)
                .environmentObject(otaServer)
                .environmentObject(wifiServer)
                .environmentObject(updater)
        }
    }
}

private struct RootCertPrompt: Identifiable {
    let id = UUID()
    let p12URL: URL
    let provisionURL: URL?
    let hint: String?
}

private struct PendingRemoteURLConfirm: Identifiable {
    let id = UUID()
    let url: URL
    let autoInstall: Bool
}

private struct TSignRootView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var signer: TSignEngine
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var otaServer: LocalOTAServer
    @EnvironmentObject var updater: AppUpdateManager

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase

    @State private var isUnlocked: Bool = false
    @State private var selectedTab: Int = 0
    @State private var pendingOTAItem: LocalIPAItem?
    @State private var quickInstallPayload: QuickInstallPayload?
    @State private var studioItem: LocalIPAItem?
    @State private var certPrompt: RootCertPrompt?
    @State private var pendingRemoteConfirm: PendingRemoteURLConfirm?
    @State private var showOnboarding: Bool = false
    @State private var isImportingIncomingFile: Bool = false
    @State private var alertMessage: String?

    private var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some View {
        let palette = TAppIOSPalette(
            style: store.themeStyle,
            colorScheme: systemColorScheme,
            reduceTransparency: reduceTransparency
        )
        ZStack(alignment: .top) {
            Group {
                if store.biometricLockEnabled && !isUnlocked {
                    BiometricLockView(palette: palette, language: store.language) {
                        authenticate()
                    }
                } else {
                    MainTabView(
                        selectedTab: $selectedTab,
                        pendingOTAItem: $pendingOTAItem,
                        quickInstallPayload: $quickInstallPayload
                    )
                }
            }

            if isImportingIncomingFile {
                HStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(L10n.t("Đang nhập tệp vào T-Sign...", "Importing file into T-Sign...", lang: store.language))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(palette.accent))
                .shadow(color: palette.controlShadow, radius: 12, y: 4)
                .padding(.top, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .environment(\.tAppIOSPalette, palette)
        .preferredColorScheme(store.themeStyle.preferredColorScheme)
        .tint(palette.accent)
        .onAppear {
            if !store.biometricLockEnabled {
                isUnlocked = true
            } else {
                authenticate()
            }
            if !isRunningUnitTests && !store.hasCompletedOnboarding {
                showOnboarding = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tsignShowOnboarding)) { _ in
            showOnboarding = true
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingSheet(onRequestImportCert: {
                selectedTab = 3
            })
            .environmentObject(store)
            .environment(\.tAppIOSPalette, palette)
        }
        .task {
            guard !isRunningUnitTests else { return }
            await updater.checkForUpdates(manual: false, store: store)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, !isRunningUnitTests else { return }
            Task {
                await updater.checkForUpdatesIfStale(minInterval: 1800, store: store)
            }
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .sheet(isPresented: $updater.showUpdateSheet) {
            AppUpdateSheet()
                .environmentObject(store)
                .environment(\.tAppIOSPalette, palette)
        }
        .sheet(item: $pendingOTAItem) { item in
            OTAInstallSheet(item: item)
                .environmentObject(store)
                .environmentObject(otaServer)
                .environment(\.tAppIOSPalette, palette)
        }
        .sheet(item: $quickInstallPayload) { payload in
            QuickInstallSheet(
                payload: payload,
                onOpenStudio: { item in
                    selectedTab = 0
                    quickInstallPayload = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                        studioItem = item
                    }
                },
                onNonIPACompleted: { tabIndex, msg in
                    selectedTab = tabIndex
                    quickInstallPayload = nil
                    alertMessage = msg
                },
                onNeedCertPassword: { p12URL, provisionURL, hint in
                    selectedTab = 3
                    quickInstallPayload = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                        certPrompt = RootCertPrompt(p12URL: p12URL, provisionURL: provisionURL, hint: hint)
                    }
                }
            )
            .environmentObject(store)
            .environmentObject(signer)
            .environmentObject(otaServer)
            .environment(\.tAppIOSPalette, palette)
        }
        .sheet(item: $studioItem) { item in
            SigningStudioSheet(item: item) { resultItem in
                studioItem = nil
                selectedTab = 0
                if resultItem.isSigned {
                    if store.autoInstallAfterSign {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                            pendingOTAItem = resultItem
                        }
                    }
                } else {
                    let msg = L10n.t(
                        "Đã sửa & đóng gói \(resultItem.displayName) vào mục Chưa ký (không ký chữ ký mã). Bạn có thể xuất tệp hoặc ký trước khi cài OTA.",
                        "Modified & repacked \(resultItem.displayName) into Unsigned (not code-signed). Export the .ipa or sign it before OTA install.",
                        lang: store.language
                    )
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        alertMessage = msg
                    }
                }
            }
            .environmentObject(store)
            .environmentObject(signer)
            .environment(\.tAppIOSPalette, palette)
        }
        .sheet(item: $certPrompt) { prompt in
            ImportCertSheet(
                preselectedP12URL: prompt.p12URL,
                preselectedProvisionURL: prompt.provisionURL,
                initialHint: prompt.hint
            )
            .environmentObject(store)
            .environment(\.tAppIOSPalette, palette)
        }
        .alert(
            L10n.t("Xác nhận tải IPA từ liên kết ngoài", "Confirm External IPA Download", lang: store.language),
            isPresented: Binding(get: { pendingRemoteConfirm != nil }, set: { if !$0 { pendingRemoteConfirm = nil } }),
            presenting: pendingRemoteConfirm
        ) { req in
            Button(L10n.t("Tải & Cài đặt", "Download & Install", lang: store.language)) {
                selectedTab = 0
                quickInstallPayload = QuickInstallPayload(source: .remoteIPAURL(req.url, autoInstall: req.autoInstall))
                pendingRemoteConfirm = nil
            }
            Button(L10n.t("Huỷ", "Cancel", lang: store.language), role: .cancel) {
                pendingRemoteConfirm = nil
            }
        } message: { req in
            Text(req.url.absoluteString)
        }
        .alert("T-Sign", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func authenticate() {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Mở khóa kho chứng chỉ T-Sign") { success, _ in
                Task { @MainActor in
                    if success { isUnlocked = true }
                }
            }
        } else {
            isUnlocked = true
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if showOnboarding {
            showOnboarding = false
        }
        if !store.hasCompletedOnboarding {
            store.hasCompletedOnboarding = true
        }
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            let supportedExts: Set<String> = ["ipa", "tipa", "dylib", "deb", "bundle", "zip", "ksign", "esigncert", "p12", "pfx", "mobileprovision"]
            guard supportedExts.contains(ext) else {
                if url.pathComponents.contains("Inbox") {
                    try? FileManager.default.removeItem(at: url)
                }
                return
            }

            let tempDir = store.tempDir
            let isInboxFile = url.pathComponents.contains("Inbox")
            isImportingIncomingFile = true
            Task {
                let localCopy = await TSignDocumentPicker.copyToTempSandboxAsync(url, tempDir: tempDir)
                if isInboxFile && localCopy != url {
                    try? FileManager.default.removeItem(at: url)
                }
                defer { isImportingIncomingFile = false }

                if ext == "ipa" || ext == "tipa" {
                    defer { try? FileManager.default.removeItem(at: localCopy) }
                    do {
                        let imported = try await ArchiveAndDebTool.importIPAAsync(from: localCopy, into: store)
                        selectedTab = 0
                        alertMessage = nil
                        quickInstallPayload = QuickInstallPayload(
                            source: .localIPA(imported, autoStart: false),
                            originalFileName: url.lastPathComponent,
                            importedOnTheFly: true
                        )
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                } else if ext == "dylib" || ext == "deb" || ext == "bundle" {
                    let name = url.lastPathComponent
                    let dest = store.tweaksDir.appendingPathComponent(name)
                    try? FileManager.default.removeItem(at: dest)
                    try? FileManager.default.moveItem(at: localCopy, to: dest)
                    let size = store.directoryOrFileSize(dest)
                    let kind: TweakKind = ext == "deb" ? .deb : (ext == "bundle" ? .bundle : .dylib)
                    store.upsertTweak(name: name, fileName: name, kind: kind, fileSize: size)
                    selectedTab = 4
                    alertMessage = L10n.t("Đã thêm tweak \(name).", "Added tweak \(name).", lang: store.language)
                } else if ext == "zip" || ext == "ksign" || ext == "esigncert" {
                    defer { try? FileManager.default.removeItem(at: localCopy) }
                    do {
                        let cert = try await MobileProvisionParser.importCertificatePackAsync(from: localCopy, into: store)
                        selectedTab = 3
                        alertMessage = L10n.t("Đã nhập gói chứng chỉ \(cert.name).", "Imported cert pack \(cert.name).", lang: store.language)
                    } catch CertImportError.passwordRequiredForPack(let p12URL, let provisionURL) {
                        selectedTab = 3
                        certPrompt = RootCertPrompt(
                            p12URL: p12URL,
                            provisionURL: provisionURL,
                            hint: L10n.t("File .p12 cần mật khẩu — nhập mật khẩu bên dưới.", "This .p12 requires a password — enter it below.", lang: store.language)
                        )
                    } catch {
                        selectedTab = 3
                        alertMessage = error.localizedDescription
                    }
                } else if ext == "p12" || ext == "pfx" || ext == "mobileprovision" {
                    let dest = store.extractedDir.appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.removeItem(at: dest)
                    try? FileManager.default.moveItem(at: localCopy, to: dest)
                    selectedTab = 3
                    alertMessage = L10n.t("Đã lưu \(url.lastPathComponent). Chạm + trong tab Chứng chỉ để ghép cặp.", "Saved \(url.lastPathComponent). Open Certificates to complete import.", lang: store.language)
                }
            }
            return
        }

        guard let deepLink = ShareDeepLinkParser.parse(url) else { return }
        switch deepLink {
        case .shareImport(let port, let token, let mode, let expectedCount):
            selectedTab = 0
            alertMessage = nil
            quickInstallPayload = QuickInstallPayload(
                source: .shareTransfer(port: port, token: token, mode: mode, expectedCount: expectedCount)
            )
        case .openURL(let targetURL, let mode):
            let ext = targetURL.pathExtension.lowercased()
            if ext == "ipa" || ext == "tipa" {
                pendingRemoteConfirm = PendingRemoteURLConfirm(url: targetURL, autoInstall: mode == .install)
            } else {
                selectedTab = 1
                Task {
                    let res = await sourceEngine.importSources(rawInput: targetURL.absoluteString, store: store)
                    if res.added > 0 {
                        alertMessage = L10n.t("Đã thêm \(res.added) nguồn mới.", "Added \(res.added) source(s).", lang: store.language)
                    }
                }
            }
        case .addSource(let rawSourceURL):
            selectedTab = 1
            Task {
                let res = await sourceEngine.importSources(rawInput: rawSourceURL, store: store)
                if res.added > 0 {
                    TSignHaptics.success()
                    alertMessage = L10n.t("Đã thêm \(res.added) nguồn mới.", "Added \(res.added) source(s).", lang: store.language)
                }
            }
        case .importSources(let rawData):
            selectedTab = 1
            let decoded = SourceEngine.decodeSourcesDeepLinkPayload(rawData)
            Task {
                let res = await sourceEngine.importSources(rawInput: decoded, store: store)
                if res.added > 0 {
                    TSignHaptics.success()
                    alertMessage = L10n.t("Đã nhập \(res.added) nguồn IPA từ mã QR/liên kết.", "Imported \(res.added) IPA source(s) from QR/link.", lang: store.language)
                } else if let err = res.error {
                    alertMessage = err
                } else {
                    alertMessage = L10n.t("Tất cả nguồn trong mã QR đã có sẵn.", "All sources from this QR link are already added.", lang: store.language)
                }
            }
        }
    }
}

private struct BiometricLockView: View {
    let palette: TAppIOSPalette
    let language: AppLanguage
    let onUnlock: () -> Void

    var body: some View {
        ZStack {
            palette.canvas.ignoresSafeArea()
            VStack(spacing: 18) {
                BentoSolidVectorGlyph(
                    systemName: "lock.shield.fill",
                    topColor: palette.accent,
                    bottomColor: palette.accent.opacity(0.75)
                )
                .scaleEffect(1.6)
                .padding(.bottom, 8)

                Text("T-Sign")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(palette.primaryText)

                Text(L10n.t("Kho chứng chỉ & IPA đang được bảo vệ", "Certificates & IPA vault is locked", lang: language))
                    .font(.system(size: 14))
                    .foregroundStyle(palette.secondaryText)

                Button(action: onUnlock) {
                    Text(L10n.t("Mở khóa bằng Face ID", "Unlock with Face ID", lang: language))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 13)
                        .background(palette.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(28)
            .tAppBorderlessCard(palette: palette, cornerRadius: 22)
            .padding(24)
        }
    }
}
