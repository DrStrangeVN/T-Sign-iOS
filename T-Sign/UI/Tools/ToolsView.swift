// language: Swift, file: ToolsView.swift, target: iOS 17+ / Swift 5.9

import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

struct ToolsView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var wifiServer: WiFiUploaderServer
    @Environment(\.tAppIOSPalette) var palette

    @State private var showWiFiSheet: Bool = false
    @State private var showTweakVault: Bool = false
    @State private var showFileManager: Bool = false
    @State private var showLogs: Bool = false
    @State private var shareBackupURL: URL?
    @State private var alertMessage: String?

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        headerRow

                        LazyVGrid(columns: columns, spacing: 12) {
                            Button { showWiFiSheet = true } label: {
                                TAppIOSBentoShortcutCard(
                                    title: "Wi-Fi Uploader",
                                    subtitle: wifiServer.isRunning ? wifiServer.serverURLString : L10n.t("Đang tắt", "Offline", lang: store.language),
                                    statusActive: wifiServer.isRunning,
                                    palette: palette
                                ) {
                                    BentoSolidVectorGlyph(
                                        systemName: "wifi",
                                        topColor: palette.accent,
                                        bottomColor: palette.accent.opacity(0.75)
                                    )
                                }
                            }
                            .buttonStyle(.plain)

                            Button { showTweakVault = true } label: {
                                TAppIOSBentoShortcutCard(
                                    title: L10n.t("Kho Tweak", "Tweak Vault", lang: store.language),
                                    subtitle: "\(store.tweaks.count) .dylib/.deb",
                                    statusActive: !store.tweaks.isEmpty,
                                    palette: palette
                                ) {
                                    BentoSolidVectorGlyph(
                                        systemName: "puzzlepiece.extension.fill",
                                        topColor: Color(tAppHex: 0x3D68FF),
                                        bottomColor: Color(tAppHex: 0x254EDB)
                                    )
                                }
                            }
                            .buttonStyle(.plain)

                            Button { showFileManager = true } label: {
                                TAppIOSBentoShortcutCard(
                                    title: L10n.t("Quản lý Tệp", "File Manager", lang: store.language),
                                    subtitle: ByteCountFormatter.string(fromByteCount: store.totalWorkspaceSize(), countStyle: .file),
                                    statusActive: nil,
                                    palette: palette
                                ) {
                                    BentoSolidVectorGlyph(
                                        systemName: "folder.fill",
                                        topColor: Color(tAppHex: 0xF59E0B),
                                        bottomColor: Color(tAppHex: 0xD97706)
                                    )
                                }
                            }
                            .buttonStyle(.plain)

                            Button { showLogs = true } label: {
                                TAppIOSBentoShortcutCard(
                                    title: L10n.t("Nhật ký Ký", "Console Logs", lang: store.language),
                                    subtitle: "\(store.logs.count) " + L10n.t("mục", "events", lang: store.language),
                                    statusActive: nil,
                                    palette: palette
                                ) {
                                    BentoSolidVectorGlyph(
                                        systemName: "terminal.fill",
                                        topColor: Color(tAppHex: 0x10B981),
                                        bottomColor: Color(tAppHex: 0x059669)
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Giao diện & Ngôn ngữ", "Appearance & Language", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 10) {
                                TAppIOSThemeQuickStrip(selection: $store.themeStyle, language: store.language, palette: palette)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 8)

                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 56)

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

                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 56)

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

                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 56)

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
                            }
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Biểu tượng ứng dụng", "App Icon", lang: store.language),
                            palette: palette
                        ) {
                            HStack(spacing: 10) {
                                iconChoiceButton(title: "Obsidian", iconName: nil)
                                iconChoiceButton(title: "OLED", iconName: "TSignDark")
                                iconChoiceButton(title: "Porcelain", iconName: "TSignPorcelain")
                                iconChoiceButton(title: "Cyan", iconName: "TSignCyan")
                            }
                            .padding(12)
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Sao lưu & Dọn dẹp", "Backup & Maintenance", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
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
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showWiFiSheet) { WiFiUploaderSheet() }
            .sheet(isPresented: $showTweakVault) { TweakVaultView() }
            .sheet(isPresented: $showFileManager) { FileManagerView() }
            .sheet(isPresented: $showLogs) { ConsoleLogsView() }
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

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.t("Công cụ", "Tools & Settings", lang: store.language))
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(palette.primaryText)
            Text("T-Sign v1.0.0 · Zsign + OpenSSL + Local TLS OTA")
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryText)
        }
    }

    private func iconChoiceButton(title: String, iconName: String?) -> some View {
        let active = store.activeIconName == iconName
        return Button {
            UIApplication.shared.setAlternateIconName(iconName) { err in
                if err == nil {
                    Task { @MainActor in store.activeIconName = iconName }
                }
            }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .bold : .medium))
                .foregroundStyle(active ? .white : palette.primaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(active ? palette.accent : palette.cardSecondary)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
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
                                            Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 12)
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
    @State private var showImporter: Bool = false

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
                                        Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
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
                    Button { showImporter = true } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { res in
                if case .success(let urls) = res {
                    for url in urls {
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        let name = url.lastPathComponent
                        let ext = url.pathExtension.lowercased()
                        let dest = store.tweaksDir.appendingPathComponent(name)
                        try? FileManager.default.removeItem(at: dest)
                        try? FileManager.default.copyItem(at: url, to: dest)
                        let size = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        let kind: TweakKind = ext == "deb" ? .deb : (ext == "framework" ? .framework : .dylib)
                        store.tweaks.insert(TweakItem(name: name, fileName: name, kind: kind, fileSize: size), at: 0)
                        store.saveTweaks()
                    }
                }
            }
        }
    }
}

