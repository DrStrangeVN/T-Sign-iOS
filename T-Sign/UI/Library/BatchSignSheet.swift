// language: Swift, file: BatchSignSheet.swift, target: iOS 17+ / Swift 5.9

import CoreImage.CIFilterBuiltins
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
    @State private var completedCount: Int = 0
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
                            title: L10n.t("Tuỳ chọn chung", "Shared Options", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                Toggle(L10n.t("Ký Ad-Hoc", "Ad-Hoc Sign", lang: store.language), isOn: $adHoc)
                                    .tint(palette.accent)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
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
        Task {
            for item in items {
                statusLine = item.displayName
                var opts = SigningOptions()
                opts.adHocSign = adHoc
                opts.removeWatchApp = removeWatch
                opts.enableFileSharing = enableFileSharing
                opts.ppqRandomSuffix = ppqSuffix
                _ = try? await signer.signIPA(item: item, certificate: cert, options: opts, store: store)
                completedCount += 1
            }
            isRunning = false
            dismiss()
            onComplete()
        }
    }
}

struct IPAInspectorSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let item: LocalIPAItem
    @State private var hasAutoTriggeredITMS: Bool = false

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
                                kv("Tên ứng dụng", item.displayName)
                                divider
                                kv("Bundle ID", item.bundleIdentifier)
                                divider
                                kv("Phiên bản", item.version)
                                divider
                                kv("Min iOS", item.minOSVersion ?? "—")
                                divider
                                kv("Dung lượng", item.formattedSize)
                                divider
                                kv("Watch / PlugIns", "\(item.hasWatchApp ? "Có Watch" : "Không") · \(item.pluginCount) PlugIns")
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
    @State private var hasAutoTriggeredITMS: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        VStack(spacing: 12) {
                            AsyncAppIconView(urlString: nil, localURL: store.iconURL(for: item), fallbackName: item.displayName, size: 72, cornerRadius: 18)

                            Text(item.displayName)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(palette.primaryText)

                            Text(stateLabel)
                                .font(.system(size: 14))
                                .foregroundStyle(palette.secondaryText)
                                .multilineTextAlignment(.center)

                            if case .streamingIPA(let progress, let sent, let total) = otaServer.state {
                                ProgressView(value: progress)
                                    .tint(palette.accent)
                                Text("\(Int(progress * 100))% · \(ByteCountFormatter.string(fromByteCount: sent, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                                    .font(.system(size: 12.5).monospacedDigit())
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity)
                        .tAppBorderlessCard(palette: palette)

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

                        if let lanURL = otaServer.lanInstallURL, let qr = makeQRCode(from: lanURL.absoluteString) {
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
            .navigationTitle(L10n.t("Cài đặt OTA Cục bộ", "Local HTTPS OTA", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) {
                        otaServer.stop()
                        dismiss()
                    }
                }
            }
            .onAppear {
                hasAutoTriggeredITMS = false
                try? otaServer.start(for: item, store: store)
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

    private var stateLabel: String {
        switch otaServer.state {
        case .idle, .starting:
            return L10n.t("Đang khởi động máy chủ TLS cục bộ...", "Starting local TLS server...", lang: store.language)
        case .servingManifest:
            return L10n.t("Máy chủ sẵn sàng. Chạm nút bên dưới để xác nhận cài đặt iOS.", "Server ready. Tap below to trigger iOS install prompt.", lang: store.language)
        case .streamingIPA:
            return L10n.t("Đang truyền gói IPA vào hệ thống...", "Streaming IPA payload to iOS...", lang: store.language)
        case .installingPrompted:
            return L10n.t("Đã gửi xong IPA! Kiểm tra màn hình chính để xem tiến trình.", "Payload delivered! Check your Home Screen.", lang: store.language)
        case .failed(let msg):
            return msg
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
