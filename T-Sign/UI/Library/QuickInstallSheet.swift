// language: Swift, file: QuickInstallSheet.swift, target: iOS 17+ / Swift 5.9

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
    var onNeedCertPassword: ((URL, URL?, String?) -> Void)?

    @State private var phase: QuickInstallPhase = .preparing("Đang chuẩn bị...")
    @State private var selectedCertID: UUID?
    @State private var useAdHoc: Bool = false
    @State private var selectedServerMode: OTAServerMode = .semiLocal
    @State private var hasHydratedMode: Bool = false
    @State private var hasStartedPipeline: Bool = false
    @State private var hasAutoTriggeredITMS: Bool = false
    @State private var signedOutputItem: LocalIPAItem?
    @State private var safariInstallURL: URL?
    @State private var shareIPAURL: URL?
    @State private var showTraceLog: Bool = false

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

                        if let item = activeItem, !isInstallingPhase {
                            certificateSelectorCard(for: item)
                        }

                        if isInstallingPhase {
                            otaServerModeCard
                        }

                        actionAndStatusSection

                        if case .installing = phase, !otaServer.requestEvents.isEmpty {
                            traceLogCard
                        }

                        if case .installing = phase,
                           let lanURL = otaServer.lanInstallURL,
                           let qr = QRCodeGenerator.shared.image(for: lanURL.absoluteString) {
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
                        otaServer.stopIfNotStreaming()
                        dismiss()
                    }
                }
            }
            .task {
                guard !hasStartedPipeline else { return }
                hasStartedPipeline = true
                selectedCertID = store.selectedCertificateID ?? store.certificates.first?.id
                useAdHoc = (selectedCertID == nil)
                selectedServerMode = store.signingDefaults.otaServerMode
                hasHydratedMode = true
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
            .onChange(of: otaServer.state) { _, newState in
                if case .streamingIPA = newState {
                    safariInstallURL = nil
                }
            }
            .onDisappear {
                otaServer.stopIfNotStreaming()
            }
            .sheet(item: Binding(
                get: { safariInstallURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { safariInstallURL = nil } }
            )) { wrapper in
                SafariSheetView(url: wrapper.url).ignoresSafeArea()
            }
            .sheet(item: Binding(
                get: { shareIPAURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { shareIPAURL = nil } }
            )) { wrapper in
                ActivityShareSheet(items: [wrapper.url])
            }
        }
    }

    private var isInstallingPhase: Bool {
        if case .installing = phase { return true }
        return false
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
                    Text(L10n.t("Đang bật máy chủ OTA...", "Starting local OTA server...", lang: store.language))
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryText)
                case .servingManifest:
                    Text(L10n.t("Đã bật hộp thoại cài đặt iOS. Nếu chưa hiện lên, chạm 'Mở qua Safari nội bộ' bên dưới.", "Triggered iOS install dialog. Tap 'Install via In-App Safari' if it didn't appear.", lang: store.language))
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

                if let warning = otaServer.tlsWarningMessage {
                    Text(warning)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.warning)
                        .multilineTextAlignment(.center)
                        .padding(.top, 2)
                }
            }
        case .failed(let msg):
            Text(msg)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.danger)
                .multilineTextAlignment(.center)
        }
    }

    private var otaServerModeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $selectedServerMode) {
                ForEach(OTAServerMode.allCases, id: \.rawValue) { mode in
                    Text(mode.shortLabel(store.language)).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: selectedServerMode) { _, nextMode in
                guard hasHydratedMode else { return }
                store.signingDefaults.otaServerMode = nextMode
                if let item = signedOutputItem {
                    startOTA(for: item, mode: nextMode)
                }
            }

            Text(selectedServerMode == .semiLocal
                 ? L10n.t("Semi-Local HTTP truyền IPA trực tiếp qua 127.0.0.1 — ổn định nhất trên iOS 17/18/26, không lo hết hạn SSL.", "Semi-Local HTTP streams IPA locally via 127.0.0.1 — most reliable on iOS 17/18/26 with no SSL expiry.", lang: store.language)
                 : L10n.t("Local HTTPS dùng chứng chỉ TLS nội bộ để phát cả manifest.plist và IPA trên máy.", "Local HTTPS uses an internal TLS cert for both manifest.plist and IPA locally.", lang: store.language))
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)
        }
        .padding(14)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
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
        case .installing(let signedItem):
            VStack(spacing: 10) {
                if let itmsURL = otaServer.itmsURL {
                    Button {
                        openURL(itmsURL)
                    } label: {
                        Label(L10n.t("Cài đặt lên thiết bị này", "Install on This Device", lang: store.language), systemImage: "arrow.down.app.fill")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(palette.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 10) {
                    if let installPage = otaServer.installPageURL {
                        Button {
                            safariInstallURL = installPage
                        } label: {
                            Label(L10n.t("Safari nội bộ", "In-App Safari", lang: store.language), systemImage: "safari.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(palette.editPillBg)
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        shareIPAURL = store.ipaURL(for: signedItem)
                    } label: {
                        Label(L10n.t("Xuất IPA", "Export IPA", lang: store.language), systemImage: "square.and.arrow.up")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 13)
                    }
                    .buttonStyle(.plain)
                }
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

    private var traceLogCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    showTraceLog.toggle()
                }
            } label: {
                HStack {
                    Label(L10n.t("Nhật ký truyền OTA (\(otaServer.requestEvents.count))", "Live OTA Trace (\(otaServer.requestEvents.count))", lang: store.language), systemImage: "waveform.path.ecg")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    TAppIOSChevronCircle(palette: palette, rotated: showTraceLog, size: 20)
                }
            }
            .buttonStyle(.plain)

            if showTraceLog {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(otaServer.requestEvents, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(14)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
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
                startOTA(for: item, mode: selectedServerMode)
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
                let imported = try await ArchiveAndDebTool.importIPAAsync(from: ipaFile, into: store)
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

        if let archive = files.first(where: { ["zip", "ksign", "esigncert"].contains($0.pathExtension.lowercased()) }) {
            do {
                phase = .preparing(L10n.t("Đang giải nén & xác thực gói chứng chỉ...", "Extracting & verifying certificate pack...", lang: store.language))
                let cert = try await MobileProvisionParser.importCertificatePackAsync(from: archive, into: store)
                for f in files { try? FileManager.default.removeItem(at: f) }
                dismiss()
                onNonIPACompleted?(3, L10n.t("Đã nhập gói chứng chỉ \(cert.name) (\(cert.profileType)).", "Imported cert pack \(cert.name).", lang: store.language))
            } catch CertImportError.passwordRequiredForPack(let p12, let prov) {
                for f in files { try? FileManager.default.removeItem(at: f) }
                dismiss()
                onNeedCertPassword?(p12, prov, L10n.t("Đã giải nén .p12 và .mobileprovision. Nhập mật khẩu P12 để hoàn tất.", "Extracted .p12 and .mobileprovision. Enter P12 password.", lang: store.language))
            } catch {
                for f in files { try? FileManager.default.removeItem(at: f) }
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
            onNeedCertPassword?(p12, nil, L10n.t("Đã nhận \(p12.lastPathComponent). Chọn thêm file .mobileprovision.", "Received \(p12.lastPathComponent). Select matching .mobileprovision.", lang: store.language))
            return
        } else if let prov {
            let dest = store.extractedDir.appendingPathComponent(prov.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: prov, to: dest)
            dismiss()
            onNonIPACompleted?(3, L10n.t("Đã lưu \(prov.lastPathComponent). Chạm + ở tab Chứng chỉ để ghép cặp .p12.", "Saved \(prov.lastPathComponent). Open Certificates to pair with .p12.", lang: store.language))
            return
        }

        let tweaks = files.filter { ["deb", "dylib", "bundle"].contains($0.pathExtension.lowercased()) }
        if !tweaks.isEmpty {
            for url in tweaks {
                let dest = store.tweaksDir.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.moveItem(at: url, to: dest)
                let size = store.directoryOrFileSize(dest)
                let ext = url.pathExtension.lowercased()
                let kind: TweakKind = ext == "deb" ? .deb : (ext == "bundle" ? .bundle : .dylib)
                store.upsertTweak(name: url.lastPathComponent, fileName: url.lastPathComponent, kind: kind, fileSize: size)
            }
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

            let imported = try await ArchiveAndDebTool.importIPAAsync(from: dest, into: store)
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
        options.signingMode = (cert == nil) ? .adHoc : .certificate

        do {
            let signedItem = try await signer.signIPA(item: item, certificate: cert, options: options, store: store)
            signedOutputItem = signedItem
            startOTA(for: signedItem, mode: selectedServerMode)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func startOTA(for signedItem: LocalIPAItem, mode: OTAServerMode) {
        hasAutoTriggeredITMS = false
        phase = .installing(signedItem)
        do {
            try otaServer.start(for: signedItem, mode: mode, store: store)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}