struct FileManagerView: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    @State private var currentDir: URL?
    @State private var entries: [URL] = []
    @State private var plistTarget: URL?
    @State private var hashInfo: String?

    private var activeDir: URL { currentDir ?? store.rootDir }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element) { idx, url in
                            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

                            Button {
                                if isDir {
                                    currentDir = url
                                    reload()
                                } else if url.pathExtension.lowercased() == "plist" {
                                    plistTarget = url
                                } else {
                                    let sha = ArchiveAndDebTool.sha256Hex(of: url) ?? "—"
                                    let md5 = ArchiveAndDebTool.md5Hex(of: url) ?? "—"
                                    hashInfo = "\(url.lastPathComponent)\n\nSHA-256:\n\(sha)\n\nMD5:\n\(md5)"
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: isDir ? "folder.fill" : "doc.fill")
                                        .foregroundStyle(isDir ? Color(tAppHex: 0xF59E0B) : palette.accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(url.lastPathComponent)
                                            .font(.system(size: 14.5, weight: .medium))
                                            .foregroundStyle(palette.primaryText)
                                        if !isDir {
                                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                                .font(.system(size: 11.5).monospacedDigit())
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                    }
                                    Spacer()
                                    if isDir { TAppIOSChevronCircle(palette: palette) }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                            .buttonStyle(.plain)

                            if idx < entries.count - 1 {
                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 40)
                            }
                        }
                    }
                    .tAppBorderlessCard(palette: palette)
                    .padding(16)
                }
            }
            .navigationTitle(activeDir.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if activeDir.standardizedFileURL != store.rootDir.standardizedFileURL {
                        Button(L10n.t("Quay lại", "Back", lang: store.language)) {
                            currentDir = activeDir.deletingLastPathComponent()
                            reload()
                        }
                    } else {
                        Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                    }
                }
            }
            .onAppear { reload() }
            .sheet(item: Binding(
                get: { plistTarget.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { plistTarget = nil } }
            )) { wrapper in
                PlistViewerView(url: wrapper.url)
            }
            .alert(L10n.t("Mã kiểm tra tệp", "File Checksum", lang: store.language), isPresented: Binding(get: { hashInfo != nil }, set: { if !$0 { hashInfo = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(hashInfo ?? "")
            }
        }
    }

    private func reload() {
        let items = (try? FileManager.default.contentsOfDirectory(at: activeDir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey])) ?? []
        entries = items.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }
}

struct PlistViewerView: View {
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss
    let url: URL
    @State private var formattedText: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView {
                    Text(formattedText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .tAppBorderlessCard(palette: palette)
                        .padding(16)
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if let data = try? Data(contentsOf: url),
                   let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                   let xmlData = try? PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0),
                   let str = String(data: xmlData, encoding: .utf8) {
                    formattedText = str
                } else {
                    formattedText = (try? String(contentsOf: url)) ?? "Cannot decode plist."
                }
            }
        }
    }
}

struct ConsoleLogsView: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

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
                    Button(L10n.t("Xoá", "Clear", lang: store.language)) { store.clearLogs() }
                }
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
