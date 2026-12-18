// language: Swift, file: AppDetailSheet.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct AppDetailSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var downloader: TurboDownloadManager
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let app: StoreApp
    let onDownloadAndSign: (StoreAppVersion?) -> Void

    @State private var selectedVersionIndex: Int = 0

    private var activeVersion: StoreAppVersion? {
        guard !app.versions.isEmpty else { return nil }
        return app.versions[min(selectedVersionIndex, app.versions.count - 1)]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 14) {
                            AsyncAppIconView(urlString: app.iconURL, localURL: nil, fallbackName: app.name, size: 72, cornerRadius: 18)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(app.name)
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(palette.primaryText)
                                Text(app.developerName ?? app.sourceName)
                                    .font(.system(size: 14))
                                    .foregroundStyle(palette.secondaryText)
                                Text(app.bundleIdentifier)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(palette.accent)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    if let ver = activeVersion?.version {
                                        Text("v\(ver)")
                                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(palette.accent)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(palette.editPillBg)
                                            .clipShape(Capsule())
                                    }
                                    if let minOS = activeVersion?.minOSVersion, !minOS.isEmpty {
                                        Text("iOS \(minOS)+")
                                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                                            .foregroundStyle(palette.secondaryText)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(palette.cardSecondary)
                                            .clipShape(Capsule())
                                    }
                                    if let sz = activeVersion?.size, sz > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file))
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                }
                            }
                            Spacer()
                        }
                        .padding(16)
                        .tAppBorderlessCard(palette: palette)

                        HStack(spacing: 10) {
                            Button {
                                if let u = activeVersion?.downloadURL, let url = URL(string: u) {
                                    downloader.enqueue(title: app.name, subtitle: app.sourceName, url: url, iconURL: app.iconURL)
                                    dismiss()
                                }
                            } label: {
                                Label(L10n.t("Tải IPA", "Download IPA", lang: store.language), systemImage: "arrow.down.circle.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(palette.editPillBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                onDownloadAndSign(activeVersion)
                                dismiss()
                            } label: {
                                Label(L10n.t("Tải & Ký ngay", "Get & Sign", lang: store.language), systemImage: "signature")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(palette.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        if app.versions.count > 1 {
                            TAppIOSGroupedSection(
                                title: L10n.t("Lịch sử phiên bản", "Version History", lang: store.language),
                                palette: palette
                            ) {
                                ForEach(Array(app.versions.prefix(8).enumerated()), id: \.element.id) { idx, ver in
                                    Button {
                                        selectedVersionIndex = idx
                                    } label: {
                                        VStack(spacing: 0) {
                                            HStack {
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text("v\(ver.version)")
                                                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                                        .foregroundStyle(palette.primaryText)
                                                    if let date = ver.date {
                                                        Text(date)
                                                            .font(.system(size: 12))
                                                            .foregroundStyle(palette.secondaryText)
                                                    }
                                                }
                                                Spacer()
                                                if let sz = ver.size, sz > 0 {
                                                    Text(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file))
                                                        .font(.system(size: 12).monospacedDigit())
                                                        .foregroundStyle(palette.secondaryText)
                                                }
                                                Image(systemName: selectedVersionIndex == idx ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(selectedVersionIndex == idx ? palette.accent : palette.secondaryText)
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 11)

                                            if idx < min(app.versions.count, 8) - 1 {
                                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if !app.screenshotURLs.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(app.screenshotURLs.prefix(6), id: \.self) { shot in
                                        if let url = URL(string: shot) {
                                            AsyncImage(url: url) { phase in
                                                switch phase {
                                                case .success(let img):
                                                    img.resizable().scaledToFill()
                                                default:
                                                    palette.cardSecondary
                                                }
                                            }
                                            .frame(width: 170, height: 340)
                                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        }
                                    }
                                }
                            }
                        }

                        if let desc = activeVersion?.localizedDescription ?? app.localizedDescription, !desc.isEmpty {
                            TAppIOSGroupedSection(
                                title: L10n.t("Mô tả", "Description", lang: store.language),
                                palette: palette
                            ) {
                                Text(desc)
                                    .font(.system(size: 14))
                                    .foregroundStyle(palette.primaryText)
                                    .lineSpacing(4)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            store.toggleFavorite(app.bundleIdentifier)
                        } label: {
                            Image(systemName: store.isFavorite(app.bundleIdentifier) ? "star.fill" : "star")
                                .foregroundStyle(store.isFavorite(app.bundleIdentifier) ? palette.warning : palette.accent)
                        }
                        Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                    }
                }
            }
        }
    }
}
