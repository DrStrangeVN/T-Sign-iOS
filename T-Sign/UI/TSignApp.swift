// language: Swift, file: TSignApp.swift, target: iOS 17+ / Swift 5.9

import LocalAuthentication
import SwiftUI

@main
struct TSignApp: App {
    @StateObject private var store = WorkspaceStore.shared
    @StateObject private var sourceEngine = SourceEngine.shared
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
    let provisionURL: URL
    let hint: String?
}

private struct TSignRootView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var signer: TSignEngine
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var otaServer: LocalOTAServer
    @EnvironmentObject var updater: AppUpdateManager

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isUnlocked: Bool = false
    @State private var selectedTab: Int = 0
    @State private var pendingOTAItem: LocalIPAItem?
    @State private var quickInstallPayload: QuickInstallPayload?
    @State private var studioItem: LocalIPAItem?
    @State private var certPrompt: RootCertPrompt?
    @State private var alertMessage: String?

    var body: some View {
        let palette = TAppIOSPalette(
            style: store.themeStyle,
            colorScheme: systemColorScheme,
            reduceTransparency: reduceTransparency
        )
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
        .environment(\.tAppIOSPalette, palette)
        .preferredColorScheme(store.themeStyle.preferredColorScheme)
        .tint(palette.accent)
        .onAppear {
            if !store.biometricLockEnabled {
                isUnlocked = true
            } else {
                authenticate()
            }
        }
        .task {
            await updater.checkForUpdates(manual: false, store: store)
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
            SigningStudioSheet(item: item) { signedItem in
                studioItem = nil
                selectedTab = 0
                if store.autoInstallAfterSign {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                        pendingOTAItem = signedItem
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
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                if url.pathComponents.contains("Inbox") {
                    try? FileManager.default.removeItem(at: url)
                }
            }

            if ext == "ipa" || ext == "tipa" {
                let localCopy = TSignDocumentPicker.copyToTempSandbox(url, tempDir: store.tempDir)
                defer { try? FileManager.default.removeItem(at: localCopy) }
                do {
                    let imported = try ArchiveAndDebTool.importIPA(from: localCopy, into: store)
                    selectedTab = 0
                    if store.autoInstallOnShare {
                        quickInstallPayload = QuickInstallPayload(source: .localIPA(imported, autoStart: true))
                    } else {
                        alertMessage = L10n.t("Đã nhập \(imported.displayName) vào Thư viện.", "Imported \(imported.displayName) to Library.", lang: store.language)
                    }
                } catch {
                    alertMessage = error.localizedDescription
                }
            } else if ext == "dylib" || ext == "deb" {
                let name = url.lastPathComponent
                let dest = store.tweaksDir.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.copyItem(at: url, to: dest)
                let size = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                store.tweaks.insert(TweakItem(name: name, fileName: name, kind: ext == "deb" ? .deb : .dylib, fileSize: size), at: 0)
                store.saveTweaks()
                selectedTab = 4
                alertMessage = L10n.t("Đã thêm tweak \(name).", "Added tweak \(name).", lang: store.language)
            } else if ext == "zip" || ext == "ksign" || ext == "esigncert" {
                let localCopy = TSignDocumentPicker.copyToTempSandbox(url, tempDir: store.tempDir)
                do {
                    let cert = try MobileProvisionParser.importCertificatePack(from: localCopy, into: store)
                    try? FileManager.default.removeItem(at: localCopy)
                    selectedTab = 3
                    alertMessage = L10n.t("Đã nhập gói chứng chỉ \(cert.name).", "Imported cert pack \(cert.name).", lang: store.language)
                } catch CertImportError.passwordRequiredForPack(let p12URL, let provisionURL) {
                    try? FileManager.default.removeItem(at: localCopy)
                    selectedTab = 3
                    certPrompt = RootCertPrompt(
                        p12URL: p12URL,
                        provisionURL: provisionURL,
                        hint: L10n.t("File .p12 cần mật khẩu — nhập mật khẩu bên dưới.", "This .p12 requires a password — enter it below.", lang: store.language)
                    )
                } catch {
                    try? FileManager.default.removeItem(at: localCopy)
                    selectedTab = 3
                    alertMessage = error.localizedDescription
                }
            } else if ext == "p12" || ext == "pfx" || ext == "mobileprovision" {
                let dest = store.extractedDir.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.copyItem(at: url, to: dest)
                selectedTab = 3
                alertMessage = L10n.t("Đã lưu \(url.lastPathComponent). Chạm + trong tab Chứng chỉ để ghép cặp.", "Saved \(url.lastPathComponent). Open Certificates to complete import.", lang: store.language)
            }
            return
        }

        guard let deepLink = ShareDeepLinkParser.parse(url) else { return }
        switch deepLink {
        case .shareImport(let port, let token, let mode, let expectedCount):
            selectedTab = 0
            quickInstallPayload = QuickInstallPayload(
                source: .shareTransfer(port: port, token: token, mode: mode, expectedCount: expectedCount)
            )
        case .openURL(let targetURL, let mode):
            let ext = targetURL.pathExtension.lowercased()
            if ext == "ipa" || ext == "tipa" {
                selectedTab = 0
                quickInstallPayload = QuickInstallPayload(
                    source: .remoteIPAURL(targetURL, autoInstall: mode == .install)
                )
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
                    alertMessage = L10n.t("Đã thêm \(res.added) nguồn mới.", "Added \(res.added) source(s).", lang: store.language)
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
