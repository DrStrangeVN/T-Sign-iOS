// language: Swift, file: AppUpdateBannerAndSheet.swift, target: iOS 17+ / Swift 5.9

import SwiftUI
import UIKit

public struct AppUpdateBanner: View {
    public let update: AppReleaseUpdate
    public let onTapUpdate: () -> Void
    public let onTapDismiss: () -> Void

    @Environment(\.tAppIOSPalette) private var palette
    @ObservedObject private var store = WorkspaceStore.shared

    public init(update: AppReleaseUpdate, onTapUpdate: @escaping () -> Void, onTapDismiss: @escaping () -> Void) {
        self.update = update
        self.onTapUpdate = onTapUpdate
        self.onTapDismiss = onTapDismiss
    }

    public var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(palette.accent.opacity(0.16))
                    .frame(width: 40, height: 40)
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("Có bản cập nhật \(update.tagName)", "Update \(update.tagName) Available", lang: store.language))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)

                Text(L10n.t("Chạm để tải, ký & cập nhật OTA ngay", "Tap to download, sign & install via OTA", lang: store.language))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(action: onTapUpdate) {
                Text(L10n.t("Cập nhật", "Update", lang: store.language))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(palette.accent))
            }
            .buttonStyle(.plain)

            Button(action: onTapDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(palette.secondaryText.opacity(0.75))
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }
}

