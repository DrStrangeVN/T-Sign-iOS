// language: Swift, file: BatchSignSheet.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct BatchSignSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var signer: TSignEngine
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let items: [LocalIPAItem]
    let onComplete: () -> Void

    @State private var selectedCertID: UUID?
    @State private var adHoc: Bool = false
    @State private var removeWatch: Bool = true
    @State private var enableFileSharing: Bool = true
    @State private var ppqSuffix: Bool = false
    @State private var fixupARM64e: Bool = true
    @State private var completedCount: Int = 0
    @State private var failedNames: [String] = []
    @State private var isRunning: Bool = false
    @State private var statusLine: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TAppIOSGroupedSection(
                            title: L10n.t("Danh sách ký hàng loạt (\(items.count))", "Batch Queue (\(items.count))", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, app in
                                    HStack {
                                        Text(app.displayName)
                                            .font(.system(size: 14.5, weight: .medium))
                                            .foregroundStyle(palette.primaryText)
                                        Spacer()
                                        Text("v\(app.version)")
                                            .font(.system(size: 12).monospacedDigit())
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    if idx < items.count - 1 {
                                        Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                                    }
                                }
                            }
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Chứng chỉ & Tuỳ chọn chung", "Certificate & Shared Options", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                Toggle(L10n.t("Ký Ad-Hoc", "Ad-Hoc Sign", lang: store.language), isOn: $adHoc)
                                    .tint(palette.accent)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
                                if !adHoc && !store.certificates.isEmpty {
                                    Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                                    Picker(L10n.t("Chứng chỉ", "Certificate", lang: store.language), selection: $selectedCertID) {
                                        ForEach(store.certificates) { cert in
                                            Text("\(cert.name) (\(cert.profileType))").tag(Optional(cert.id))
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
                                }
                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                                Toggle(L10n.t("Bật Files App Sharing", "Enable File Sharing", lang: store.language), isOn: $enableFileSharing)
                                    .tint(palette.accent)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                                Toggle(L10n.t("Gỡ Watch App", "Remove Watch App", lang: store.language), isOn: $removeWatch)
                                    .tint(palette.accent)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                                Toggle(L10n.t("Thêm hậu tố PPQ ngẫu nhiên", "Append PPQ Random Suffix", lang: store.language), isOn: $ppqSuffix)
                                    .tint(palette.accent)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                                Toggle(L10n.t("Sửa lỗi slice arm64e (iOS 26+)", "Fixup arm64e Slices (iOS 26+)", lang: store.language), isOn: $fixupARM64e)
                                    .tint(palette.accent)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
                            }
                        }

                        if isRunning {
                            VStack(alignment: .leading, spacing: 8) {
                                ProgressView(value: Double(completedCount), total: Double(max(1, items.count)))
                                    .tint(palette.accent)
                                Text("\(completedCount)/\(items.count) · \(statusLine)")
                                    .font(.system(size: 13).monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .padding(14)
                            .tAppBorderlessCard(palette: palette)
                        }

                        if !failedNames.isEmpty {
                            Text(L10n.t("Lỗi: \(failedNames.joined(separator: ", "))", "Failed: \(failedNames.joined(separator: ", "))", lang: store.language))
                                .font(.caption)
                                .foregroundStyle(palette.danger)
                        }

                        Button {
                            runBatch()
                        } label: {
                            Text(L10n.t("Bắt đầu ký hàng loạt", "Run Batch Sign", lang: store.language))
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(palette.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(isRunning)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Ký hàng loạt", "Batch Signing", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
            }
            .onAppear {
                selectedCertID = store.selectedCertificateID ?? store.certificates.first?.id
                adHoc = (selectedCertID == nil)
            }
        }
    }

    private func runBatch() {
        let cert = store.certificates.first(where: { $0.id == selectedCertID })
        isRunning = true
        completedCount = 0
        failedNames = []
        Task {
            for item in items {
                statusLine = item.displayName
                var opts = SigningOptions.fromDefaults(store.signingDefaults)
                opts.adHocSign = adHoc
                opts.signingMode = adHoc ? .adHoc : .certificate
                opts.removeWatchApp = removeWatch
                opts.enableFileSharing = enableFileSharing
                opts.ppqRandomSuffix = ppqSuffix
                opts.fixupARM64eSlices = fixupARM64e
                do {
                    _ = try await signer.signIPA(item: item, certificate: cert, options: opts, store: store)
                } catch {
                    failedNames.append(item.displayName)
                }
                completedCount += 1
            }
            isRunning = false
            if failedNames.isEmpty {
                dismiss()
                onComplete()
            }
        }
    }
}

/// Sequential Bulk OTA Installer Queue (inspired by KSign v1.6) for installing multiple signed apps rapidly.
struct BulkInstallSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var otaServer: LocalOTAServer
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.openURL) var openURL
    @Environment(\.dismiss) var dismiss

    let items: [LocalIPAItem]

    @State private var currentIndex: Int = 0
    @State private var deliveredIDs: Set<UUID> = []
    @State private var safariURL: URL?

    private var currentItem: LocalIPAItem? {
        guard currentIndex >= 0, currentIndex < items.count else { return nil }
        return items[currentIndex]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        if let item = currentItem {
                            VStack(spacing: 12) {
                                AsyncAppIconView(urlString: nil, localURL: store.iconURL(for: item), fallbackName: item.displayName, size: 68, cornerRadius: 16)
                                Text("\(currentIndex + 1)/\(items.count) · \(item.displayName)")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(palette.primaryText)
                                Text("v\(item.version) · \(item.formattedSize)")
                                    .font(.system(size: 12.5).monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)

                                if case .streamingIPA(let p, let sent, let total) = otaServer.state {
                                    ProgressView(value: p).tint(palette.accent)
                                    Text("\(Int(p * 100))% · \(ByteCountFormatter.string(fromByteCount: sent, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(palette.accent)
                                } else if case .installingPrompted = otaServer.state {
                                    Label(L10n.t("Đã gửi xong IPA này!", "Delivered this IPA!", lang: store.language), systemImage: "checkmark.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.success)
                                }
                            }
                            .padding(18)
                            .frame(maxWidth: .infinity)
                            .tAppBorderlessCard(palette: palette)

                            HStack(spacing: 10) {
                                if let itms = otaServer.itmsURL {
                                    Button {
                                        openURL(itms)
                                    } label: {
                                        Label(L10n.t("Cài ứng dụng này", "Install Current", lang: store.language), systemImage: "arrow.down.app.fill")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 13)
                                            .background(palette.accent)
                                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                                if let page = otaServer.installPageURL {
                                    Button {
                                        safariURL = page
                                    } label: {
                                        Image(systemName: "safari.fill")
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundStyle(palette.accent)
                                            .frame(width: 48, height: 48)
                                            .background(palette.editPillBg)
                                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if currentIndex < items.count - 1 {
                                Button {
                                    currentIndex += 1
                                    startCurrent()
                                } label: {
                                    Label(L10n.t("Chuyển sang ứng dụng tiếp theo", "Next App in Queue", lang: store.language), systemImage: "forward.fill")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(palette.primaryText)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .tAppBorderlessCard(palette: palette, cornerRadius: 13)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Hàng đợi cài đặt (\(items.count))", "Install Queue (\(items.count))", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, app in
                                    Button {
                                        currentIndex = idx
                                        startCurrent()
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: deliveredIDs.contains(app.id) ? "checkmark.circle.fill" : (idx == currentIndex ? "arrow.right.circle.fill" : "circle"))
                                                .foregroundStyle(deliveredIDs.contains(app.id) ? palette.success : (idx == currentIndex ? palette.accent : palette.secondaryText))
                                            Text(app.displayName)
                                                .font(.system(size: 14.5, weight: idx == currentIndex ? .semibold : .regular))
                                                .foregroundStyle(palette.primaryText)
                                            Spacer()
                                            Text("v\(app.version)")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                    }
                                    .buttonStyle(.plain)
                                    if idx < items.count - 1 {
                                        Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 40)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Cài hàng loạt", "Bulk Install", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) {
                        otaServer.stopIfNotStreaming()
                        dismiss()
                    }
                }
            }
            .onAppear { startCurrent() }
            .onChange(of: otaServer.state) { _, st in
                if case .installingPrompted = st, let item = currentItem {
                    deliveredIDs.insert(item.id)
                }
            }
            .onDisappear { otaServer.stopIfNotStreaming() }
            .sheet(item: Binding(
                get: { safariURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { safariURL = nil } }
            )) { wrapper in
                SafariSheetView(url: wrapper.url).ignoresSafeArea()
            }
        }
    }

    private func startCurrent() {
        guard let item = currentItem else { return }
        try? otaServer.start(for: item, store: store)
    }
}

struct IPAInspectorSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let item: LocalIPAItem

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TAppIOSGroupedSection(
                            title: L10n.t("Thông số gói IPA", "Package Details", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                kv(L10n.t("Tên ứng dụng", "App Name", lang: store.language), item.displayName)
                                divider
                                kv("Bundle ID", item.bundleIdentifier)
                                divider
                                kv(L10n.t("Phiên bản", "Version", lang: store.language), item.version)
                                divider
                                kv("Min iOS", item.minOSVersion ?? "—")
                                divider
                                kv(L10n.t("Dung lượng", "File Size", lang: store.language), item.formattedSize)
                                divider
                                kv("Watch / PlugIns", "\(item.hasWatchApp ? "Có Watch" : "Không") · \(item.pluginCount) PlugIns")
                                if let certName = item.signedWithCertName {
                                    divider
                                    kv(
                                        item.isSigned
                                            ? L10n.t("Ký bởi", "Signed With", lang: store.language)
                                            : L10n.t("Trạng thái", "Status", lang: store.language),
                                        certName
                                    )
                                }
                                if !item.injectedTweaks.isEmpty {
                                    divider
                                    kv("Tweaks", item.injectedTweaks.joined(separator: ", "))
                                }
                                if let sha = item.sha256 {
                                    divider
                                    kv("SHA-256", sha)
                                }
                            }
                        }

                        TAppIOSGroupedSection(
                            title: "Mach-O Load Commands (\(item.dylibs.count))",
                            palette: palette
                        ) {
                            if item.dylibs.isEmpty {
                                Text(L10n.t("Không phát hiện dylib nhúng thêm", "No injected load dylibs detected", lang: store.language))
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.secondaryText)
                                    .padding(14)
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(Array(item.dylibs.enumerated()), id: \.offset) { idx, dl in
                                        Text(dl)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(palette.primaryText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 9)
                                        if idx < item.dylibs.count - 1 { divider }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(item.displayName)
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

    private func kv(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(k)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
            Text(v)
                .font(.system(size: 13.5, design: .monospaced))
                .foregroundStyle(palette.primaryText)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct OTAInstallSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var otaServer: LocalOTAServer
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.openURL) var openURL
    @Environment(\.dismiss) var dismiss

    let item: LocalIPAItem
    @State private var selectedMode: OTAServerMode = .semiLocal
    @State private var hasHydratedMode: Bool = false
    @State private var hasAutoTriggeredITMS: Bool = false
    @State private var safariInstallURL: URL?
    @State private var shareIPAURL: URL?
    @State private var showTraceLog: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        VStack(spacing: 12) {
                            AsyncAppIconView(urlString: nil, localURL: store.iconURL(for: item), fallbackName: item.displayName, size: 72, cornerRadius: 18)

                            Text(item.displayName)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(palette.primaryText)

                            Text(stateLabel)
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.secondaryText)
                                .multilineTextAlignment(.center)

                            if case .streamingIPA(let progress, let sent, let total) = otaServer.state {
                                ProgressView(value: progress)
                                    .tint(palette.accent)
                                Text("\(Int(progress * 100))% · \(ByteCountFormatter.string(fromByteCount: sent, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                                    .font(.system(size: 12.5).monospacedDigit())
                                    .foregroundStyle(palette.accent)
                            }

                            if let warning = otaServer.tlsWarningMessage {
                                Text(warning)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.warning)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity)
                        .tAppBorderlessCard(palette: palette)

                        VStack(alignment: .leading, spacing: 8) {
                            Picker("", selection: $selectedMode) {
                                ForEach(OTAServerMode.allCases, id: \.rawValue) { mode in
                                    Text(mode.shortLabel(store.language)).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: selectedMode) { _, next in
                                guard hasHydratedMode else { return }
                                store.signingDefaults.otaServerMode = next
                                hasAutoTriggeredITMS = false
                                do {
                                    try otaServer.start(for: item, mode: next, store: store)
                                } catch {
                                    otaServer.state = .failed(error.localizedDescription)
                                }
                            }

                            Text(selectedMode == .semiLocal
                                 ? L10n.t("Semi-Local HTTP truyền IPA trực tiếp qua 127.0.0.1 — ổn định nhất, không cần SSL cục bộ.", "Semi-Local HTTP streams IPA locally via 127.0.0.1 — no local SSL expiry issues.", lang: store.language)
                                 : L10n.t("Local HTTPS phát trực tiếp manifest.plist và IPA bằng chứng chỉ TLS cục bộ.", "Local HTTPS serves both manifest.plist and IPA using local TLS cert.", lang: store.language))
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .padding(14)
                        .tAppBorderlessCard(palette: palette, cornerRadius: 16)

                        VStack(spacing: 10) {
                            if let itmsURL = otaServer.itmsURL {
                                Button {
                                    openURL(itmsURL)
                                } label: {
                                    Label(L10n.t("Cài đặt lên thiết bị này", "Install on This Device", lang: store.language), systemImage: "arrow.down.app.fill")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 14)
                                        .background(palette.accent)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }

                            HStack(spacing: 10) {
                                if let pageURL = otaServer.installPageURL {
                                    Button {
                                        safariInstallURL = pageURL
                                    } label: {
                                        Label(L10n.t("Mở qua Safari nội bộ", "In-App Safari", lang: store.language), systemImage: "safari.fill")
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
                                    shareIPAURL = store.ipaURL(for: item)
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

                        if !otaServer.requestEvents.isEmpty {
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
                                }
                            }
                            .padding(14)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
                        }

                        if let lanURL = otaServer.lanInstallURL, let qr = QRCodeGenerator.shared.image(for: lanURL.absoluteString) {
                            VStack(spacing: 10) {
                                Text(L10n.t("Cài sang iPhone / iPad khác qua Wi-Fi", "Install on Another Device (QR)", lang: store.language))
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)

                                Image(uiImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 180, height: 180)
                                    .padding(10)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                                Text(lanURL.absoluteString)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity)
                            .tAppBorderlessCard(palette: palette)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Cài đặt OTA Cục bộ", "Local OTA Installer", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) {
                        otaServer.stopIfNotStreaming()
                        dismiss()
                    }
                }
            }
            .onAppear {
                selectedMode = store.signingDefaults.otaServerMode
                hasHydratedMode = true
                hasAutoTriggeredITMS = false
                do {
                    try otaServer.start(for: item, mode: selectedMode, store: store)
                } catch {
                    otaServer.state = .failed(error.localizedDescription)
                }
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

    private var stateLabel: String {
        switch otaServer.state {
        case .idle, .starting:
            return L10n.t("Đang khởi động máy chủ OTA cục bộ...", "Starting local OTA server...", lang: store.language)
        case .servingManifest:
            return L10n.t("Máy chủ sẵn sàng. Chạm nút bên dưới hoặc 'Mở qua Safari nội bộ' nếu hộp thoại cài đặt chưa tự hiện.", "Server ready. Tap below or 'In-App Safari' if the iOS install prompt didn't appear.", lang: store.language)
        case .streamingIPA:
            return L10n.t("Đang truyền gói IPA vào hệ thống...", "Streaming IPA payload to iOS...", lang: store.language)
        case .installingPrompted:
            return L10n.t("Đã gửi xong IPA! Kiểm tra màn hình chính để xem tiến trình.", "Payload delivered! Check your Home Screen.", lang: store.language)
        case .failed(let msg):
            return msg
        }
    }
}
