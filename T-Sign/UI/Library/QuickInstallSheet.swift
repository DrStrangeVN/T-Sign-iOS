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
    public let originalFileName: String?
    public let importedOnTheFly: Bool

    public init(
        source: QuickInstallSource,
        originalFileName: String? = nil,
        importedOnTheFly: Bool = false
    ) {
        self.source = source
        self.originalFileName = originalFileName
        self.importedOnTheFly = importedOnTheFly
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
    @State private var importedBySheetItem: LocalIPAItem?
    @State private var displayFileName: String?
    @State private var editableName: String = ""
    @State private var editableBundleID: String = ""
    @State private var safariInstallURL: URL?
    @State private var shareIPAURL: URL?
    @State private var showTraceLog: Bool = false

    private var activeItem: LocalIPAItem? {
        switch phase {
        case .readyToSign(let item), .importedOnly(let item), .signing(let item), .installing(let item):
            return item
        default:
            return signedOutputItem ?? importedBySheetItem
        }
    }

    private var chosenCertificate: CertificateRecord? {
        guard !useAdHoc else { return nil }
        if let id = selectedCertID {
            return store.certificates.first(where: { $0.id == id })
        }
        return store.activeCertificate
    }

    private var isConfirmationPhase: Bool {
        switch phase {
        case .readyToSign, .importedOnly:
            return true
        default:
            return false
        }
    }

    private var isInstallingPhase: Bool {
        if case .installing = phase { return true }
        return false
    }

    var body: some View {
        ZStack {
            palette.canvas.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    topModalHeader

                    heroAppSection

                    if let item = activeItem, isConfirmationPhase {
                        metadataCard(for: item)
                        editBeforeInstallCard(for: item)
                        compactCertificateCard(for: item)
                    } else if isInstallingPhase {
                        otaServerModeCard
                    }

                    actionSection

                    if case .installing = phase, !otaServer.requestEvents.isEmpty {
                        traceLogCard
                    }

                    if case .installing = phase,
                       let lanURL = otaServer.lanInstallURL,
                       let qr = QRCodeGenerator.shared.image(for: lanURL.absoluteString) {
                        lanQRCard(url: lanURL, qr: qr)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 26)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task {
            guard !hasStartedPipeline else { return }
            hasStartedPipeline = true
            displayFileName = payload.originalFileName
            selectedCertID = store.selectedCertificateID ?? store.certificates.first?.id
            useAdHoc = (selectedCertID == nil)
            selectedServerMode = store.signingDefaults.otaServerMode
            hasHydratedMode = true
            await startPipeline()
        }
        .onChange(of: selectedCertID) { _, _ in
            syncBundleIDWithSelectedCert()
        }
        .onChange(of: useAdHoc) { _, _ in
            syncBundleIDWithSelectedCert()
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

    // MARK: - Top Modal Header (LCSign-Inspired Borderless Header)

    private var topModalHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.accent)
                    Text(L10n.t("Cài đặt nhanh", "Quick Install", lang: store.language))
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                }
                Text(headerSubtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
            }

            Spacer()

            Button {
                otaServer.stopIfNotStreaming()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 32, height: 32)
                    .background(palette.cardSecondary)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("Đóng", "Close", lang: store.language))
        }
    }

    private var headerSubtitle: String {
        switch phase {
        case .preparing:
            return L10n.t("Đang chuẩn bị gói IPA", "Preparing IPA package", lang: store.language)
        case .readyToSign, .importedOnly:
            return L10n.t("Xác nhận trước khi cài", "Install confirmation", lang: store.language)
        case .signing:
            return L10n.t("Đang ký bằng Zsign", "Signing with Zsign", lang: store.language)
        case .installing:
            return L10n.t("Máy chủ OTA đang phát gói cài đặt", "Local OTA installer active", lang: store.language)
        case .failed:
            return L10n.t("Không thể hoàn tất", "Installation failed", lang: store.language)
        }
    }

    // MARK: - Hero App Section

    @ViewBuilder
    private var heroAppSection: some View {
        if let item = activeItem {
            VStack(spacing: 12) {
                HStack(alignment: .center, spacing: 14) {
                    ZStack(alignment: .bottomTrailing) {
                        AsyncAppIconView(
                            urlString: nil,
                            localURL: store.iconURL(for: item),
                            fallbackName: item.displayName,
                            size: 66,
                            cornerRadius: 16
                        )

                        Circle()
                            .fill(item.isSigned ? palette.success : palette.accent)
                            .frame(width: 22, height: 22)
                            .overlay(
                                Image(systemName: item.isSigned ? "checkmark" : "pencil")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                            .offset(x: 3, y: 3)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(editableName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? item.displayName : editableName)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)

                        Text(editableBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? item.bundleIdentifier : editableBundleID)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        HStack(spacing: 6) {
                            Text(item.isSigned
                                 ? L10n.t("Đã ký", "Signed", lang: store.language)
                                 : L10n.t("Chưa ký", "Unsigned", lang: store.language))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(item.isSigned ? palette.success : palette.warning)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background((item.isSigned ? palette.success : palette.warning).opacity(0.14))
                                .clipShape(Capsule())

                            Text("v\(item.version)")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(palette.accent.opacity(0.13))
                                .clipShape(Capsule())

                            if item.pluginCount > 0 && chosenCertificate?.explicitBundleID != nil {
                                Text(L10n.t("Tự lọc \(item.pluginCount) PlugIns", "Auto-strips \(item.pluginCount) PlugIns", lang: store.language))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(palette.cardSecondary)
                                    .clipShape(Capsule())
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }

                if !isConfirmationPhase {
                    phaseProgressView
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .tAppBorderlessCard(palette: palette, cornerRadius: 20)
        } else {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(palette.accent.opacity(0.14))
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
                .frame(width: 66, height: 66)

                Text(L10n.t("Đang tiếp nhận gói ứng dụng...", "Receiving App Package...", lang: store.language))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(palette.primaryText)

                phaseProgressView
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .tAppBorderlessCard(palette: palette, cornerRadius: 20)
        }
    }

    // MARK: - Metadata Card

    private func metadataCard(for item: LocalIPAItem) -> some View {
        let shownFileName = (displayFileName?.isEmpty == false) ? displayFileName! : item.ipaFileName
        return VStack(spacing: 10) {
            metadataRow(icon: "app.badge", label: "Bundle ID", value: item.bundleIdentifier, monospaced: true)
            metadataRow(icon: "number", label: L10n.t("Phiên bản", "Version", lang: store.language), value: item.version, monospaced: true)
            metadataRow(icon: "internaldrive", label: L10n.t("Dung lượng", "Size", lang: store.language), value: item.formattedSize, monospaced: true)
            metadataRow(icon: "doc.zipper", label: L10n.t("Tên tệp", "File name", lang: store.language), value: shownFileName, monospaced: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .tAppBorderlessCard(palette: palette, cornerRadius: 18)
    }

    private func metadataRow(icon: String, label: String, value: String, monospaced: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 20)

            Text(label)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.secondaryText)

            Spacer(minLength: 8)

            Text(value)
                .font(monospaced ? .system(size: 13, weight: .medium, design: .monospaced) : .system(size: 13.5, weight: .medium))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    // MARK: - Inline Edit Before Installing Card (LCSign-Grade)

    private func editBeforeInstallCard(for item: LocalIPAItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text(L10n.t("Chỉnh sửa trước khi cài", "Edit before installing", lang: store.language))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            HStack(spacing: 10) {
                Image(systemName: "textformat")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 20)
                Text(L10n.t("Tên", "Name", lang: store.language))
                    .font(.system(size: 14))
                    .foregroundStyle(palette.secondaryText)
                TextField(item.displayName, text: $editableName)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
                .padding(.leading, 46)

            HStack(spacing: 10) {
                Image(systemName: "app.dashed")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 20)
                Text("Bundle ID")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.secondaryText)
                TextField(item.bundleIdentifier, text: $editableBundleID)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if let cert = chosenCertificate, let explicitID = cert.explicitBundleID {
                let isMatched = editableBundleID.trimmingCharacters(in: .whitespacesAndNewlines) == explicitID
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)

                Button {
                    TSignHaptics.selection()
                    editableBundleID = explicitID
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isMatched ? "checkmark.seal.fill" : "person.text.rectangle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.success)

                        Text(L10n.t("Dùng Bundle ID chứng chỉ: \(explicitID)", "Use certificate Bundle ID: \(explicitID)", lang: store.language))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.success)
                            .lineLimit(2)
                            .minimumScaleFactor(0.84)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(palette.success.opacity(0.09))
                }
                .buttonStyle(.plain)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .tAppBorderlessCard(palette: palette, cornerRadius: 18)
    }

    // MARK: - Compact Certificate Picker Card

    private func compactCertificateCard(for item: LocalIPAItem) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: useAdHoc ? "signature" : "checkmark.shield.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(useAdHoc ? palette.warning : palette.accent)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("Chứng chỉ ký", "Signing Certificate", lang: store.language))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)

                    if useAdHoc || store.certificates.isEmpty {
                        Text(L10n.t("Ad-Hoc (TrollStore / Jailbreak)", "Ad-Hoc (TrollStore / Jailbreak)", lang: store.language))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                    } else if let cert = chosenCertificate {
                        HStack(spacing: 6) {
                            Text(cert.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            Text(cert.explicitBundleID != nil ? "Explicit" : "Wildcard")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(cert.explicitBundleID != nil ? palette.success : palette.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background((cert.explicitBundleID != nil ? palette.success : palette.accent).opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }
                }

                Spacer(minLength: 6)

                Menu {
                    ForEach(store.certificates) { cert in
                        Button {
                            TSignHaptics.selection()
                            useAdHoc = false
                            selectedCertID = cert.id
                        } label: {
                            let tag = cert.explicitBundleID != nil ? "Explicit" : "Wildcard"
                            Label("\(cert.name) (\(tag))", systemImage: (!useAdHoc && selectedCertID == cert.id) ? "checkmark" : "shield")
                        }
                    }
                    Divider()
                    Button {
                        TSignHaptics.selection()
                        useAdHoc = true
                    } label: {
                        Label(L10n.t("Ký Ad-Hoc (TrollStore)", "Ad-Hoc Sign (TrollStore)", lang: store.language), systemImage: useAdHoc ? "checkmark" : "signature")
                    }
                } label: {
                    Text(L10n.t("Đổi", "Change", lang: store.language))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.editPillBg)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .tAppBorderlessCard(palette: palette, cornerRadius: 18)
    }

    // MARK: - Phase Progress View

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
                    Text(L10n.t("Đã bật hộp thoại cài đặt iOS. Chạm 'Cài đặt' trên pop-up hệ thống và chờ iOS tải IPA.", "Triggered iOS install dialog. Tap 'Install' on the system alert to download.", lang: store.language))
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
        default:
            EmptyView()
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
        .tAppBorderlessCard(palette: palette, cornerRadius: 18)
    }

    // MARK: - Action Buttons Section (LCSign Layout)

    @ViewBuilder
    private var actionSection: some View {
        switch phase {
        case .readyToSign(let item), .importedOnly(let item):
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        handleCancelConfirmation()
                    } label: {
                        Text(L10n.t("Huỷ", "Cancel", lang: store.language))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                    }
                    .buttonStyle(.plain)

                    Button {
                        TSignHaptics.success()
                        importedBySheetItem = nil // Keep in Library
                        dismiss()
                    } label: {
                        Text(L10n.t("Lưu vào Thư viện", "Import to Library", lang: store.language))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(palette.editPillBg)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    TSignHaptics.medium()
                    Task { await signAndInstall(item) }
                } label: {
                    Label(L10n.t("Ký & Cài đặt", "Sign & Install", lang: store.language), systemImage: "hammer.fill")
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(palette.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)

                HStack(spacing: 10) {
                    Button {
                        TSignHaptics.light()
                        importedBySheetItem = nil
                        signedOutputItem = item
                        startOTA(for: item, mode: selectedServerMode)
                    } label: {
                        Label(L10n.t("Cài trực tiếp", "Install directly", lang: store.language), systemImage: "arrow.down.app")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12.5)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                    }
                    .buttonStyle(.plain)

                    if let onOpenStudio {
                        Button {
                            TSignHaptics.light()
                            importedBySheetItem = nil
                            dismiss()
                            onOpenStudio(item)
                        } label: {
                            Label(L10n.t("Phòng ký Studio", "Signing Studio", lang: store.language), systemImage: "slider.horizontal.3")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12.5)
                                .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

        case .installing(let signedItem):
            VStack(spacing: 10) {
                if let itmsURL = otaServer.itmsURL {
                    Button {
                        TSignHaptics.medium()
                        openURL(itmsURL)
                    } label: {
                        Label(L10n.t("Cài đặt lên thiết bị này", "Install on This Device", lang: store.language), systemImage: "arrow.down.app.fill")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(palette.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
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
                                .padding(.vertical, 12.5)
                                .background(palette.editPillBg)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                            .padding(.vertical, 12.5)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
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
        .tAppBorderlessCard(palette: palette, cornerRadius: 18)
    }

    // MARK: - Helpers

    private func hydrateEditableFields(from item: LocalIPAItem) {
        editableName = store.signingDefaults.displayNameReplacements[item.bundleIdentifier] ?? item.displayName
        if let explicitID = chosenCertificate?.explicitBundleID {
            editableBundleID = explicitID
        } else {
            editableBundleID = store.signingDefaults.bundleIDReplacements[item.bundleIdentifier] ?? item.bundleIdentifier
        }
    }

    private func syncBundleIDWithSelectedCert() {
        guard let item = activeItem else { return }
        if let explicitID = chosenCertificate?.explicitBundleID {
            editableBundleID = explicitID
        } else if editableBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editableBundleID = item.bundleIdentifier
        }
    }

    private func handleCancelConfirmation() {
        if let tempItem = importedBySheetItem, !tempItem.isSigned {
            store.deleteIPA(tempItem)
            importedBySheetItem = nil
        }
        otaServer.stopIfNotStreaming()
        dismiss()
    }

    // MARK: - Pipeline Execution

    private func startPipeline() async {
        switch payload.source {
        case .localIPA(let item, let autoStart):
            if payload.importedOnTheFly {
                importedBySheetItem = item
            }
            hydrateEditableFields(from: item)
            if item.isSigned && autoStart {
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
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        phase = .preparing(L10n.t("Đang kết nối cầu chia sẻ cục bộ...", "Connecting to Share Extension...", lang: store.language))

        do {
            guard let manifestURL = URL(string: "http://127.0.0.1:\(port)/manifest?token=\(token)") else {
                phase = .failed("URL nội bộ không hợp lệ.")
                return
            }

            // Retry with short backoff in case T-Sign cold-launched before the loopback socket finished binding.
            var manifestData: Data?
            var lastError: Error?
            for attempt in 0..<8 {
                do {
                    let (data, response) = try await session.data(from: manifestURL)
                    if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                        manifestData = data
                        break
                    }
                } catch {
                    lastError = error
                }
                if attempt < 7 {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }

            guard let manifestData else {
                throw lastError ?? NSError(domain: "TSignShare", code: -1, userInfo: [NSLocalizedDescriptionKey: L10n.t("Không nhận được phản hồi từ Share Extension. Hãy thử chia sẻ lại.", "Share Extension connection timed out. Please share again.", lang: store.language)])
            }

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
                if displayFileName == nil && ["ipa", "tipa"].contains((cleanName as NSString).pathExtension.lowercased()) {
                    displayFileName = cleanName
                }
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
                phase = .preparing(L10n.t("Đang đọc thông tin ứng dụng...", "Inspecting IPA package...", lang: store.language))
                let imported = try await ArchiveAndDebTool.importIPAAsync(from: ipaFile, into: store)
                for f in files { try? FileManager.default.removeItem(at: f) }
                importedBySheetItem = imported
                hydrateEditableFields(from: imported)

                switch mode {
                case .confirm:
                    phase = .readyToSign(imported)
                case .install:
                    await signAndInstall(imported)
                case .studio:
                    importedBySheetItem = nil
                    dismiss()
                    onOpenStudio?(imported)
                case .import:
                    importedBySheetItem = nil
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
            displayFileName = fileName
            let dest = store.tempDir.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(fileName)")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: downloaded, to: dest)
            defer { try? FileManager.default.removeItem(at: dest) }

            let imported = try await ArchiveAndDebTool.importIPAAsync(from: dest, into: store)
            importedBySheetItem = imported
            hydrateEditableFields(from: imported)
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
        importedBySheetItem = nil
        phase = .signing(item)
        var options = SigningOptions.fromDefaults(store.signingDefaults)
        let cert = chosenCertificate
        options.adHocSign = (cert == nil)
        options.signingMode = (cert == nil) ? .adHoc : .certificate

        let trimmedName = editableName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            options.displayName = trimmedName
        }
        let trimmedBundleID = editableBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBundleID.isEmpty {
            options.bundleIdentifier = trimmedBundleID
        }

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
