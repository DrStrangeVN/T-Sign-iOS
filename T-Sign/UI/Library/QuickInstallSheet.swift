// language: Swift, file: QuickInstallSheet.swift, target: iOS 17+ / Swift 5.9

import CoreImage.CIFilterBuiltins
import SwiftUI

public enum QuickInstallSource: Equatable {
    case localIPA(LocalIPAItem, autoStart: Bool)
    case shareTransfer(port: UInt16, token: String, mode: IncomingShareMode, expectedCount: Int)
    case remoteIPAURL(URL, autoInstall: Bool)
}

public struct QuickInstallPayload: Identifiable, Equatable {
    public let id = UUID()
    public let source: QuickInstallSource

    public init(source: QuickInstallSource) {
        self.source = source
    }
}

private enum QuickInstallPhase: Equatable {
    case preparing(String)
    case readyToSign(LocalIPAItem)
    case importedOnly(LocalIPAItem)
    case signing(LocalIPAItem)
    case installing(LocalIPAItem)
    case failed(String)
}

struct QuickInstallSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var signer: TSignEngine
    @EnvironmentObject var otaServer: LocalOTAServer
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.openURL) var openURL
    @Environment(\.dismiss) var dismiss

    let payload: QuickInstallPayload
    var onOpenStudio: ((LocalIPAItem) -> Void)?
    var onNonIPACompleted: ((Int, String) -> Void)?
    var onNeedCertPassword: ((URL, URL, String?) -> Void)?

    @State private var phase: QuickInstallPhase = .preparing("Đang chuẩn bị...")
    @State private var selectedCertID: UUID?
    @State private var useAdHoc: Bool = false
    @State private var hasStartedPipeline: Bool = false
    @State private var hasAutoTriggeredITMS: Bool = false
    @State private var signedOutputItem: LocalIPAItem?

    private var activeItem: LocalIPAItem? {
        switch phase {
        case .readyToSign(let item), .importedOnly(let item), .signing(let item), .installing(let item):
            return item
        default:
            return signedOutputItem
        }
    }

    private var chosenCertificate: CertificateRecord? {
        guard !useAdHoc else { return nil }
        if let id = selectedCertID {
            return store.certificates.first(where: { $0.id == id })
        }
        return store.activeCertificate
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        headerCard

                        if let item = activeItem {
                            certificateSelectorCard(for: item)
                        }

                        actionAndStatusSection

                        if case .installing = phase,
                           let lanURL = otaServer.lanInstallURL,
                           let qr = makeQRCode(from: lanURL.absoluteString) {
                            lanQRCard(url: lanURL, qr: qr)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Ký & Cài luôn", "Quick Sign & Install", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) {
                        otaServer.stop()
                        dismiss()
                    }
                }
            }
            .task {
                guard !hasStartedPipeline else { return }
                hasStartedPipeline = true
                selectedCertID = store.selectedCertificateID ?? store.certificates.first?.id
                useAdHoc = (selectedCertID == nil)
                await startPipeline()
            }
            .onChange(of: otaServer.itmsURL) { _, newURL in
                guard let newURL,
                      store.autoTriggerITMSPrompt,
                      !hasAutoTriggeredITMS else { return }
                hasAutoTriggeredITMS = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    openURL(newURL)
                }
            }
            .onDisappear {
                otaServer.stop()
            }
        }
    }

    private var headerCard: some View {
        VStack(spacing: 12) {
            if let item = activeItem {
                AsyncAppIconView(
                    urlString: nil,
                    localURL: store.iconURL(for: item),
                    fallbackName: item.displayName,
                    size: 72,
                    cornerRadius: 18
                )
                Text(item.displayName)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.center)
                Text("\(item.bundleIdentifier) · v\(item.version) · \(item.formattedSize)")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(palette.accent.opacity(0.14))
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
                .frame(width: 72, height: 72)

                Text(L10n.t("Đang tiếp nhận tệp...", "Receiving Shared App...", lang: store.language))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(palette.primaryText)
            }

            phaseProgressView
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .tAppBorderlessCard(palette: palette)
    }

    @ViewBuilder
    private var phaseProgressView: some View {
        switch phase {
        case .preparing(let msg):
            VStack(spacing: 8) {
                ProgressView()
                    .tint(palette.accent)
                Text(msg)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
        case .readyToSign:
            Text(L10n.t("Sẵn sàng ký & cài đặt trực tiếp bằng 1 chạm.", "Ready for 1-tap signing and installation.", lang: store.language))
                .font(.system(size: 13.5))
                .foregroundStyle(palette.secondaryText)
        case .importedOnly:
            Text(L10n.t("Đã lưu IPA vào Thư viện. Chạm bên dưới nếu muốn Ký & Cài luôn.", "Saved IPA to Library. Tap below to Sign & Install now.", lang: store.language))
                .font(.system(size: 13.5))
                .foregroundStyle(palette.success)
                .multilineTextAlignment(.center)
        case .signing:
            VStack(spacing: 8) {
                ProgressView(value: max(0.08, signer.progress))
                    .tint(palette.accent)
                Text(signer.statusText.isEmpty ? L10n.t("Đang ký Zsign...", "Signing with Zsign...", lang: store.language) : signer.statusText)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
            }
        case .installing:
            VStack(spacing: 8) {
                switch otaServer.state {
                case .idle, .starting:
                    ProgressView().tint(palette.accent)
                    Text(L10n.t("Đang bật máy chủ TLS OTA...", "Starting local HTTPS OTA server...", lang: store.language))
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryText)
                case .servingManifest:
                    Text(L10n.t("Đã bật hộp thoại cài đặt iOS. Nếu chưa thấy bật lên, chạm nút bên dưới.", "Triggered iOS install dialog. Tap below if it didn't appear.", lang: store.language))
                        .font(.system(size: 13))
                        .foregroundStyle(palette.accent)
                        .multilineTextAlignment(.center)
                case .streamingIPA(let progress, let sent, let total):
                    ProgressView(value: progress)
                        .tint(palette.accent)
                    Text("\(Int(progress * 100))% · \(ByteCountFormatter.string(fromByteCount: sent, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(palette.accent)
                case .installingPrompted:
                    Label(L10n.t("Đã đẩy xong IPA sang iOS! Kiểm tra màn hình chính.", "IPA pushed to iOS! Check your Home Screen.", lang: store.language), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.success)
                case .failed(let msg):
                    Text(msg)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.danger)
                }
            }
        case .failed(let msg):
            Text(msg)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.danger)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private func certificateSelectorCard(for item: LocalIPAItem) -> some View {
        TAppIOSGroupedSection(
            title: L10n.t("Chứng chỉ ký", "Signing Certificate", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                Toggle(isOn: $useAdHoc) {
                    TAppIOSSettingsRow(
                        icon: "signature",
                        iconColor: palette.accent,
                        title: L10n.t("Ký Ad-Hoc (TrollStore / Jailbreak)", "Ad-Hoc Sign (TrollStore)", lang: store.language),
                        palette: palette,
                        showDivider: !useAdHoc && !store.certificates.isEmpty
                    ) { EmptyView() }
                }
                .tint(palette.accent)
                .padding(.trailing, 14)

                if !useAdHoc && !store.certificates.isEmpty {
                    Picker(L10n.t("Chứng chỉ", "Certificate", lang: store.language), selection: $selectedCertID) {
                        ForEach(store.certificates) { cert in
                            Text("\(cert.name) (\(cert.profileType))").tag(Optional(cert.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                } else if !useAdHoc && store.certificates.isEmpty {
                    Text(L10n.t("Chưa có chứng chỉ .p12 — sẽ tự ký Ad-Hoc.", "No .p12 imported — falling back to Ad-Hoc.", lang: store.language))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.warning)
                        .padding(14)
                }
            }
        }
        .disabled({
            if case .signing = phase { return true }
            return false
        }())
    }

    @ViewBuilder
    private var actionAndStatusSection: some View {
        switch phase {
        case .readyToSign(let item), .importedOnly(let item):
            VStack(spacing: 10) {
                Button {
                    Task { await signAndInstall(item) }
                } label: {
                    Label(L10n.t("Ký & Cài luôn", "Sign & Install Now", lang: store.language), systemImage: "bolt.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(palette.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)

                if let onOpenStudio {
                    Button {
                        dismiss()
                        onOpenStudio(item)
                    } label: {
                        Label(L10n.t("Tuỳ chỉnh sâu trước khi ký (Studio)", "Customize in Signing Studio", lang: store.language), systemImage: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(palette.editPillBg)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        case .installing:
            if let itmsURL = otaServer.itmsURL {
                Button {
                    openURL(itmsURL)
                } label: {
                    Label(L10n.t("Gửi lại lệnh cài đặt iOS", "Trigger iOS Install Prompt Again", lang: store.language), systemImage: "arrow.down.app.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(palette.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        case .failed:
            if let activeItem {
                Button {
                    Task { await signAndInstall(activeItem) }
                } label: {
                    Label(L10n.t("Thử ký & cài lại", "Retry Sign & Install", lang: store.language), systemImage: "arrow.clockwise")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(palette.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        default:
            EmptyView()
        }
    }

    private func lanQRCard(url: URL, qr: UIImage) -> some View {
        VStack(spacing: 10) {
            Text(L10n.t("Cài sang iPhone / iPad khác qua Wi-Fi", "Install on Another Device (QR)", lang: store.language))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.primaryText)

            Image(uiImage: qr)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 170, height: 170)
                .padding(10)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            Text(url.absoluteString)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .tAppBorderlessCard(palette: palette)
    }

    // MARK: - Pipeline Execution

    private func startPipeline() async {
        switch payload.source {
        case .localIPA(let item, let autoStart):
            if item.isSigned {
                signedOutputItem = item
                startOTA(for: item)
            } else if autoStart {
                await signAndInstall(item)
            } else {
                phase = .readyToSign(item)
            }

        case .shareTransfer(let port, let token, let mode, _):
            await receiveShareExtensionFiles(port: port, token: token, mode: mode)

        case .remoteIPAURL(let url, let autoInstall):
            await downloadRemoteIPA(url: url, autoInstall: autoInstall)
        }
    }

    private func receiveShareExtensionFiles(port: UInt16, token: String, mode: IncomingShareMode) async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        phase = .preparing(L10n.t("Đang kết nối cầu chia sẻ cục bộ...", "Connecting to Share Extension...", lang: store.language))

        do {
            guard let manifestURL = URL(string: "http://127.0.0.1:\(port)/manifest?token=\(token)") else {
                phase = .failed("URL nội bộ không hợp lệ.")
                return
            }
            let (manifestData, _) = try await session.data(from: manifestURL)
            let descriptors = try JSONDecoder().decode([ShareTransferFileDescriptor].self, from: manifestData)
            guard !descriptors.isEmpty else {
                phase = .failed(L10n.t("Không có tệp nào trong phiên chia sẻ.", "No shared files found.", lang: store.language))
                return
            }

            var receivedURLs: [URL] = []
            for item in descriptors {
                phase = .preparing(L10n.t("Đang nhận \(item.name)...", "Receiving \(item.name)...", lang: store.language))
                guard let fileEndpoint = URL(string: "http://127.0.0.1:\(port)/file/\(item.index)?token=\(token)") else { continue }
                let (tempDownloaded, _) = try await session.download(from: fileEndpoint)
                let cleanName = item.name.isEmpty ? "shared-\(item.index).bin" : item.name
                let dest = store.tempDir.appendingPathComponent("share-\(UUID().uuidString.prefix(6))-\(cleanName)")
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tempDownloaded, to: dest)
                receivedURLs.append(dest)
            }

            if let doneURL = URL(string: "http://127.0.0.1:\(port)/done?token=\(token)") {
                _ = try? await session.data(from: doneURL)
            }

            await routeReceivedFiles(receivedURLs, mode: mode)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func routeReceivedFiles(_ files: [URL], mode: IncomingShareMode) async {
        if let ipaFile = files.first(where: { ["ipa", "tipa"].contains($0.pathExtension.lowercased()) }) {
            do {
                phase = .preparing(L10n.t("Đang nhập IPA vào Thư viện...", "Importing IPA into Library...", lang: store.language))
                let imported = try ArchiveAndDebTool.importIPA(from: ipaFile, into: store)
                for f in files { try? FileManager.default.removeItem(at: f) }

                switch mode {
                case .install:
                    await signAndInstall(imported)
                case .studio:
                    dismiss()
                    onOpenStudio?(imported)
                case .import:
                    phase = .importedOnly(imported)
                }
            } catch {
                phase = .failed(error.localizedDescription)
            }
            return
        }

        // Certificate packs (.zip/.ksign/.esigncert), .p12 + .mobileprovision, or tweaks (.deb/.dylib)
        if let archive = files.first(where: { ["zip", "ksign", "esigncert"].contains($0.pathExtension.lowercased()) }) {
            do {
                let cert = try MobileProvisionParser.importCertificatePack(from: archive, into: store)
                for f in files { try? FileManager.default.removeItem(at: f) }
                dismiss()
                onNonIPACompleted?(3, L10n.t("Đã nhập gói chứng chỉ \(cert.name) (\(cert.profileType)).", "Imported cert pack \(cert.name).", lang: store.language))
            } catch CertImportError.passwordRequiredForPack(let p12, let prov) {
                for f in files { try? FileManager.default.removeItem(at: f) }
                dismiss()
                onNeedCertPassword?(p12, prov, L10n.t("Đã giải nén .p12 và .mobileprovision. Nhập mật khẩu P12 để hoàn tất.", "Extracted .p12 and .mobileprovision. Enter P12 password.", lang: store.language))
            } catch {
                phase = .failed(error.localizedDescription)
            }
            return
        }

        let p12 = files.first(where: { ["p12", "pfx"].contains($0.pathExtension.lowercased()) })
        let prov = files.first(where: { $0.pathExtension.lowercased() == "mobileprovision" })
        if let p12, let prov {
            do {
                let cert = try MobileProvisionParser.importCertificate(p12URL: p12, provisionURL: prov, password: "", into: store)
                try? FileManager.default.removeItem(at: p12)
                try? FileManager.default.removeItem(at: prov)
                dismiss()
                onNonIPACompleted?(3, L10n.t("Đã nhập chứng chỉ \(cert.name).", "Imported certificate \(cert.name).", lang: store.language))
            } catch {
                dismiss()
                onNeedCertPassword?(p12, prov, L10n.t("Nhập mật khẩu để mở khóa file .p12.", "Enter password to unlock .p12 certificate.", lang: store.language))
            }
            return
        } else if let p12 {
            dismiss()
            onNeedCertPassword?(p12, p12, L10n.t("Đã nhận \(p12.lastPathComponent). Chọn thêm file .mobileprovision.", "Received \(p12.lastPathComponent). Select matching .mobileprovision.", lang: store.language))
            return
        } else if let prov {
            let dest = store.extractedDir.appendingPathComponent(prov.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: prov, to: dest)
            dismiss()
            onNonIPACompleted?(3, L10n.t("Đã lưu \(prov.lastPathComponent). Chạm + ở tab Chứng chỉ để ghép cặp .p12.", "Saved \(prov.lastPathComponent). Open Certificates to pair with .p12.", lang: store.language))
            return
        }

        let tweaks = files.filter { ["deb", "dylib"].contains($0.pathExtension.lowercased()) }
        if !tweaks.isEmpty {
            for url in tweaks {
                let dest = store.tweaksDir.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.moveItem(at: url, to: dest)
                let size = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                let kind: TweakKind = url.pathExtension.lowercased() == "deb" ? .deb : .dylib
                store.tweaks.insert(TweakItem(name: url.lastPathComponent, fileName: url.lastPathComponent, kind: kind, fileSize: size), at: 0)
            }
            store.saveTweaks()
            dismiss()
            onNonIPACompleted?(4, L10n.t("Đã thêm \(tweaks.count) tweak vào Kho Tweak.", "Added \(tweaks.count) tweak(s) to Vault.", lang: store.language))
            return
        }

        phase = .failed(L10n.t("Không tìm thấy file IPA / chứng chỉ hỗ trợ.", "No supported IPA or certificate files found.", lang: store.language))
    }

    private func downloadRemoteIPA(url: URL, autoInstall: Bool) async {
        phase = .preparing(L10n.t("Đang tải IPA từ \(url.host ?? "URL")...", "Downloading IPA from \(url.host ?? "URL")...", lang: store.language))
        do {
            let (downloaded, _) = try await URLSession.shared.download(from: url)
            let fileName = url.lastPathComponent.isEmpty ? "remote-app.ipa" : url.lastPathComponent
            let dest = store.tempDir.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(fileName)")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: downloaded, to: dest)
            defer { try? FileManager.default.removeItem(at: dest) }

            let imported = try ArchiveAndDebTool.importIPA(from: dest, into: store)
            if autoInstall {
                await signAndInstall(imported)
            } else {
                phase = .readyToSign(imported)
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func signAndInstall(_ item: LocalIPAItem) async {
        phase = .signing(item)
        var options = SigningOptions.fromDefaults(store.signingDefaults)
        let cert = chosenCertificate
        options.adHocSign = (cert == nil)

        do {
            let signedItem = try await signer.signIPA(item: item, certificate: cert, options: options, store: store)
            signedOutputItem = signedItem
            startOTA(for: signedItem)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func startOTA(for signedItem: LocalIPAItem) {
        hasAutoTriggeredITMS = false
        phase = .installing(signedItem)
        do {
            try otaServer.start(for: signedItem, store: store)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func makeQRCode(from string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
