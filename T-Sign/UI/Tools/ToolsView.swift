// language: Swift, file: ToolsView.swift, target: iOS 17+ / Swift 5.9

import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

struct ToolsView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var wifiServer: WiFiUploaderServer
    @EnvironmentObject var updater: AppUpdateManager
    @Environment(\.tAppIOSPalette) var palette

    @State private var showWiFiSheet: Bool = false
    @State private var showWebBrowser: Bool = false
    @State private var showTweakVault: Bool = false
    @State private var showSigningDefaults: Bool = false
    @State private var showLogs: Bool = false
    @State private var showStorageManager: Bool = false
    @State private var pickerRequest: DocumentPickerSheetRequest?
    @State private var shareBackupURL: URL?
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        otaUpdaterSection

                        TAppIOSGroupedSection(
                            title: L10n.t("Công cụ & Tiện ích", "Tools & Utilities", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                Button { showWiFiSheet = true } label: {
                                    TAppIOSSettingsRow(
                                        icon: "wifi",
                                        iconColor: palette.accent,
                                        title: "Wi-Fi Uploader",
                                        subtitle: wifiServer.isRunning ? wifiServer.serverURLString : L10n.t("Kéo thả IPA từ máy tính qua LAN", "Transfer IPA/deb over LAN browser", lang: store.language),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)

                                Button { showWebBrowser = true } label: {
                                    TAppIOSSettingsRow(
                                        icon: "safari.fill",
                                        iconColor: Color(tAppHex: 0x0EA5E9),
                                        title: L10n.t("Trình duyệt Bắt IPA", "IPA Sniffer Browser", lang: store.language),
                                        subtitle: L10n.t("Tự bắt link .ipa / .zip / .p12 trên web", "Auto-sniff .ipa / .zip / .p12 downloads", lang: store.language),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)

                                Button { showTweakVault = true } label: {
                                    TAppIOSSettingsRow(
                                        icon: "puzzlepiece.extension.fill",
                                        iconColor: Color(tAppHex: 0x3D68FF),
                                        title: L10n.t("Kho Tweak (.dylib / .deb)", "Tweak Vault (.dylib / .deb)", lang: store.language),
                                        subtitle: "\(store.tweaks.count) " + L10n.t("tweak sẵn sàng nhúng", "tweaks ready", lang: store.language),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)

                                Button { showSigningDefaults = true } label: {
                                    TAppIOSSettingsRow(
                                        icon: "slider.horizontal.3",
                                        iconColor: Color(tAppHex: 0x8B5CF6),
                                        title: L10n.t("Mặc định Ký & PPQ", "Signing Defaults & PPQ", lang: store.language),
                                        subtitle: store.signingDefaults.defaultCompression.label(store.language),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)

                                Button { showLogs = true } label: {
                                    TAppIOSSettingsRow(
                                        icon: "terminal.fill",
                                        iconColor: Color(tAppHex: 0x10B981),
                                        title: L10n.t("Nhật ký Ký (Logs)", "Console Logs", lang: store.language),
                                        subtitle: "\(store.logs.count) " + L10n.t("sự kiện", "events", lang: store.language),
                                        palette: palette,
                                        showDivider: false
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Giao diện & Ngôn ngữ", "Appearance & Language", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 10) {
                                TAppIOSThemeQuickStrip(selection: $store.themeStyle, language: store.language, palette: palette)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 8)

                                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 54)

                                HStack(spacing: 12) {
                                    TAppIOSIconTile(systemName: "globe", color: palette.accent)
                                    Text(L10n.t("Ngôn ngữ hiển thị", "Language", lang: store.language))
                                        .font(.system(size: 15.5, weight: .medium))
                                        .foregroundStyle(palette.primaryText)
                                    Spacer()
                                    Picker("", selection: $store.language) {
                                        ForEach(AppLanguage.allCases) { lang in
                                            Text(lang.displayName).tag(lang)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                }
                                .padding(.horizontal, 14)
                                .padding(.bottom, 10)
                            }
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Hệ thống & Bảo mật", "Signing & System", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                Toggle(isOn: $store.autoInstallAfterSign) {
                                    TAppIOSSettingsRow(
                                        icon: "arrow.down.app.fill",
                                        iconColor: palette.accent,
                                        title: L10n.t("Tự mở cài đặt OTA sau khi ký", "Auto-prompt OTA Install", lang: store.language),
                                        palette: palette,
                                        showDivider: false
                                    ) { EmptyView() }
                                }
                                .tint(palette.accent)
                                .padding(.trailing, 14)

                                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 54)

                                Toggle(isOn: $store.autoInstallOnShare) {
                                    TAppIOSSettingsRow(
                                        icon: "bolt.fill",
                                        iconColor: palette.accent,
                                        title: L10n.t("Tự ký & Cài luôn khi mở IPA từ app khác", "Auto Quick-Install Shared IPAs", lang: store.language),
                                        palette: palette,
                                        showDivider: false
                                    ) { EmptyView() }
                                }
                                .tint(palette.accent)
                                .padding(.trailing, 14)

                                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 54)

                                Toggle(isOn: $store.autoTriggerITMSPrompt) {
                                    TAppIOSSettingsRow(
                                        icon: "arrow.down.app.fill",
                                        iconColor: Color(tAppHex: 0x0EA5E9),
                                        title: L10n.t("Tự động bật hộp thoại cài đặt iOS", "Auto-Trigger iOS Install Prompt", lang: store.language),
                                        palette: palette,
                                        showDivider: false
                                    ) { EmptyView() }
                                }
                                .tint(palette.accent)
                                .padding(.trailing, 14)

                                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 54)

                                Toggle(isOn: $store.keepAliveEnabled) {
                                    TAppIOSSettingsRow(
                                        icon: "waveform",
                                        iconColor: Color(tAppHex: 0x10B981),
                                        title: L10n.t("Giữ chạy nền khi cài OTA / Tải IPA", "Background Keep-Alive", lang: store.language),
                                        palette: palette,
                                        showDivider: false
                                    ) { EmptyView() }
                                }
                                .tint(palette.accent)
                                .padding(.trailing, 14)

                                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 54)

                                Toggle(isOn: $store.biometricLockEnabled) {
                                    TAppIOSSettingsRow(
                                        icon: "faceid",
                                        iconColor: Color(tAppHex: 0x3D68FF),
                                        title: L10n.t("Khoá ứng dụng bằng Face ID", "Face ID Vault Lock", lang: store.language),
                                        palette: palette,
                                        showDivider: false
                                    ) { EmptyView() }
                                }
                                .tint(palette.accent)
                                .padding(.trailing, 14)

                                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 54)

                                Button {
                                    pickerRequest = DocumentPickerSheetRequest(
                                        allowedTypes: TSignDocumentPicker.certificateFiles,
                                        allowsMultipleSelection: false
                                    ) { urls in
                                        guard let url = urls.first else { return }
                                        let localCopy = TSignDocumentPicker.copyToTempSandbox(url, tempDir: store.tempDir)
                                        let destName = "custom-ota-\(UUID().uuidString).p12"
                                        let dest = store.certsDir.appendingPathComponent(destName)
                                        try? FileManager.default.removeItem(at: dest)
                                        if (try? FileManager.default.moveItem(at: localCopy, to: dest)) != nil {
                                            store.customBackloopP12FileName = destName
                                            alertMessage = L10n.t("Đã cập nhật chứng chỉ TLS OTA mới.", "Updated custom OTA TLS certificate.", lang: store.language)
                                        }
                                    }
                                } label: {
                                    TAppIOSSettingsRow(
                                        icon: "lock.shield.fill",
                                        iconColor: Color(tAppHex: 0x0EA5E9),
                                        title: L10n.t("TLS P12 cho Máy chủ OTA", "Custom OTA Server TLS .p12", lang: store.language),
                                        subtitle: store.customBackloopP12FileName ?? "backloop.dev (Built-in)",
                                        palette: palette,
                                        showDivider: false
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Biểu tượng ứng dụng", "App Icon", lang: store.language),
                            palette: palette
                        ) {
                            HStack(spacing: 10) {
                                iconChoiceButton(title: "Ocean", iconName: nil, previewName: "TSignDefault")
                                iconChoiceButton(title: "Dark", iconName: "TSignDark", previewName: "TSignDark")
                                iconChoiceButton(title: "Porcelain", iconName: "TSignPorcelain", previewName: "TSignPorcelain")
                                iconChoiceButton(title: "Cyan", iconName: "TSignCyan", previewName: "TSignCyan")
                            }
                            .padding(12)
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Sao lưu & Bộ nhớ", "Backup & Storage", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                Button { showStorageManager = true } label: {
                                    TAppIOSSettingsRow(
                                        icon: "internaldrive.fill",
                                        iconColor: Color(tAppHex: 0xF59E0B),
                                        title: L10n.t("Quản lý dung lượng & Đặt lại", "Storage Breakdown & Reset", lang: store.language),
                                        subtitle: ByteCountFormatter.string(fromByteCount: store.totalWorkspaceSize(), countStyle: .file),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)

                                Button {
                                    do {
                                        shareBackupURL = try store.exportWorkspaceBackup()
                                    } catch {
                                        alertMessage = error.localizedDescription
                                    }
                                } label: {
                                    TAppIOSSettingsRow(
                                        icon: "externaldrive.badge.checkmark",
                                        iconColor: palette.accent,
                                        title: L10n.t("Xuất bản sao lưu (.zip)", "Export Workspace Backup (.zip)", lang: store.language),
                                        subtitle: L10n.t("Lưu chứng chỉ, Tweak, nguồn & cấu hình", "Includes certs, tweaks, sources & presets", lang: store.language),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)

                                Button {
                                    let reclaimed = store.clearTempAndDownloadsCache()
                                    let formatted = ByteCountFormatter.string(fromByteCount: reclaimed, countStyle: .file)
                                    alertMessage = L10n.t("Đã dọn \(formatted) bộ nhớ tạm.", "Cleared \(formatted) temporary cache.", lang: store.language)
                                } label: {
                                    TAppIOSSettingsRow(
                                        icon: "trash.fill",
                                        iconColor: palette.danger,
                                        title: L10n.t("Dọn bộ nhớ đệm (Temp & Downloads)", "Clear Temporary Cache", lang: store.language),
                                        palette: palette,
                                        showDivider: false
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle(L10n.t("Cài đặt", "Settings", lang: store.language))
            .navigationBarTitleDisplayMode(.large)
            .sheet(isPresented: $showWiFiSheet) { WiFiUploaderSheet() }
            .sheet(isPresented: $showWebBrowser) { WebSnifferBrowserView() }
            .sheet(isPresented: $showTweakVault) { TweakVaultView() }
            .sheet(isPresented: $showSigningDefaults) { SigningDefaultsSheet() }
            .sheet(isPresented: $showLogs) { ConsoleLogsView() }
            .sheet(isPresented: $showStorageManager) { StorageManagerSheet() }
            .sheet(item: $pickerRequest) { req in
                TSignDocumentPicker(allowedTypes: req.allowedTypes, allowsMultipleSelection: req.allowsMultipleSelection, onPick: req.onPick)
            }
            .sheet(item: Binding(
                get: { shareBackupURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { shareBackupURL = nil } }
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

    private var otaUpdaterSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Cập nhật T-Sign qua OTA", "Self-OTA Auto-Updater", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    TAppIOSIconTile(
                        systemName: updater.availableUpdate != nil ? "arrow.down.circle.fill" : "checkmark.seal.fill",
                        color: updater.availableUpdate != nil ? palette.accent : palette.success,
                        size: 34,
                        cornerRadius: 9
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(updater.availableUpdate != nil
                             ? L10n.t("Có bản mới: T-Sign \(updater.availableUpdate!.tagName)", "Update Ready: \(updater.availableUpdate!.tagName)", lang: store.language)
                             : L10n.t("T-Sign v\(updater.currentVersion)", "T-Sign v\(updater.currentVersion)", lang: store.language))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Text(updater.lastCheckError ?? (updater.lastCheckedDate.map {
                            L10n.t("Kiểm tra lúc ", "Checked ", lang: store.language) + DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short)
                        } ?? L10n.t("Sẵn sàng kiểm tra từ GitHub Releases", "Checks GitHub Releases & OTA feed", lang: store.language)))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()

                    if updater.availableUpdate != nil {
                        Button { updater.showUpdateSheet = true } label: {
                            Text(L10n.t("Cập nhật", "Update", lang: store.language))
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(palette.accent))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            Task { await updater.checkForUpdates(manual: true, store: store) }
                        } label: {
                            if updater.isChecking {
                                ProgressView().tint(palette.accent)
                            } else {
                                Text(L10n.t("Kiểm tra", "Check", lang: store.language))
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(palette.editPillBg))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 54)

                Toggle(isOn: $store.autoCheckUpdates) {
                    Text(L10n.t("Tự động thông báo khi có bản cập nhật mới", "Auto-notify on new releases", lang: store.language))
                        .font(.system(size: 14.5))
                        .foregroundStyle(palette.primaryText)
                }
                .tint(palette.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func iconChoiceButton(title: String, iconName: String?, previewName: String) -> some View {
        let active = store.activeIconName == iconName
        return Button {
            UIApplication.shared.setAlternateIconName(iconName) { err in
                if err == nil {
                    Task { @MainActor in store.activeIconName = iconName }
                }
            }
        } label: {
            VStack(spacing: 7) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let uiImg = UIImage(named: previewName) {
                            Image(uiImage: uiImg)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(palette.accent)
                        }
                    }
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .shadow(color: Color.black.opacity(0.14), radius: 4, y: 2)

                    if active {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white, palette.accent)
                            .offset(x: 4, y: -4)
                    }
                }

                Text(title)
                    .font(.system(size: 11.5, weight: active ? .bold : .medium))
                    .foregroundStyle(active ? palette.accent : palette.primaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(active ? palette.editPillBg : palette.cardSecondary)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct SigningDefaultsSheet: View {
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
                            title: L10n.t("Cài đặt Ký mặc định", "Global Signing Defaults", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                Toggle(L10n.t("Bảo vệ PPQ mặc định", "Enable PPQ Protection by default", lang: store.language), isOn: $store.signingDefaults.ppqProtection)
                                    .tint(palette.accent)
                                    .padding(14)
                                divider
                                Toggle(L10n.t("Bật chia sẻ tệp Files (UIFileSharing)", "Force File Sharing by default", lang: store.language), isOn: $store.signingDefaults.forceFileSharingDefault)
                                    .tint(palette.accent)
                                    .padding(14)
                                divider
                                Toggle(L10n.t("Tương thích Liquid Glass iOS 26", "Liquid Glass Compatibility Default", lang: store.language), isOn: $store.signingDefaults.liquidGlassCompatDefault)
                                    .tint(palette.accent)
                                    .padding(14)
                                divider
                                Toggle(L10n.t("Xoá embedded.mobileprovision mặc định", "Remove Provisioning after Sign", lang: store.language), isOn: $store.signingDefaults.removeProvisioningDefault)
                                    .tint(palette.accent)
                                    .padding(14)
                            }
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Mức nén & Phương thức cài đặt", "Compression & Install Method", lang: store.language),
                            palette: palette
                        ) {
                            VStack(alignment: .leading, spacing: 12) {
                                Picker(L10n.t("Mức nén IPA", "Compression", lang: store.language), selection: $store.signingDefaults.defaultCompression) {
                                    ForEach(ZipCompressionLevel.allCases, id: \.rawValue) { lvl in
                                        Text(lvl.label(store.language)).tag(lvl)
                                    }
                                }
                                .pickerStyle(.menu)

                                Picker(L10n.t("Phương thức cài đặt", "Install Method", lang: store.language), selection: $store.signingDefaults.installMethod) {
                                    ForEach(InstallMethod.allCases, id: \.rawValue) { m in
                                        Text(m.label(store.language)).tag(m)
                                    }
                                }
                                .pickerStyle(.menu)

                                HStack {
                                    Text(L10n.t("Cổng OTA tuỳ chỉnh (0 = tự động)", "Custom OTA Port (0 = Auto)", lang: store.language))
                                        .font(.subheadline)
                                    Spacer()
                                    TextField("0", value: $store.signingDefaults.customOTAPort, format: .number)
                                        .keyboardType(.numberPad)
                                        .multilineTextAlignment(.trailing)
                                        .frame(width: 80)
                                        .padding(6)
                                        .background(palette.cardSecondary)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }
                            .padding(14)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Mặc định Ký", "Signing Defaults", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Xong", "Done", lang: store.language)) { dismiss() }
                }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 14)
    }
}

struct StorageManagerSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss
    @State private var buckets: [WorkspaceStore.StorageBucket] = []
    @State private var confirmResetAll: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        TAppIOSGroupedSection(
                            title: L10n.t("Phân bố dung lượng", "Storage Breakdown", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                ForEach(Array(buckets.enumerated()), id: \.element.id) { idx, b in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(b.name)
                                                .font(.system(size: 14.5, weight: .semibold))
                                                .foregroundStyle(palette.primaryText)
                                            Text(ByteCountFormatter.string(fromByteCount: b.bytes, countStyle: .file))
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                        Spacer()
                                        if b.bytes > 0 {
                                            Button(L10n.t("Dọn", "Clear", lang: store.language)) {
                                                _ = store.clearDirectory(b.url)
                                                buckets = store.storageBreakdown()
                                            }
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(palette.danger)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(palette.danger.opacity(0.14))
                                            .clipShape(Capsule())
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    if idx < buckets.count - 1 {
                                        Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 14)
                                    }
                                }
                            }
                        }

                        Button(role: .destructive) {
                            confirmResetAll = true
                        } label: {
                            Text(L10n.t("Đặt lại toàn bộ dữ liệu T-Sign", "Reset All T-Sign Workspace Data", lang: store.language))
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(palette.danger)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Bộ nhớ & Đặt lại", "Storage & Reset", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
            }
            .onAppear { buckets = store.storageBreakdown() }
            .alert(L10n.t("Xác nhận xoá sạch dữ liệu?", "Confirm Full Reset?", lang: store.language), isPresented: $confirmResetAll) {
                Button(L10n.t("Xoá toàn bộ", "Reset All", lang: store.language), role: .destructive) {
                    store.resetAllData()
                    buckets = store.storageBreakdown()
                }
                Button(L10n.t("Huỷ", "Cancel", lang: store.language), role: .cancel) {}
            }
        }
    }
}

struct WiFiUploaderSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var wifiServer: WiFiUploaderServer
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        VStack(spacing: 12) {
                            TAppIOSStatusDot(active: wifiServer.isRunning, size: 12)

                            Text(wifiServer.isRunning ? wifiServer.serverURLString : L10n.t("Máy chủ đang tắt", "Server Offline", lang: store.language))
                                .font(.system(size: 18, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                                .textSelection(.enabled)

                            Text(L10n.t("Mở địa chỉ trên bằng trình duyệt máy tính cùng Wi-Fi để kéo thả file .ipa, .dylib, .deb vào thẳng T-Sign.", "Open this URL on your desktop browser on the same Wi-Fi to drag & drop .ipa, .dylib, .deb files.", lang: store.language))
                                .font(.system(size: 13))
                                .foregroundStyle(palette.secondaryText)
                                .multilineTextAlignment(.center)

                            if wifiServer.isRunning, let qr = makeQR(wifiServer.serverURLString) {
                                Image(uiImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 170, height: 170)
                                    .padding(10)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }

                            Button {
                                wifiServer.toggle()
                            } label: {
                                Text(wifiServer.isRunning ? L10n.t("Tắt Wi-Fi Uploader", "Stop Server", lang: store.language) : L10n.t("Bật Wi-Fi Uploader", "Start Server", lang: store.language))
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(wifiServer.isRunning ? palette.danger : palette.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(20)
                        .tAppBorderlessCard(palette: palette)

                        if !wifiServer.recentUploads.isEmpty {
                            TAppIOSGroupedSection(title: L10n.t("Vừa nhận", "Recent Uploads", lang: store.language), palette: palette) {
                                VStack(spacing: 0) {
                                    ForEach(Array(wifiServer.recentUploads.enumerated()), id: \.offset) { idx, line in
                                        Text(line)
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(palette.primaryText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(12)
                                        if idx < wifiServer.recentUploads.count - 1 {
                                            Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 12)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Wi-Fi Uploader")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
            }
            .onAppear {
                if !wifiServer.isRunning { wifiServer.start() }
            }
        }
    }

    private func makeQR(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 7, y: 7))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct TweakVaultView: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss
    @State private var pickerRequest: DocumentPickerSheetRequest?

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        if store.tweaks.isEmpty {
                            Text(L10n.t("Chưa có Tweak nào. Chạm + để nhập .dylib hoặc .deb.", "No tweaks yet. Tap + to import .dylib or .deb.", lang: store.language))
                                .font(.system(size: 14))
                                .foregroundStyle(palette.secondaryText)
                                .padding(28)
                                .frame(maxWidth: .infinity)
                                .tAppBorderlessCard(palette: palette)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(store.tweaks.enumerated()), id: \.element.id) { idx, tweak in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(tweak.name)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(palette.primaryText)
                                            Text("\(tweak.kind.rawValue.uppercased()) · \(tweak.formattedSize)")
                                                .font(.system(size: 12).monospacedDigit())
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                        Spacer()
                                        Button { store.deleteTweak(tweak) } label: {
                                            Image(systemName: "trash").foregroundStyle(palette.danger)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(14)
                                    if idx < store.tweaks.count - 1 {
                                        Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 14)
                                    }
                                }
                            }
                            .tAppBorderlessCard(palette: palette)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Kho Tweak", "Tweak Vault", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        pickerRequest = DocumentPickerSheetRequest(
                            allowedTypes: TSignDocumentPicker.allFiles,
                            allowsMultipleSelection: true
                        ) { urls in
                            for url in urls {
                                let localCopy = TSignDocumentPicker.copyToTempSandbox(url, tempDir: store.tempDir)
                                let name = url.lastPathComponent
                                let ext = url.pathExtension.lowercased()
                                let dest = store.tweaksDir.appendingPathComponent(name)
                                try? FileManager.default.removeItem(at: dest)
                                try? FileManager.default.moveItem(at: localCopy, to: dest)
                                let size = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                                let kind: TweakKind = ext == "deb" ? .deb : (ext == "framework" ? .framework : .dylib)
                                store.tweaks.insert(TweakItem(name: name, fileName: name, kind: kind, fileSize: size), at: 0)
                                store.saveTweaks()
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $pickerRequest) { req in
                TSignDocumentPicker(allowedTypes: req.allowedTypes, allowsMultipleSelection: req.allowsMultipleSelection, onPick: req.onPick)
            }
        }
    }
}

struct ConsoleLogsView: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss
    @State private var shareLogURL: URL?

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(store.logs) { log in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(log.category)
                                        .font(.system(size: 11.5, weight: .bold))
                                        .foregroundStyle(colorFor(log.level))
                                    Spacer()
                                    Text(log.timestamp, style: .time)
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(palette.secondaryText)
                                }
                                Text(log.message)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.primaryText)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Nhật ký Ký", "Console Logs", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if FileManager.default.fileExists(atPath: store.logFileURL.path) {
                            Button { shareLogURL = store.logFileURL } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        Button(L10n.t("Xoá", "Clear", lang: store.language)) { store.clearLogs() }
                    }
                }
            }
            .sheet(item: Binding(
                get: { shareLogURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { shareLogURL = nil } }
            )) { wrapper in
                ActivityShareSheet(items: [wrapper.url])
            }
        }
    }

    private func colorFor(_ level: ConsoleLogEntry.Level) -> Color {
        switch level {
        case .info: return palette.accent
        case .success: return palette.success
        case .warning: return palette.warning
        case .error: return palette.danger
        }
    }
}
