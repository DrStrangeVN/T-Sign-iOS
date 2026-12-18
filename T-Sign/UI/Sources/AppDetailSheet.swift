// language: Swift, file: AppDetailSheet.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct AppDetailSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var downloader: TurboDownloadManager
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let app: StoreApp
    let onDownloadAndSign: (StoreAppVersion?) -> Void

    @State private var selectedMirrorIndex: Int = 0
    @State private var selectedVersionIndex: Int = 0
    @State private var showAllVersions: Bool = false
    @State private var zoomedScreenshotIndex: Int?
    @State private var handoffNotice: String?

    private var mirrors: [StoreAppMirror] {
        app.mirrors.isEmpty
            ? [StoreAppMirror(sourceName: app.sourceName, sourceURL: app.sourceURL, versions: app.versions)]
            : app.mirrors
    }

    private var activeMirror: StoreAppMirror {
        mirrors[min(selectedMirrorIndex, max(0, mirrors.count - 1))]
    }

    private var activeVersions: [StoreAppVersion] {
        activeMirror.versions.isEmpty ? app.versions : activeMirror.versions
    }

    private var activeVersion: StoreAppVersion? {
        guard !activeVersions.isEmpty else { return nil }
        return activeVersions[min(selectedVersionIndex, activeVersions.count - 1)]
    }

    private var activeDownloadTask: DownloadTaskItem? {
        downloader.activeDownload(for: activeVersion?.downloadURL)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerCard

                        if mirrors.count > 1 {
                            mirrorSwitcherBar
                        }

                        actionButtonsSection

                        if let handoffNotice {
                            Text(handoffNotice)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 4)
                        }

                        if !app.screenshotURLs.isEmpty {
                            screenshotsCarousel
                        }

                        if activeVersions.count > 1 {
                            versionHistorySection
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

                        externalHandoffSection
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
                            TSignHaptics.light()
                            store.toggleFavorite(app.bundleIdentifier)
                        } label: {
                            Image(systemName: store.isFavorite(app.bundleIdentifier) ? "star.fill" : "star")
                                .foregroundStyle(store.isFavorite(app.bundleIdentifier) ? palette.warning : palette.accent)
                        }
                        Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                    }
                }
            }
            .fullScreenCover(item: Binding(
                get: { zoomedScreenshotIndex.map { ScreenshotZoomItem(index: $0) } },
                set: { if $0 == nil { zoomedScreenshotIndex = nil } }
            )) { target in
                ScreenshotLightboxSheet(urls: app.screenshotURLs, initialIndex: target.index)
            }
        }
    }

    private var headerCard: some View {
        HStack(spacing: 14) {
            AsyncAppIconView(urlString: app.iconURL, localURL: nil, fallbackName: app.name, size: 72, cornerRadius: 18)

            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                Text(app.developerName ?? activeMirror.sourceName)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                Text(app.bundleIdentifier)
                    .font(.system(size: 11.5, design: .monospaced))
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
    }

    private var mirrorSwitcherBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t("Nguồn tải (\(mirrors.count) mirror)", "Available Mirrors (\(mirrors.count))", lang: store.language))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(mirrors.enumerated()), id: \.element.id) { idx, mirror in
                        let isSelected = idx == selectedMirrorIndex
                        Button {
                            TSignHaptics.selection()
                            selectedMirrorIndex = idx
                            selectedVersionIndex = 0
                            showAllVersions = false
                        } label: {
                            HStack(spacing: 5) {
                                Text(mirror.sourceName)
                                    .font(.system(size: 12.5, weight: isSelected ? .bold : .medium))
                                if let ver = mirror.latestVersion?.version {
                                    Text("v\(ver)")
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .opacity(0.85)
                                }
                            }
                            .foregroundStyle(isSelected ? .white : palette.primaryText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(isSelected ? palette.accent : palette.card)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var actionButtonsSection: some View {
        if let task = activeDownloadTask {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(task.state == .paused
                         ? L10n.t("Đã tạm dừng tải", "Download Paused", lang: store.language)
                         : L10n.t("Đang tải \(app.name)...", "Downloading \(app.name)...", lang: store.language))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Text("\(Int(task.progress * 100))% · \(task.formattedSpeed)")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(palette.accent)
                }
                ProgressView(value: task.progress)
                    .tint(palette.accent)
                HStack(spacing: 10) {
                    Button {
                        if task.state == .paused { downloader.resume(id: task.id) }
                        else { downloader.pause(id: task.id) }
                    } label: {
                        Label(
                            task.state == .paused ? L10n.t("Tiếp tục", "Resume", lang: store.language) : L10n.t("Tạm dừng", "Pause", lang: store.language),
                            systemImage: task.state == .paused ? "play.fill" : "pause.fill"
                        )
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(palette.editPillBg)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        downloader.cancel(id: task.id)
                    } label: {
                        Label(L10n.t("Huỷ", "Cancel", lang: store.language), systemImage: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.danger)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(palette.danger.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
        } else {
            HStack(spacing: 10) {
                Button {
                    if let u = activeVersion?.downloadURL, let url = URL(string: u) {
                        TSignHaptics.medium()
                        downloader.enqueue(title: app.name, subtitle: activeMirror.sourceName, url: url, iconURL: app.iconURL)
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
                    TSignHaptics.medium()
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
        }
    }

    private var screenshotsCarousel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("Ảnh xem trước (chạm để phóng to)", "Screenshots (tap to zoom)", lang: store.language))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(app.screenshotURLs.prefix(10).enumerated()), id: \.offset) { idx, shot in
                        Button {
                            zoomedScreenshotIndex = idx
                        } label: {
                            CachedRemoteScreenshotView(urlString: shot, width: 168, height: 336, cornerRadius: 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var versionHistorySection: some View {
        let displayLimit = showAllVersions ? activeVersions.count : min(activeVersions.count, 6)
        let displayed = Array(activeVersions.prefix(displayLimit))

        return TAppIOSGroupedSection(
            title: L10n.t("Lịch sử phiên bản (\(activeVersions.count))", "Version History (\(activeVersions.count))", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                ForEach(Array(displayed.enumerated()), id: \.element.id) { idx, ver in
                    Button {
                        TSignHaptics.selection()
                        selectedVersionIndex = idx
                    } label: {
                        VStack(spacing: 0) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("v\(ver.version)")
                                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(palette.primaryText)
                                    if let date = ver.date, !date.isEmpty {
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

                            if idx < displayed.count - 1 || activeVersions.count > 6 {
                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                if activeVersions.count > 6 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showAllVersions.toggle()
                        }
                    } label: {
                        Text(showAllVersions
                             ? L10n.t("Thu gọn phiên bản", "Show Fewer Versions", lang: store.language)
                             : L10n.t("Xem tất cả \(activeVersions.count) phiên bản", "Show All \(activeVersions.count) Versions", lang: store.language))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var externalHandoffSection: some View {
        if let rawDL = activeVersion?.downloadURL, !rawDL.isEmpty {
            TAppIOSGroupedSection(
                title: L10n.t("Tích hợp nâng cao", "External Handoff", lang: store.language),
                palette: palette
            ) {
                VStack(spacing: 0) {
                    Button {
                        openExternalInstaller(scheme: "livecontainer", downloadURL: rawDL)
                    } label: {
                        TAppIOSSettingsRow(
                            icon: "shippingbox.and.arrow.backward.fill",
                            iconColor: Color(tAppHex: 0x3D68FF),
                            title: L10n.t("Cài vào LiveContainer", "Install in LiveContainer", lang: store.language),
                            subtitle: L10n.t("Chạy không giới hạn 3 ứng dụng (livecontainer://)", "Run unsigned inside LiveContainer", lang: store.language),
                            palette: palette
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        openExternalInstaller(scheme: "sidestore", downloadURL: rawDL)
                    } label: {
                        TAppIOSSettingsRow(
                            icon: "arrow.triangle.2.circlepath.circle.fill",
                            iconColor: Color(tAppHex: 0x8B5CF6),
                            title: L10n.t("Gửi sang SideStore", "Open in SideStore", lang: store.language),
                            subtitle: "sidestore://install",
                            palette: palette
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        UIPasteboard.general.string = rawDL
                        TSignHaptics.success()
                        handoffNotice = L10n.t("Đã sao chép đường dẫn tải .ipa trực tiếp.", "Copied direct .ipa download URL.", lang: store.language)
                    } label: {
                        TAppIOSSettingsRow(
                            icon: "link",
                            iconColor: palette.accent,
                            title: L10n.t("Sao chép liên kết tải .ipa", "Copy Direct .ipa URL", lang: store.language),
                            subtitle: rawDL,
                            palette: palette,
                            showDivider: false
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func openExternalInstaller(scheme: String, downloadURL: String) {
        let encoded = downloadURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? downloadURL
        guard let target = URL(string: "\(scheme)://install?url=\(encoded)") else { return }
        TSignHaptics.light()
        UIApplication.shared.open(target) { ok in
            if !ok {
                Task { @MainActor in
                    handoffNotice = L10n.t(
                        "Không tìm thấy \(scheme.capitalized) trên thiết bị — hãy cài app hoặc dùng nút Tải & Ký ngay.",
                        "\(scheme.capitalized) is not installed on this device — use Get & Sign instead.",
                        lang: store.language
                    )
                }
            }
        }
    }
}

private struct ScreenshotZoomItem: Identifiable {
    let id = UUID()
    let index: Int
}

private struct CachedRemoteScreenshotView: View {
    let urlString: String
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat

    @Environment(\.tAppIOSPalette) var palette
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    palette.cardSecondary
                    ProgressView().tint(palette.accent)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: urlString) {
            if let hit = AppIconCache.shared.cachedImage(forKey: urlString) {
                image = hit
                return
            }
            if let url = URL(string: urlString) {
                image = await AppIconCache.shared.loadRemoteImage(from: url)
            }
        }
    }
}

private struct ScreenshotLightboxSheet: View {
    let urls: [String]
    let initialIndex: Int
    @Environment(\.dismiss) var dismiss
    @State private var currentIndex: Int = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(urls.enumerated()), id: \.offset) { idx, shot in
                    LightboxImagePage(urlString: shot)
                        .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(20)
            }
        }
        .onAppear {
            currentIndex = min(initialIndex, max(0, urls.count - 1))
        }
    }
}

private struct LightboxImagePage: View {
    let urlString: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(12)
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: urlString) {
            if let hit = AppIconCache.shared.cachedImage(forKey: urlString) {
                image = hit
                return
            }
            if let url = URL(string: urlString) {
                image = await AppIconCache.shared.loadRemoteImage(from: url)
            }
        }
    }
}