public struct AppUpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.tAppIOSPalette) private var palette
    @ObservedObject private var updater = AppUpdateManager.shared
    @ObservedObject private var store = WorkspaceStore.shared

    @State private var selectedCertID: UUID?
    @State private var useAdHoc: Bool = false
    @State private var strategy: SelfUpdateStrategy = .inPlaceOTA
    @State private var shareFileURL: URL?
    @State private var safariInstallURL: URL?

    public init() {}

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let update = updater.availableUpdate {
                        headerCard(update)
                        releaseNotesCard(update)
                        strategyCard
                        signingTargetCard
                        actionSection(update)
                    } else {
                        upToDateCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(L10n.t("Cập nhật T-Sign OTA", "T-Sign OTA Update", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) {
                        LocalOTAServer.shared.stopIfNotStreaming()
                        dismiss()
                    }
                    .foregroundStyle(palette.accent)
                }
            }
            .onAppear {
                selectedCertID = store.selectedCertificateID ?? store.certificates.first?.id
                useAdHoc = store.certificates.isEmpty
                if store.certificates.isEmpty {
                    strategy = .exportIPA
                }
            }
            .onDisappear {
                LocalOTAServer.shared.stopIfNotStreaming()
            }
            .onChange(of: strategy) { _, _ in
                if !updater.updateStage.isBusy && updater.updateStage != .idle {
                    updater.resetStage()
                }
            }
            .sheet(item: Binding(
                get: { shareFileURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { shareFileURL = nil } }
            )) { wrapper in
                ActivityShareSheet(items: [wrapper.url])
            }
            .sheet(item: Binding(
                get: { safariInstallURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { safariInstallURL = nil } }
            )) { wrapper in
                SafariSheetView(url: wrapper.url).ignoresSafeArea()
            }
        }
    }

    private func headerCard(_ update: AppReleaseUpdate) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(palette.accent.opacity(0.14))
                    .frame(width: 60, height: 60)
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(update.title)
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)

                HStack(spacing: 8) {
                    Text("v\(updater.currentVersion) -> v\(update.version)")
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(palette.accent.opacity(0.14)))

                    if update.fileSize != nil {
                        Text(update.formattedSize)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    }

                    if update.sha256 != nil {
                        Label("SHA-256", systemImage: "checkmark.shield.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.success)
                    }
                }
            }
            Spacer()
        }
        .padding(16)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }

    private func releaseNotesCard(_ update: AppReleaseUpdate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("Nội dung bản cập nhật", "Release Notes", lang: store.language))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            Text(update.releaseNotes.isEmpty
                 ? L10n.t("Cải thiện hiệu năng, động cơ ký IPA, sửa lỗi cài OTA và nâng cấp giao diện.", "Performance, signing engine, OTA installer & UI improvements.", lang: store.language)
                 : update.releaseNotes)
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }

    private var strategyCard: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Phương thức nâng cấp", "Upgrade Strategy", lang: store.language),
            subtitle: L10n.t(
                "Nếu đổi sang chứng chỉ khác Team ID, chọn 'Cài song song' hoặc 'Chia sẻ IPA' để không bị iOS báo xung đột chữ ký.",
                "If your current certificate uses a different Team ID than the installed T-Sign, choose Side-by-Side or Export IPA.",
                lang: store.language
            ),
            palette: palette
        ) {
            VStack(spacing: 0) {
                ForEach(Array(SelfUpdateStrategy.allCases.enumerated()), id: \.element.rawValue) { idx, item in
                    Button {
                        strategy = item
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: strategy == item ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(strategy == item ? palette.accent : palette.secondaryText)
                            Text(item.label(store.language))
                                .font(.system(size: 14.5, weight: strategy == item ? .semibold : .regular))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if idx < SelfUpdateStrategy.allCases.count - 1 {
                        Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 40)
                    }
                }
            }
        }
    }

    private var signingTargetCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("Chứng chỉ tự ký cập nhật", "Self-Signing Certificate", lang: store.language))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            Toggle(L10n.t("Ký Ad-Hoc (TrollStore / không cần chứng chỉ)", "Ad-Hoc Sign (TrollStore / no-cert)", lang: store.language), isOn: $useAdHoc)
                .font(.subheadline)
                .tint(palette.accent)

            if !useAdHoc {
                if store.certificates.isEmpty {
                    Text(L10n.t("Chưa có chứng chỉ .p12 trong kho — hãy nhập chứng chỉ trước hoặc chọn Chia sẻ IPA.", "No .p12 certificate imported — import one first or choose Export IPA.", lang: store.language))
                        .font(.caption)
                        .foregroundStyle(palette.warning)
                } else {
                    Picker(L10n.t("Chứng chỉ", "Certificate", lang: store.language), selection: $selectedCertID) {
                        ForEach(store.certificates) { cert in
                            Text("\(cert.name) (\(cert.daysRemaining)d)").tag(Optional(cert.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(palette.accent)
                }
            }
            if strategy != .exportIPA && (useAdHoc || store.certificates.isEmpty) {
                Text(L10n.t(
                    "Lưu ý: Cài đè / song song qua OTA trên iOS gốc yêu cầu chứng chỉ phân phối (.p12). Bản Ad-Hoc chỉ cài được bằng TrollStore hoặc máy đã Jailbreak (nên chọn 'Tải & Chia sẻ IPA').",
                    "Note: OTA install on stock iOS requires a signing certificate (.p12). Ad-Hoc builds require TrollStore/Jailbreak — use 'Download & Share IPA' instead.",
                    lang: store.language
                ))
                .font(.caption)
                .foregroundStyle(palette.warning)
            }
        }
        .padding(16)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }

    @ViewBuilder
    private func actionSection(_ update: AppReleaseUpdate) -> some View {
        let selectedCert = store.certificates.first(where: { $0.id == selectedCertID })

        VStack(spacing: 12) {
            switch updater.updateStage {
            case .downloading(let progress, let speed):
                let speedText = speed > 0
                    ? " · \(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file))/s"
                    : ""
                progressCard(
                    title: L10n.t("Đang tải T-Sign \(update.tagName)\(speedText)", "Downloading T-Sign \(update.tagName)\(speedText)", lang: store.language),
                    progress: progress
                )
            case .verifying:
                progressCard(
                    title: L10n.t("Đang xác thực toàn vẹn SHA-256...", "Verifying SHA-256 checksum...", lang: store.language),
                    progress: nil
                )
            case .signing(let msg):
                progressCard(title: msg, progress: nil)
            case .hostingOTA:
                progressCard(
                    title: L10n.t("Đang mở máy chủ OTA cục bộ...", "Starting Local OTA Server...", lang: store.language),
                    progress: nil
                )
            case .readyToInstall(let itmsURL, let installPageURL, let signedIPAURL):
                VStack(spacing: 10) {
                    if let itmsURL {
                        Button {
                            UIApplication.shared.open(itmsURL)
                        } label: {
                            Label(L10n.t("Mở hộp thoại cài đặt OTA", "Open iOS OTA Install Prompt", lang: store.language), systemImage: "arrow.down.app.fill")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.accent))
                        }
                        .buttonStyle(.plain)
                    }

                    if let installPageURL {
                        Button {
                            safariInstallURL = installPageURL
                        } label: {
                            Label(L10n.t("Cài qua Safari nội bộ (Khuyên dùng)", "Install via In-App Safari", lang: store.language), systemImage: "safari.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.editPillBg))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        shareFileURL = signedIPAURL
                    } label: {
                        Label(L10n.t("Chia sẻ IPA (TrollStore / AirDrop / Files)", "Share IPA (TrollStore / Files)", lang: store.language), systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }
            case .failed(let errMsg):
                Text(errMsg)
                    .font(.caption)
                    .foregroundStyle(palette.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.danger.opacity(0.12)))
                primaryUpdateButton(update, cert: selectedCert)
            case .idle:
                primaryUpdateButton(update, cert: selectedCert)
            }

            if !updater.updateStage.isBusy {
                Button {
                    updater.skipUpdate(update, store: store)
                } label: {
                    Text(L10n.t("Bỏ qua phiên bản này", "Skip This Version", lang: store.language))
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func primaryUpdateButton(_ update: AppReleaseUpdate, cert: CertificateRecord?) -> some View {
        Button {
            Task {
                await updater.performSelfOTAUpdate(
                    update: update,
                    certificate: cert,
                    adhoc: useAdHoc,
                    strategy: strategy,
                    store: store
                )
            }
        } label: {
            Label(
                strategy == .exportIPA
                    ? L10n.t("Tải & Chuẩn bị file IPA", "Download & Prepare IPA", lang: store.language)
                    : L10n.t("Tải & Cập nhật qua OTA ngay", "Download & Update via OTA Now", lang: store.language),
                systemImage: "bolt.horizontal.circle.fill"
            )
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.accent))
        }
        .buttonStyle(.plain)
    }

    private func progressCard(title: String, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if let progress {
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            if let progress {
                ProgressView(value: progress)
                    .tint(palette.accent)
            } else {
                ProgressView()
                    .tint(palette.accent)
            }
        }
        .padding(16)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }

    private var upToDateCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .foregroundStyle(palette.success)
            Text(L10n.t("T-Sign v\(updater.currentVersion) là bản mới nhất", "T-Sign v\(updater.currentVersion) is up to date", lang: store.language))
                .font(.headline)
                .foregroundStyle(palette.primaryText)
            Button {
                Task { await updater.checkForUpdates(manual: true, store: store) }
            } label: {
                Text(L10n.t("Kiểm tra lại", "Check Again", lang: store.language))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(palette.accent.opacity(0.14)))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }
}
