// language: Swift, file: AddSourceSheet.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct AddSourceSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    @State private var rawInput: String = ""
    @State private var isImporting: Bool = false
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TAppIOSGroupedSection(
                            title: L10n.t("Thêm nguồn IPA đa định dạng", "Universal Source Importer", lang: store.language),
                            subtitle: L10n.t(
                                "Hỗ trợ AltStore JSON, Feather, KSign, danh sách nhiều URL mỗi dòng, chuỗi ESign source[...] (base64/raw), hoặc dán trực tiếp JSON.",
                                "Supports AltStore/Feather/KSign URLs, bulk multi-line links, ESign source[...] strings, or raw JSON.",
                                lang: store.language
                            ),
                            palette: palette
                        ) {
                            VStack(alignment: .leading, spacing: 10) {
                                TextEditor(text: $rawInput)
                                    .font(.system(size: 13.5, design: .monospaced))
                                    .foregroundStyle(palette.primaryText)
                                    .scrollContentBackground(.hidden)
                                    .frame(minHeight: 160)
                                    .padding(10)
                                    .background(palette.cardSecondary)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                HStack(spacing: 10) {
                                    Button {
                                        if let clip = UIPasteboard.general.string {
                                            rawInput = clip
                                        }
                                    } label: {
                                        Label(L10n.t("Dán Clipboard", "Paste", lang: store.language), systemImage: "doc.on.clipboard")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(palette.accent)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(palette.editPillBg)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Spacer()

                                    let preview = SourceImportParser.parse(rawInput)
                                    if !preview.urls.isEmpty {
                                        Text("\(preview.urls.count) URL")
                                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(palette.accent)
                                    } else if preview.inlineRepoJSON != nil {
                                        Text("JSON OK")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(palette.success)
                                    }
                                }
                            }
                            .padding(14)
                        }

                        TAppIOSGroupedSection(
                            title: L10n.t("Nguồn đề xuất nhanh", "Recommended Quick Sources", lang: store.language),
                            palette: palette
                        ) {
                            ForEach(Array(Self.quickDirectory.enumerated()), id: \.offset) { idx, entry in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .foregroundStyle(palette.primaryText)
                                        Text(entry.category)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    Spacer()
                                    let added = store.sources.contains(where: { $0.url.lowercased() == entry.url.lowercased() })
                                    Button {
                                        Task {
                                            _ = await sourceEngine.importSources(rawInput: entry.url, store: store)
                                        }
                                    } label: {
                                        Text(added ? L10n.t("Đã có", "Added", lang: store.language) : L10n.t("Thêm", "Add", lang: store.language))
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(added ? palette.secondaryText : palette.accent)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(added ? palette.cardSecondary : palette.editPillBg)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(added)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                if idx < Self.quickDirectory.count - 1 {
                                    Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                                }
                            }
                        }

                        if let feedback {
                            Text(feedback)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.warning)
                                .padding(.horizontal, 4)
                        }

                        Button {
                            Task {
                                isImporting = true
                                let res = await sourceEngine.importSources(rawInput: rawInput, store: store)
                                isImporting = false
                                if let err = res.error {
                                    feedback = err
                                } else {
                                    dismiss()
                                }
                            }
                        } label: {
                            HStack {
                                if isImporting { ProgressView().tint(.white) }
                                Text(L10n.t("Nhập & Đồng bộ ngay", "Import & Sync Now", lang: store.language))
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(palette.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(isImporting || rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Thêm nguồn IPA", "Add Sources", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Huỷ", "Cancel", lang: store.language)) { dismiss() }
                }
            }
        }
    }

    private static let quickDirectory: [(name: String, category: String, url: String)] = [
        ("T-Sign Official", "Signers", "https://raw.githubusercontent.com/DrStrangeVN/T-Sign-iOS/main/app-repo.json"),
        ("swaggyP36000 IPA Library (620+)", "Community", "https://raw.githubusercontent.com/swaggyP36000/TrollStore-IPAs/main/apps_esign.json"),
        ("NabzClan / Sidelix (280+)", "Community", "https://appstore.nabzclan.vip/repos/altstore.php"),
        ("WuXu's Library++", "Social", "https://raw.githubusercontent.com/WuXu1/WuXu1.github.io/main/WuXu's%20Library++.json"),
        ("AppTesters Mega Repo (10,900+)", "Mega", "https://repository.apptesters.org")
    ]
}

