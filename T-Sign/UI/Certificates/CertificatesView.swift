// language: Swift, file: CertificatesView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI
import UniformTypeIdentifiers

struct CertificatesView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var signer: TSignEngine
    @Environment(\.tAppIOSPalette) var palette

    struct ImportSheetPayload: Identifiable {
        let id = UUID()
        var preselectedP12URL: URL?
        var preselectedProvisionURL: URL?
        var hintMessage: String?
    }

    @State private var importSheetPayload: ImportSheetPayload?
    @State private var pickerRequest: DocumentPickerSheetRequest?
    @State private var showUDIDHelp: Bool = false
    @State private var showAntiRevokeDNS: Bool = false
    @State private var detailCert: CertificateRecord?
    @State private var isCheckingAll: Bool = false
    @State private var isImportingCertPack: Bool = false
    @State private var shareCertZipURL: URL?
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                List {
                    if let active = store.activeCertificate {
                        Section {
                            activeWalletCard(active)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    Section {
                        quickImportStrip
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    Section {
                        antiRevokeDNSCard
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    if isImportingCertPack {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView().tint(palette.accent)
                                Text(L10n.t("Đang giải nén & xác thực gói chứng chỉ...", "Extracting & verifying certificate pack...", lang: store.language))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    if store.certificates.isEmpty {
                        Section {
                            emptyCard
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else {
                        Section {
                            ForEach(store.certificates) { cert in
                                CertificateRow(
                                    cert: cert,
                                    isSelected: store.selectedCertificateID == cert.id,
                                    language: store.language,
                                    showDivider: false,
                                    onSelect: {
                                        TSignHaptics.selection()
                                        store.selectedCertificateID = cert.id
                                        store.saveCertificates()
                                    },
                                    onCheckOCSP: {
                                        TSignHaptics.light()
                                        Task { await signer.checkOCSP(for: cert, store: store) }
                                    },
                                    onDetail: { detailCert = cert },
                                    onExport: { exportCertPack(cert) },
                                    onDelete: {
                                        TSignHaptics.warning()
                                        store.deleteCertificate(cert)
                                    }
                                )
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                                .listRowBackground(palette.card)
                                .listRowSeparatorTint(palette.divider)
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        TSignHaptics.light()
                                        Task { await signer.checkOCSP(for: cert, store: store) }
                                    } label: {
                                        Label("OCSP", systemImage: "checkmark.shield.fill")
                                    }
                                    .tint(palette.accent)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        TSignHaptics.warning()
                                        store.deleteCertificate(cert)
                                    } label: {
                                        Label(L10n.t("Xoá", "Delete", lang: store.language), systemImage: "trash")
                                    }
                                    Button {
                                        exportCertPack(cert)
                                    } label: {
                                        Label(L10n.t("Xuất", "Export", lang: store.language), systemImage: "square.and.arrow.up")
                                    }
                                    .tint(Color(tAppHex: 0x0EA5E9))
                                }
                            }
                        } header: {
                            Text(L10n.t("Danh sách chứng chỉ (\(store.certificates.count))", "Imported Certificates (\(store.certificates.count))", lang: store.language))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .textCase(nil)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(12)
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(L10n.t("Chứng chỉ", "Certificates", lang: store.language))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("UDID") { showUDIDHelp = true }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !store.certificates.isEmpty {
                        Button {
                            Task {
                                isCheckingAll = true
                                for cert in store.certificates {
                                    await signer.checkOCSP(for: cert, store: store)
                                }
                                isCheckingAll = false
                            }
                        } label: {
                            Image(systemName: isCheckingAll ? "hourglass" : "checkmark.shield")
                        }
                    }

                    Menu {
                        Button { launchZipOrCertPicker() } label: {
                            Label(L10n.t("Nhập gói .zip / .ksign", "Import .zip / .ksign Pack", lang: store.language), systemImage: "doc.zipper")
                        }
                        Button { importSheetPayload = ImportSheetPayload() } label: {
                            Label(L10n.t("Nhập cặp .p12 + .mobileprovision", "Import .p12 + .mobileprovision", lang: store.language), systemImage: "key.fill")
                        }
                        Button { showAntiRevokeDNS = true } label: {
                            Label(L10n.t("Cài DNS Chống Thu Hồi (.mobileconfig)", "Install Anti-Revoke DNS Profile", lang: store.language), systemImage: "shield.lefthalf.filled.badge.checkmark")
                        }
                        Button { showUDIDHelp = true } label: {
                            Label(L10n.t("Hướng dẫn lấy UDID thiết bị", "Get Device UDID Helper", lang: store.language), systemImage: "iphone.gen3")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $importSheetPayload) { payload in
                ImportCertSheet(
                    preselectedP12URL: payload.preselectedP12URL,
                    preselectedProvisionURL: payload.preselectedProvisionURL,
                    initialHint: payload.hintMessage
                )
            }
            .sheet(item: $pickerRequest) { req in
                TSignDocumentPicker(
                    allowedTypes: req.allowedTypes,
                    allowsMultipleSelection: req.allowsMultipleSelection,
                    onPick: req.onPick
                )
            }
            .sheet(isPresented: $showUDIDHelp) { UDIDHelperSheet() }
            .sheet(isPresented: $showAntiRevokeDNS) { AntiRevokeDNSSheet() }
            .sheet(item: $detailCert) { cert in CertDetailSheet(cert: cert) }
            .sheet(item: Binding(
                get: { shareCertZipURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { shareCertZipURL = nil } }
            )) { wrapper in
                ActivityShareSheet(items: [wrapper.url])
            }
            .alert("T-Sign", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private func activeWalletCard(_ cert: CertificateRecord) -> some View {
        let statusColor: Color = {
            switch cert.ocspStatus {
            case .valid: return palette.success
            case .revoked, .expired: return palette.danger
            case .error: return palette.warning
            case .unknown: return cert.isExpired ? palette.danger : palette.accent
            }
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(palette.accent.opacity(0.16))
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 3) {
                    Text(cert.name)
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Text("\(cert.teamName) (\(cert.teamID)) · \(cert.profileType)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }

                Spacer()

                Text(cert.ocspStatus.label(store.language))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(statusColor.opacity(0.14))
                    .clipShape(Capsule())
            }

            HStack(spacing: 14) {
                Label("\(cert.daysRemaining) " + L10n.t("ngày còn lại", "days left", lang: store.language), systemImage: "calendar")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)

                Label(cert.isWildcard ? "Wildcard" : "\(cert.provisionedDevices.count) UDID", systemImage: "iphone")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)

                if cert.matchesProvisionProfile == false {
                    Label(L10n.t("Lệch P12", "Mismatch", lang: store.language), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(palette.danger)
                }

                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    Task { await signer.checkOCSP(for: cert, store: store) }
                } label: {
                    Text(L10n.t("Kiểm tra OCSP", "Check OCSP", lang: store.language))
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(palette.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button { detailCert = cert } label: {
                    Text(L10n.t("Chi tiết", "Inspect", lang: store.language))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(palette.editPillBg)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button { exportCertPack(cert) } label: {
                    Label(L10n.t("Xuất .zip", "Export", lang: store.language), systemImage: "square.and.arrow.up")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(palette.cardSecondary)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .tAppBorderlessCard(palette: palette, cornerRadius: 18)
    }

    private var quickImportStrip: some View {
        HStack(spacing: 10) {
            Button { launchZipOrCertPicker() } label: {
                Label(L10n.t("Nhập gói .zip / .ksign", "Import .zip Pack", lang: store.language), systemImage: "doc.zipper")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(palette.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(.plain)

            Button { importSheetPayload = ImportSheetPayload() } label: {
                Label(L10n.t("Nhập .p12 + .provision", "Manual .p12 + .prov", lang: store.language), systemImage: "key.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(palette.editPillBg)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var antiRevokeDNSCard: some View {
        Button {
            TSignHaptics.light()
            showAntiRevokeDNS = true
        } label: {
            HStack(spacing: 12) {
                TAppIOSIconTile(systemName: "shield.lefthalf.filled.badge.checkmark", color: Color(tAppHex: 0x10B981), size: 38, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(L10n.t("DNS Chống Thu Hồi (Anti-Revoke)", "Anti-Revoke DNS Profile", lang: store.language))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(L10n.t("Cài hồ sơ .mobileconfig chặn OCSP/PPQ 1 chạm không cần VPN", "1-tap .mobileconfig blocking Apple OCSP/PPQ — zero VPN", lang: store.language))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                TAppIOSChevronCircle(palette: palette, size: 22)
            }
            .padding(14)
            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
        }
        .buttonStyle(.plain)
    }

    private func exportCertPack(_ cert: CertificateRecord) {
        do {
            shareCertZipURL = try MobileProvisionParser.exportCertificatePackZip(for: cert, store: store)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func launchZipOrCertPicker() {
        pickerRequest = DocumentPickerSheetRequest(
            allowedTypes: TSignDocumentPicker.certificateFiles,
            allowsMultipleSelection: true
        ) { urls in
            handlePickedCertificateFiles(urls)
        }
    }

    private func handlePickedCertificateFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let localURLs = urls.map { TSignDocumentPicker.copyToTempSandbox($0, tempDir: store.tempDir) }

        if localURLs.count == 1, let single = localURLs.first {
            let ext = single.pathExtension.lowercased()
            if ["zip", "ksign", "esigncert"].contains(ext) {
                importCertificateArchiveAsync(single)
                return
            } else if ext == "p12" || ext == "pfx" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    importSheetPayload = ImportSheetPayload(preselectedP12URL: single, preselectedProvisionURL: nil)
                }
                return
            } else if ext == "mobileprovision" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    importSheetPayload = ImportSheetPayload(preselectedP12URL: nil, preselectedProvisionURL: single)
                }
                return
            }
        }

        // User picked multiple files (e.g. .p12 + .mobileprovision together)
        let p12 = localURLs.first(where: { ["p12", "pfx"].contains($0.pathExtension.lowercased()) })
        let prov = localURLs.first(where: { $0.pathExtension.lowercased() == "mobileprovision" })
        if p12 != nil || prov != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                importSheetPayload = ImportSheetPayload(preselectedP12URL: p12, preselectedProvisionURL: prov)
            }
        } else if let archive = localURLs.first(where: { ["zip", "ksign", "esigncert"].contains($0.pathExtension.lowercased()) }) {
            for extra in localURLs where extra != archive {
                try? FileManager.default.removeItem(at: extra)
            }
            importCertificateArchiveAsync(archive)
        } else {
            for extra in localURLs {
                try? FileManager.default.removeItem(at: extra)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                alertMessage = L10n.t("Vui lòng chọn file .zip, .p12 hoặc .mobileprovision.", "Please pick a .zip, .p12, or .mobileprovision file.", lang: store.language)
            }
        }
    }

    private func importCertificateArchiveAsync(_ archiveURL: URL) {
        isImportingCertPack = true
        Task {
            defer {
                try? FileManager.default.removeItem(at: archiveURL)
                isImportingCertPack = false
            }
            do {
                let imported = try await MobileProvisionParser.importCertificatePackAsync(from: archiveURL, into: store)
                try? await Task.sleep(nanoseconds: 250_000_000)
                alertMessage = L10n.t("Đã nhập gói chứng chỉ \(imported.name) (\(imported.profileType)).", "Imported cert pack \(imported.name).", lang: store.language)
            } catch CertImportError.passwordRequiredForPack(let p12, let prov) {
                try? await Task.sleep(nanoseconds: 250_000_000)
                importSheetPayload = ImportSheetPayload(
                    preselectedP12URL: p12,
                    preselectedProvisionURL: prov,
                    hintMessage: L10n.t("Đã giải nén .p12 và .mobileprovision từ gói .zip. Nhập mật khẩu P12 bên dưới để hoàn tất.", "Extracted .p12 and .mobileprovision. Enter P12 password to finish.", lang: store.language)
                )
            } catch {
                try? await Task.sleep(nanoseconds: 250_000_000)
                alertMessage = error.localizedDescription
            }
        }
    }

    private var emptyCard: some View {
        VStack(spacing: 14) {
            BentoSolidVectorGlyph(
                systemName: "checkmark.seal.fill",
                topColor: palette.accent,
                bottomColor: palette.accent.opacity(0.75)
            )
            .scaleEffect(1.25)

            Text(L10n.t("Chưa có chứng chỉ ký", "No Certificates Imported", lang: store.language))
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.primaryText)

            Text(L10n.t("Chọn trực tiếp gói .zip / .ksign hoặc ghép cặp .p12 + .mobileprovision từ Tệp (Files) / iCloud / Telegram.", "Import a .zip / .ksign pack or select .p12 + .mobileprovision directly from Files / iCloud / Downloads.", lang: store.language))
                .font(.system(size: 13.5))
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }
}

private struct CertificateRow: View {
    let cert: CertificateRecord
    let isSelected: Bool
    let language: AppLanguage
    let showDivider: Bool
    let onSelect: () -> Void
    let onCheckOCSP: () -> Void
    let onDetail: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    @Environment(\.tAppIOSPalette) var palette

    private var statusColor: Color {
        switch cert.ocspStatus {
        case .valid: return palette.success
        case .revoked: return palette.danger
        case .expired, .error: return palette.warning
        case .unknown: return cert.isExpired ? palette.danger : palette.accent
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21))
                    .foregroundStyle(isSelected ? palette.accent : palette.secondaryText.opacity(0.5))

                VStack(alignment: .leading, spacing: 3) {
                    Text(cert.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Text("\(cert.teamName) · \(cert.profileType) · \(cert.daysRemaining)d")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text(cert.ocspStatus.label(language))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(statusColor.opacity(0.14))
                    .clipShape(Capsule())

                Button(action: onDetail) {
                    TAppIOSChevronCircle(palette: palette, size: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(isSelected ? palette.selected.opacity(0.45) : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            .contextMenu {
                Button(action: onCheckOCSP) {
                    Label(L10n.t("Kiểm tra OCSP ngay", "Check Apple OCSP", lang: language), systemImage: "checkmark.shield")
                }
                Button(action: onDetail) {
                    Label(L10n.t("Xem UDID & Quyền", "Inspect UDIDs & Entitlements", lang: language), systemImage: "info.circle")
                }
                Button(action: onExport) {
                    Label(L10n.t("Xuất gói chứng chỉ (.zip)", "Export Cert Pack (.zip)", lang: language), systemImage: "square.and.arrow.up")
                }
                Divider()
                Button(role: .destructive, action: onDelete) {
                    Label(L10n.t("Xoá chứng chỉ", "Delete Certificate", lang: language), systemImage: "trash")
                }
            }

            if showDivider {
                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 48)
            }
        }
    }
}

struct ImportCertSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    var preselectedP12URL: URL?
    var preselectedProvisionURL: URL?
    var initialHint: String?

    @State private var p12URL: URL?
    @State private var provURL: URL?
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var pickerRequest: DocumentPickerSheetRequest?
    @State private var hintMessage: String?
    @State private var errorMessage: String?
    @State private var isImportingPack: Bool = false
    @State private var didCompleteImport: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let hintMessage {
                            Text(hintMessage)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.accent)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .tAppBorderlessCard(palette: palette, cornerRadius: 13, fill: palette.editPillBg)
                        }

                        Button {
                            pickerRequest = DocumentPickerSheetRequest(
                                allowedTypes: TSignDocumentPicker.certificateFiles,
                                allowsMultipleSelection: true
                            ) { urls in
                                handleMultiSelection(urls)
                            }
                        } label: {
                            Label(L10n.t("Chọn nhanh nhiều file (.p12 + .mobileprovision) hoặc .zip", "Pick .p12 + .mobileprovision together or .zip", lang: store.language), systemImage: "tray.and.arrow.down.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(palette.editPillBg)
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        TAppIOSGroupedSection(
                            title: L10n.t("Tệp chứng chỉ", "Certificate Files", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                Button {
                                    pickerRequest = DocumentPickerSheetRequest(
                                        allowedTypes: TSignDocumentPicker.certificateFiles,
                                        allowsMultipleSelection: false
                                    ) { urls in
                                        if let first = urls.first {
                                            p12URL = TSignDocumentPicker.copyToTempSandbox(first, tempDir: store.tempDir)
                                            errorMessage = nil
                                        }
                                    }
                                } label: {
                                    TAppIOSSettingsRow(
                                        icon: "key.fill",
                                        iconColor: palette.accent,
                                        title: "File .p12 / .pfx",
                                        subtitle: p12URL?.lastPathComponent ?? L10n.t("Chạm để chọn file .p12", "Tap to choose .p12", lang: store.language),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)

                                Button {
                                    pickerRequest = DocumentPickerSheetRequest(
                                        allowedTypes: TSignDocumentPicker.certificateFiles,
                                        allowsMultipleSelection: false
                                    ) { urls in
                                        if let first = urls.first {
                                            provURL = TSignDocumentPicker.copyToTempSandbox(first, tempDir: store.tempDir)
                                            errorMessage = nil
                                        }
                                    }
                                } label: {
                                    TAppIOSSettingsRow(
                                        icon: "doc.badge.gearshape.fill",
                                        iconColor: Color(tAppHex: 0x3D68FF),
                                        title: "File .mobileprovision",
                                        subtitle: provURL?.lastPathComponent ?? L10n.t("Chạm để chọn profile", "Tap to choose .mobileprovision", lang: store.language),
                                        palette: palette,
                                        showDivider: false
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Mật khẩu P12 (để trống nếu không có)", "P12 Password (leave empty if none)", lang: store.language),
                            palette: palette
                        ) {
                            HStack(spacing: 10) {
                                Group {
                                    if showPassword {
                                        TextField(L10n.t("Nhập mật khẩu file .p12...", "Enter .p12 password...", lang: store.language), text: $password)
                                    } else {
                                        SecureField(L10n.t("Nhập mật khẩu file .p12...", "Enter .p12 password...", lang: store.language), text: $password)
                                    }
                                }
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .font(.system(size: 15))
                                .foregroundStyle(palette.primaryText)

                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash.fill" : "eye.fill")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(palette.secondaryText)
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }

                        if isImportingPack {
                            HStack(spacing: 10) {
                                ProgressView().tint(palette.accent)
                                Text(L10n.t("Đang giải nén & xác thực gói .zip...", "Extracting & verifying .zip pack...", lang: store.language))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 13)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.danger)
                        }

                        Button {
                            importNow()
                        } label: {
                            Text(L10n.t("Xác thực & Nhập chứng chỉ", "Verify & Import Certificate", lang: store.language))
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(palette.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(p12URL == nil || provURL == nil || isImportingPack)
                        .opacity((p12URL == nil || provURL == nil || isImportingPack) ? 0.5 : 1.0)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Nhập chứng chỉ", "Import Certificate", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Huỷ", "Cancel", lang: store.language)) { dismiss() }
                }
            }
            .onAppear {
                if p12URL == nil { p12URL = preselectedP12URL }
                if provURL == nil { provURL = preselectedProvisionURL }
                if hintMessage == nil { hintMessage = initialHint }
            }
            .onDisappear {
                if !didCompleteImport {
                    cleanupTempFileIfOwned(p12URL)
                    cleanupTempFileIfOwned(provURL)
                }
            }
            .sheet(item: $pickerRequest) { req in
                TSignDocumentPicker(
                    allowedTypes: req.allowedTypes,
                    allowsMultipleSelection: req.allowsMultipleSelection,
                    onPick: req.onPick
                )
            }
        }
    }

    private func handleMultiSelection(_ urls: [URL]) {
        errorMessage = nil
        let copied = urls.map { TSignDocumentPicker.copyToTempSandbox($0, tempDir: store.tempDir) }
        if copied.count == 1, let single = copied.first,
           ["zip", "ksign", "esigncert"].contains(single.pathExtension.lowercased()) {
            let fallbackPassword = password.isEmpty ? nil : password
            isImportingPack = true
            Task {
                defer {
                    try? FileManager.default.removeItem(at: single)
                    isImportingPack = false
                }
                do {
                    _ = try await MobileProvisionParser.importCertificatePackAsync(
                        from: single,
                        fallbackPassword: fallbackPassword,
                        into: store
                    )
                    didCompleteImport = true
                    dismiss()
                } catch CertImportError.passwordRequiredForPack(let extractedP12, let extractedProv) {
                    cleanupTempFileIfOwned(p12URL)
                    cleanupTempFileIfOwned(provURL)
                    p12URL = extractedP12
                    provURL = extractedProv
                    hintMessage = L10n.t("Gói .zip đã giải nén xong. Vui lòng nhập mật khẩu file .p12.", "Extracted .zip pack. Enter P12 password to continue.", lang: store.language)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            return
        }

        for file in copied {
            let ext = file.pathExtension.lowercased()
            if ext == "p12" || ext == "pfx" {
                cleanupTempFileIfOwned(p12URL)
                p12URL = file
            } else if ext == "mobileprovision" {
                cleanupTempFileIfOwned(provURL)
                provURL = file
            } else {
                cleanupTempFileIfOwned(file)
            }
        }
    }

    private func cleanupTempFileIfOwned(_ url: URL?) {
        guard let url else { return }
        let tempPath = store.tempDir.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        if targetPath.hasPrefix(tempPath) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func importNow() {
        guard let p12URL, let provURL else { return }
        do {
            _ = try MobileProvisionParser.importCertificate(p12URL: p12URL, provisionURL: provURL, password: password, into: store)
            cleanupTempFileIfOwned(p12URL)
            cleanupTempFileIfOwned(provURL)
            didCompleteImport = true
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct CertDetailSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let cert: CertificateRecord
    @State private var udidQuery: String = ""

    private var filteredUDIDs: [String] {
        let q = udidQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return cert.provisionedDevices }
        return cert.provisionedDevices.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TAppIOSGroupedSection(title: cert.name, palette: palette) {
                            VStack(spacing: 0) {
                                row("Team", "\(cert.teamName) (\(cert.teamID))")
                                divider
                                row(L10n.t("Loại", "Type", lang: store.language), cert.profileType)
                                divider
                                row("App ID", cert.appIDName)
                                divider
                                row(L10n.t("Hết hạn", "Expires", lang: store.language), DateFormatter.localizedString(from: cert.expirationDate, dateStyle: .medium, timeStyle: .none))
                                divider
                                row("OCSP", "\(cert.ocspStatus.label(store.language)) \(cert.lastCheckMessage ?? "")")
                            }
                        }

                        if !cert.entitlementsSummary.isEmpty {
                            TAppIOSGroupedSection(title: L10n.t("Quyền hạn chi tiết (Entitlements)", "Entitlements Summary", lang: store.language), palette: palette) {
                                VStack(spacing: 0) {
                                    let sorted = cert.entitlementsSummary.sorted(by: { $0.key < $1.key })
                                    ForEach(Array(sorted.enumerated()), id: \.element.key) { idx, kv in
                                        row(kv.key, kv.value)
                                        if idx < sorted.count - 1 { divider }
                                    }
                                }
                            }
                        }

                        if !cert.provisionedDevices.isEmpty {
                            TAppIOSGroupedSection(
                                title: "UDID (\(filteredUDIDs.count)/\(cert.provisionedDevices.count))",
                                palette: palette
                            ) {
                                VStack(spacing: 0) {
                                    TextField(L10n.t("Tìm UDID thiết bị...", "Filter device UDID...", lang: store.language), text: $udidQuery)
                                        .font(.system(size: 13.5, design: .monospaced))
                                        .padding(12)
                                        .background(palette.cardSecondary)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .padding(12)

                                    ForEach(Array(filteredUDIDs.prefix(100).enumerated()), id: \.offset) { idx, udid in
                                        Text(udid)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(palette.primaryText)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                        if idx < min(filteredUDIDs.count, 100) - 1 { divider }
                                    }
                                }
                            }
                        }

                        if !cert.entitlementsText.isEmpty {
                            TAppIOSGroupedSection(title: "Raw XML", palette: palette) {
                                Text(cert.entitlementsText)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.primaryText)
                                    .textSelection(.enabled)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Chi tiết chứng chỉ", "Certificate Info", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 14)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
            Spacer()
            Text(v)
                .font(.system(size: 13))
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

private struct UDIDHelperSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TAppIOSGroupedSection(
                            title: L10n.t("Cách lấy UDID iPhone / iPad", "How to Get Device UDID", lang: store.language),
                            palette: palette
                        ) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(L10n.t(
                                    "Apple không cho phép ứng dụng iOS đọc trực tiếp UDID phần cứng từ bên trong app. Bạn có thể lấy UDID chính xác trong 10 giây bằng Safari (hồ sơ cấu hình .mobileconfig) hoặc Finder/iTunes trên máy tính.",
                                    "Apple restricts apps from reading hardware UDID directly. Use Safari configuration profile (udid.tech) or Finder on Mac to view & copy your 40/25-char UDID.",
                                    lang: store.language
                                ))
                                .font(.system(size: 14))
                                .foregroundStyle(palette.primaryText)
                                .lineSpacing(4)

                                if let url = URL(string: "https://udid.tech") {
                                    Link(destination: url) {
                                        Label(L10n.t("Mở udid.tech trong Safari", "Open udid.tech in Safari", lang: store.language), systemImage: "safari.fill")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 13)
                                            .background(palette.accent)
                                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("UDID Helper")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
            }
        }
    }
}
