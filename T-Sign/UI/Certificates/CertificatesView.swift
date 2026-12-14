// language: Swift, file: CertificatesView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI
import UniformTypeIdentifiers

struct CertificatesView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var signer: TSignEngine
    @Environment(\.tAppIOSPalette) var palette

    @State private var showImportSheet: Bool = false
    @State private var detailCert: CertificateRecord?
    @State private var isCheckingAll: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        headerRow

                        if store.certificates.isEmpty {
                            emptyCard
                        } else {
                            VStack(spacing: 12) {
                                ForEach(store.certificates) { cert in
                                    CertificateCard(
                                        cert: cert,
                                        isSelected: store.selectedCertificateID == cert.id,
                                        language: store.language,
                                        onSelect: {
                                            store.selectedCertificateID = cert.id
                                            store.saveCertificates()
                                        },
                                        onCheckOCSP: {
                                            Task { await signer.checkOCSP(for: cert, store: store) }
                                        },
                                        onDetail: { detailCert = cert },
                                        onDelete: { store.deleteCertificate(cert) }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showImportSheet) {
                ImportCertSheet()
            }
            .sheet(item: $detailCert) { cert in
                CertDetailSheet(cert: cert)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("Chứng chỉ", "Certificates", lang: store.language))
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Text(L10n.t("Quản lý .p12, .mobileprovision & kiểm tra OCSP", "Manage .p12, profiles & live Apple OCSP check", lang: store.language))
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()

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
                    TAppIOSCircleToolbarButton(
                        systemName: isCheckingAll ? "hourglass" : "checkmark.shield.fill",
                        palette: palette,
                        tint: palette.accent
                    )
                }
                .buttonStyle(.plain)
            }

            Button { showImportSheet = true } label: {
                TAppIOSCircleToolbarButton(systemName: "plus", palette: palette, tint: palette.accent)
            }
            .buttonStyle(.plain)
        }
    }

    private var emptyCard: some View {
        VStack(spacing: 14) {
            BentoSolidVectorGlyph(
                systemName: "checkmark.seal.fill",
                topColor: palette.accent,
                bottomColor: palette.accent.opacity(0.75)
            )
            .scaleEffect(1.3)

            Text(L10n.t("Chưa có chứng chỉ ký", "No Certificates Imported", lang: store.language))
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.primaryText)

            Text(L10n.t("Nhập cặp file .p12 và .mobileprovision để ký ứng dụng trực tiếp trên iPhone/iPad.", "Import a .p12 and .mobileprovision pair to sign IPAs directly on-device.", lang: store.language))
                .font(.system(size: 13.5))
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)

            Button {
                showImportSheet = true
            } label: {
                Text(L10n.t("Nhập chứng chỉ ngay", "Import Certificate", lang: store.language))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(palette.accent)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .tAppBorderlessCard(palette: palette)
    }
}

private struct CertificateCard: View {
    let cert: CertificateRecord
    let isSelected: Bool
    let language: AppLanguage
    let onSelect: () -> Void
    let onCheckOCSP: () -> Void
    let onDetail: () -> Void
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                TAppIOSIconTile(systemName: "key.fill", color: isSelected ? palette.accent : palette.cardSecondary, size: 38, cornerRadius: 10)

                VStack(alignment: .leading, spacing: 2) {
                    Text(cert.name)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Text("\(cert.teamName) (\(cert.teamID))")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer()

                Text(cert.ocspStatus.label(language))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(statusColor.opacity(0.14))
                    .clipShape(Capsule())
            }

            HStack(spacing: 12) {
                Label("\(cert.daysRemaining) " + L10n.t("ngày", "days", lang: language), systemImage: "calendar")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)

                Label(cert.isWildcard ? "Wildcard" : "\(cert.provisionedDevices.count) UDID", systemImage: "iphone")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)

                Spacer()

                Button(action: onCheckOCSP) {
                    Text("OCSP")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.editPillBg)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onDetail) {
                    TAppIOSChevronCircle(palette: palette, size: 24)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .tAppBorderlessCard(palette: palette, fill: isSelected ? palette.selected : palette.card)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button(action: onCheckOCSP) {
                Label(L10n.t("Kiểm tra OCSP ngay", "Check Apple OCSP", lang: language), systemImage: "checkmark.shield")
            }
            Button(action: onDetail) {
                Label(L10n.t("Xem UDID & Quyền", "Inspect UDIDs & Entitlements", lang: language), systemImage: "info.circle")
            }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label(L10n.t("Xoá chứng chỉ", "Delete Certificate", lang: language), systemImage: "trash")
            }
        }
    }
}

struct ImportCertSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    @State private var p12URL: URL?
    @State private var provURL: URL?
    @State private var password: String = ""
    @State private var pickingP12: Bool = false
    @State private var pickingProv: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TAppIOSGroupedSection(
                            title: L10n.t("Chọn tệp chứng chỉ", "Certificate Files", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                Button { pickingP12 = true } label: {
                                    TAppIOSSettingsRow(
                                        icon: "key.fill",
                                        iconColor: palette.accent,
                                        title: "File .p12",
                                        subtitle: p12URL?.lastPathComponent ?? L10n.t("Chạm để chọn file .p12", "Tap to choose .p12", lang: store.language),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)

                                Button { pickingProv = true } label: {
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
                            title: L10n.t("Mật khẩu P12 (tuỳ chọn)", "P12 Password (optional)", lang: store.language),
                            palette: palette
                        ) {
                            SecureField(L10n.t("Nhập mật khẩu file .p12...", "Enter .p12 password...", lang: store.language), text: $password)
                                .font(.system(size: 15))
                                .foregroundStyle(palette.primaryText)
                                .padding(14)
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
                        .disabled(p12URL == nil || provURL == nil)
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
            .fileImporter(isPresented: $pickingP12, allowedContentTypes: [.item]) { res in
                if case .success(let u) = res { p12URL = copyTempScoped(u) }
            }
            .fileImporter(isPresented: $pickingProv, allowedContentTypes: [.item]) { res in
                if case .success(let u) = res { provURL = copyTempScoped(u) }
            }
        }
    }

    private func copyTempScoped(_ url: URL) -> URL? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let dest = store.tempDir.appendingPathComponent("cert-\(UUID().uuidString)-\(url.lastPathComponent)")
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: url, to: dest)
        return dest
    }

    private func importNow() {
        guard let p12URL, let provURL else { return }
        do {
            _ = try MobileProvisionParser.importCertificate(p12URL: p12URL, provisionURL: provURL, password: password, into: store)
            try? FileManager.default.removeItem(at: p12URL)
            try? FileManager.default.removeItem(at: provURL)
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
                                row("App ID", cert.appIDName)
                                divider
                                row("Hết hạn", DateFormatter.localizedString(from: cert.expirationDate, dateStyle: .medium, timeStyle: .none))
                                divider
                                row("OCSP", "\(cert.ocspStatus.label(store.language)) \(cert.lastCheckMessage ?? "")")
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
                            TAppIOSGroupedSection(title: "Entitlements", palette: palette) {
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
        Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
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