struct SourceManagerSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    @State private var showAdd: Bool = false
    @State private var showQRShare: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        HStack(spacing: 10) {
                            Button {
                                store.restoreDefaultSources()
                                Task { await sourceEngine.refreshAll(store: store) }
                            } label: {
                                Label(L10n.t("Khôi phục toàn bộ nguồn chuẩn", "Restore Default Sources", lang: store.language), systemImage: "arrow.counterclockwise")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(palette.editPillBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Menu {
                                Button {
                                    UIPasteboard.general.string = store.sources.map(\.url).joined(separator: "\n")
                                } label: {
                                    Label(L10n.t("Copy danh sách URL", "Copy Plain URLs", lang: store.language), systemImage: "doc.on.doc")
                                }
                                Button {
                                    UIPasteboard.general.string = SourceEngine.exportESignSourceString(sources: store.sources)
                                    TSignHaptics.success()
                                } label: {
                                    Label(L10n.t("Copy chuỗi ESign source[...]", "Copy ESign source[...] Base64", lang: store.language), systemImage: "chevron.left.forwardslash.chevron.right")
                                }
                                Button {
                                    TSignHaptics.light()
                                    showQRShare = true
                                } label: {
                                    Label(L10n.t("Chia sẻ mã QR bộ nguồn", "Share Source Bundle QR", lang: store.language), systemImage: "qrcode")
                                }
                            } label: {
                                Label(L10n.t("Xuất nguồn", "Export Repos", lang: store.language), systemImage: "doc.on.doc")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .tAppBorderlessCard(palette: palette, cornerRadius: 12)
                            }
                        }

                        VStack(spacing: 0) {
                            ForEach(Array($store.sources.enumerated()), id: \.element.id) { idx, $src in
                                VStack(spacing: 0) {
                                    HStack(spacing: 12) {
                                        TAppIOSStatusDot(active: src.isEnabled && src.lastError == nil)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(src.name)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(palette.primaryText)
                                            Text(src.url)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(palette.secondaryText)
                                                .lineLimit(1)
                                            HStack(spacing: 8) {
                                                Text("\(src.appCount) apps")
                                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                                    .foregroundStyle(palette.accent)
                                                if let ms = src.latencyMs {
                                                    Text("\(ms)ms")
                                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                                        .foregroundStyle(ms < 1200 ? palette.success : palette.warning)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 1.5)
                                                        .background((ms < 1200 ? palette.success : palette.warning).opacity(0.12))
                                                        .clipShape(Capsule())
                                                }
                                                if let err = src.lastError {
                                                    Text(err)
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(palette.warning)
                                                        .lineLimit(1)
                                                }
                                            }
                                        }

                                        Spacer()

                                        Toggle("", isOn: $src.isEnabled)
                                            .labelsHidden()
                                            .tint(palette.accent)
                                            .onChange(of: src.isEnabled) { _, _ in
                                                store.saveSources()
                                                Task { await sourceEngine.refreshAll(store: store) }
                                            }

                                        Button {
                                            store.sources.removeAll { $0.id == src.id }
                                            store.saveSources()
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 14))
                                                .foregroundStyle(palette.danger)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)

                                    if idx < store.sources.count - 1 {
                                        Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 34)
                                    }
                                }
                            }
                        }
                        .tAppBorderlessCard(palette: palette)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Quản lý nguồn", "Manage Sources", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Đóng", "Done", lang: store.language)) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showAdd) { AddSourceSheet() }
            .sheet(isPresented: $showQRShare) { SourceBundleQRSheet() }
        }
    }
}

private struct SourceBundleQRSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss
    @State private var copied: Bool = false

    private var deepLink: String {
        SourceEngine.exportSourcesDeepLink(sources: store.sources)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                VStack(spacing: 18) {
                    if let qr = QRCodeGenerator.shared.image(for: deepLink, scale: 9) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 220, height: 220)
                            .padding(18)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }

                    VStack(spacing: 6) {
                        Text(L10n.t("Quét trên iPhone khác để nhập \(store.sources.filter(\.isEnabled).count) nguồn", "Scan on another iPhone to import \(store.sources.filter(\.isEnabled).count) repos", lang: store.language))
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.primaryText)
                            .multilineTextAlignment(.center)
                        Text(L10n.t("Mở Camera iOS → quét mã QR → T-Sign tự động nhập toàn bộ danh sách kho IPA đang bật.", "Point iOS Camera at this QR → T-Sign automatically imports your active IPA sources.", lang: store.language))
                            .font(.system(size: 13))
                            .foregroundStyle(palette.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 12)

                    Button {
                        UIPasteboard.general.string = deepLink
                        TSignHaptics.success()
                        copied = true
                    } label: {
                        Label(
                            copied ? L10n.t("Đã sao chép liên kết tsign://", "Copied tsign:// Link", lang: store.language)
                                   : L10n.t("Sao chép liên kết chia sẻ", "Copy Shareable Link", lang: store.language),
                            systemImage: copied ? "checkmark" : "doc.on.doc"
                        )
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(palette.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)

                    Spacer()
                }
                .padding(.top, 24)
            }
            .navigationTitle(L10n.t("Chia sẻ bộ nguồn QR", "Source Bundle QR", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Done", lang: store.language)) { dismiss() }
                }
            }
        }
    }
}
