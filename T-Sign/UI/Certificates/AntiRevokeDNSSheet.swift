// language: Swift, file: AntiRevokeDNSSheet.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct AntiRevokeDNSSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    @StateObject private var profileServer = MobileConfigInstallServer.shared

    @State private var selectedProvider: AntiRevokeDNSProvider = .localBlackhole
    @State private var customEndpointOrID: String = ""
    @State private var blockedDomainsText: String = AntiRevokeDNSGenerator.defaultBlockedDomains.joined(separator: "\n")
    @State private var isInstalling: Bool = false
    @State private var shareConfigURL: URL?
    @State private var statusMessage: String?

    private var parsedDomains: [String] {
        blockedDomainsText
            .components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ",; ")))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0.contains(".") }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerBanner

                        TAppIOSGroupedSection(
                            title: L10n.t("Chế độ DNS bảo vệ", "DNS Protection Mode", lang: store.language),
                            palette: palette
                        ) {
                            VStack(spacing: 0) {
                                ForEach(Array(AntiRevokeDNSProvider.allCases.enumerated()), id: \.element.id) { idx, provider in
                                    Button {
                                        TSignHaptics.selection()
                                        selectedProvider = provider
                                    } label: {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 2.5) {
                                                Text(provider.displayName)
                                                    .font(.system(size: 14.5, weight: .semibold))
                                                    .foregroundStyle(palette.primaryText)
                                                Text(provider.subtitle)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(palette.secondaryText)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            Spacer()
                                            Image(systemName: selectedProvider == provider ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 20))
                                                .foregroundStyle(selectedProvider == provider ? palette.accent : palette.secondaryText)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if idx < AntiRevokeDNSProvider.allCases.count - 1 {
                                        Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 14)
                                    }
                                }
                            }
                        }

                        if selectedProvider == .nextdns || selectedProvider == .custom {
                            TAppIOSGroupedSection(
                                title: selectedProvider == .nextdns
                                    ? L10n.t("NextDNS Configuration ID", "NextDNS Configuration ID", lang: store.language)
                                    : L10n.t("Máy chủ DoH HTTPS tuỳ chỉnh", "Custom DoH HTTPS Endpoint", lang: store.language),
                                palette: palette
                            ) {
                                TextField(
                                    selectedProvider == .nextdns ? "vd: a1b2c3" : "https://dns.example.com/dns-query",
                                    text: $customEndpointOrID
                                )
                                .font(.system(size: 14, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(12)
                            }
                        }

                        if selectedProvider == .localBlackhole {
                            TAppIOSGroupedSection(
                                title: L10n.t("Tên miền Apple OCSP/PPQ bị chặn (\(parsedDomains.count))", "Blocked Apple OCSP/PPQ Domains (\(parsedDomains.count))", lang: store.language),
                                subtitle: L10n.t("Mỗi dòng 1 tên miền. Chỉ các tên miền này bị chặn cục bộ; mọi web/ứng dụng khác dùng mạng gốc bình thường.", "One domain per line. Only these domains are sinkholed locally; all other traffic uses native ISP DNS.", lang: store.language),
                                palette: palette
                            ) {
                                VStack(alignment: .trailing, spacing: 8) {
                                    TextEditor(text: $blockedDomainsText)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .foregroundStyle(palette.primaryText)
                                        .scrollContentBackground(.hidden)
                                        .frame(minHeight: 150)
                                        .padding(10)
                                        .background(palette.cardSecondary)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                    Button(L10n.t("Khôi phục danh sách mặc định", "Reset Defaults", lang: store.language)) {
                                        blockedDomainsText = AntiRevokeDNSGenerator.defaultBlockedDomains.joined(separator: "\n")
                                    }
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                }
                                .padding(12)
                            }
                        }

                        if let statusMessage {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "info.circle.fill")
                                    .foregroundStyle(palette.accent)
                                Text(statusMessage)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.primaryText)
                            }
                            .padding(14)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                        }

                        VStack(spacing: 10) {
                            Button {
                                installProfileViaSafari()
                            } label: {
                                HStack(spacing: 8) {
                                    if isInstalling {
                                        ProgressView().tint(.white)
                                    } else {
                                        Image(systemName: "shield.checkered")
                                    }
                                    Text(L10n.t("Cài Hồ Sơ DNS 1 Chạm (Safari)", "1-Tap Install DNS Profile (Safari)", lang: store.language))
                                        .font(.system(size: 15.5, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(palette.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(isInstalling)

                            Button {
                                exportProfileFile()
                            } label: {
                                Label(L10n.t("Xuất tệp .mobileconfig", "Export .mobileconfig File", lang: store.language), systemImage: "square.and.arrow.up")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(palette.editPillBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Hướng dẫn kích hoạt trên iOS", "Activation Steps on iOS", lang: store.language),
                            palette: palette
                        ) {
                            VStack(alignment: .leading, spacing: 8) {
                                stepRow("1", L10n.t("Chạm 'Cài Hồ Sơ DNS 1 Chạm' → chọn Cho phép trên Safari.", "Tap '1-Tap Install DNS Profile' → tap Allow in Safari.", lang: store.language))
                                stepRow("2", L10n.t("Mở Cài đặt iPhone → Đã tải về hồ sơ → Cài đặt.", "Open iOS Settings → Profile Downloaded → Install.", lang: store.language))
                                stepRow("3", L10n.t("Kiểm tra tại Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị → DNS.", "Verify under Settings → General → VPN & Device Management → DNS.", lang: store.language))
                            }
                            .padding(14)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("DNS Chống Thu Hồi", "Anti-Revoke DNS", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Done", lang: store.language)) {
                        dismiss()
                    }
                }
            }
            .onDisappear {
                profileServer.stop()
            }
            .sheet(item: Binding(
                get: { shareConfigURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { shareConfigURL = nil } }
            )) { wrapper in
                ActivityShareSheet(items: [wrapper.url])
            }
        }
    }

    private var headerBanner: some View {
        HStack(spacing: 12) {
            BentoSolidVectorGlyph(
                systemName: "shield.lefthalf.filled.badge.checkmark",
                topColor: Color(tAppHex: 0x10B981),
                bottomColor: Color(tAppHex: 0x06B6D4)
            )
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("Bảo vệ Chứng chỉ Enterprise / Dev", "Protect Sideload Certificates", lang: store.language))
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Text(L10n.t("Tạo hồ sơ Apple .mobileconfig chuẩn không cần VPN chạy nền.", "Generates a native Apple .mobileconfig profile — zero VPN battery drain.", lang: store.language))
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .padding(14)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }

    private func stepRow(_ num: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(num)
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(palette.accent))
            Text(text)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.primaryText)
        }
    }

    private func installProfileViaSafari() {
        isInstalling = true
        TSignHaptics.medium()
        Task {
            defer { isInstalling = false }
            do {
                let data = try AntiRevokeDNSGenerator.generateProfileData(
                    provider: selectedProvider,
                    customEndpointOrID: customEndpointOrID,
                    blockedDomains: parsedDomains
                )
                let url = try await profileServer.serve(profileData: data)
                statusMessage = L10n.t(
                    "Đang mở Safari để tải hồ sơ DNS (\(selectedProvider.displayName)). Sau khi chọn Cho phép, vào Cài đặt → Đã tải về hồ sơ.",
                    "Opening Safari to download DNS profile (\(selectedProvider.displayName)). Tap Allow, then open Settings → Profile Downloaded.",
                    lang: store.language
                )
                store.appendLog("DNS", "Đã khởi chạy máy chủ cài hồ sơ Anti-Revoke DNS (\(selectedProvider.rawValue))", level: .success)
                await UIApplication.shared.open(url)
            } catch {
                TSignHaptics.error()
                statusMessage = error.localizedDescription
            }
        }
    }

    private func exportProfileFile() {
        do {
            let data = try AntiRevokeDNSGenerator.generateProfileData(
                provider: selectedProvider,
                customEndpointOrID: customEndpointOrID,
                blockedDomains: parsedDomains
            )
            let fileURL = store.tempDir.appendingPathComponent("T-Sign-AntiRevoke-\(selectedProvider.rawValue).mobileconfig")
            try data.write(to: fileURL, options: .atomic)
            TSignHaptics.success()
            shareConfigURL = fileURL
        } catch {
            TSignHaptics.error()
            statusMessage = error.localizedDescription
        }
    }
}
