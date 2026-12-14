// language: Swift, file: SourcesView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct SourcesView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var downloader: TurboDownloadManager
    @EnvironmentObject var signer: TSignEngine
    @Environment(\.tAppIOSPalette) var palette

    @Binding var selectedTab: Int
    @Binding var pendingOTAItem: LocalIPAItem?

    @State private var searchText: String = ""
    @State private var selectedSourceFilter: String = "ALL"
    @State private var selectedApp: StoreApp?
    @State private var showAddSource: Bool = false
    @State private var showSourceManager: Bool = false
    @State private var statusBanner: String?

    private var filteredApps: [StoreApp] {
        var list = sourceEngine.apps
        if selectedSourceFilter != "ALL" {
            list = list.filter { $0.sourceURL == selectedSourceFilter }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(q)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(q)
                || ($0.developerName?.localizedCaseInsensitiveContains(q) ?? false)
                || ($0.subtitle?.localizedCaseInsensitiveContains(q) ?? false)
            }
        }
        return list
    }

    private var activeDownloadsCount: Int {
        downloader.tasks.filter { $0.state == .downloading || $0.state == .queued }.count
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        headerRow

                        bentoMetricsRow

                        sourceFilterStrip

                        if let statusBanner {
                            HStack(spacing: 10) {
                                Image(systemName: "bolt.fill")
                                    .foregroundStyle(palette.accent)
                                Text(statusBanner)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                        }

                        appsListSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                }
                .refreshable {
                    await sourceEngine.refreshAll(store: store)
                }
                .safeAreaInset(edge: .bottom) {
                    TAppIOSBottomGlassSearchBar(
                        text: $searchText,
                        placeholder: L10n.t("Tìm ứng dụng, Bundle ID, tác giả...", "Search apps, bundle ID, developer...", lang: store.language),
                        palette: palette
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                }
            }
            .navigationBarHidden(true)
            .sheet(item: $selectedApp) { app in
                AppDetailSheet(app: app, onDownloadAndSign: { version in
                    triggerDownloadAndSign(app: app, version: version)
                })
            }
            .sheet(isPresented: $showAddSource) {
                AddSourceSheet()
            }
            .sheet(isPresented: $showSourceManager) {
                SourceManagerSheet()
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(palette.accent)
                        .frame(width: 8, height: 8)
                    Text("T-Sign")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                }
                Text(L10n.t("Kho nguồn & Trình ký IPA hợp nhất", "Unified IPA Store & On-Device Signer", lang: store.language))
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            Button {
                Task { await sourceEngine.refreshAll(store: store) }
            } label: {
                TAppIOSCircleToolbarButton(
                    systemName: sourceEngine.isRefreshing ? "arrow.triangle.2.circlepath" : "arrow.clockwise",
                    palette: palette,
                    tint: palette.accent
                )
            }
            .buttonStyle(.plain)

            Button { showAddSource = true } label: {
                TAppIOSCircleToolbarButton(systemName: "plus", palette: palette)
            }
            .buttonStyle(.plain)
        }
    }

    private var bentoMetricsRow: some View {
        HStack(spacing: 12) {
            Button {
                showSourceManager = true
            } label: {
                TAppIOSBentoShortcutCard(
                    title: L10n.t("Nguồn IPA", "Sources", lang: store.language),
                    subtitle: "\(store.sources.filter(\.isEnabled).count)/\(store.sources.count) " + L10n.t("đang bật", "active", lang: store.language),
                    statusActive: !store.sources.filter(\.isEnabled).isEmpty,
                    palette: palette
                ) {
                    BentoSolidVectorGlyph(
                        systemName: "tray.full.fill",
                        topColor: palette.accent,
                        bottomColor: palette.accent.opacity(0.72)
                    )
                }
            }
            .buttonStyle(.plain)

            Button {
                selectedTab = 1
            } label: {
                TAppIOSBentoShortcutCard(
                    title: L10n.t("Thư viện & Tải", "Library & Queue", lang: store.language),
                    subtitle: activeDownloadsCount > 0
                        ? "\(activeDownloadsCount) " + L10n.t("đang tải", "downloading", lang: store.language)
                        : "\(store.localIPAs.count) IPA",
                    statusActive: activeDownloadsCount > 0,
                    palette: palette
                ) {
                    BentoSolidVectorGlyph(
                        systemName: "arrow.down.circle.fill",
                        topColor: Color(tAppHex: 0x3D68FF),
                        bottomColor: Color(tAppHex: 0x254EDB)
                    )
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var sourceFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(
                    title: L10n.t("Tất cả", "All", lang: store.language) + " (\(sourceEngine.apps.count))",
                    isSelected: selectedSourceFilter == "ALL"
                ) {
                    selectedSourceFilter = "ALL"
                }

                ForEach(store.sources.filter(\.isEnabled)) { src in
                    filterPill(
                        title: src.name,
                        isSelected: selectedSourceFilter == src.url
                    ) {
                        selectedSourceFilter = src.url
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : palette.primaryText)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(isSelected ? palette.accent : palette.card)
                .clipShape(Capsule())
                .shadow(color: palette.cardShadow, radius: palette.isDark ? 0 : 6, y: palette.isDark ? 0 : 2)
        }
        .buttonStyle(.plain)
    }

    private var appsListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("Ứng dụng có sẵn", "Available Apps", lang: store.language))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text("\(filteredApps.count)")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 4)

            if filteredApps.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: sourceEngine.isRefreshing ? "arrow.triangle.2.circlepath" : "tray")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Text(sourceEngine.isRefreshing
                         ? L10n.t("Đang tải danh sách từ các nguồn...", "Fetching apps from sources...", lang: store.language)
                         : L10n.t("Không có ứng dụng phù hợp", "No matching apps", lang: store.language))
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .tAppBorderlessCard(palette: palette)
            } else {
                LazyVStack(spacing: 0) {
                    let visible = Array(filteredApps.prefix(150))
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, app in
                        StoreAppRow(
                            app: app,
                            language: store.language,
                            showDivider: index < visible.count - 1,
                            onTap: { selectedApp = app },
                            onDownload: { startDownload(app: app, autoSign: false) }
                        )
                    }
                }
                .tAppBorderlessCard(palette: palette, cornerRadius: 18)
            }
        }
    }

    private func startDownload(app: StoreApp, autoSign: Bool) {
        guard let urlStr = app.primaryDownloadURL, let url = URL(string: urlStr) else { return }
        if autoSign {
            triggerDownloadAndSign(app: app, version: app.latestVersion)
        } else {
            downloader.enqueue(title: app.name, subtitle: app.sourceName, url: url, iconURL: app.iconURL)
            statusBanner = L10n.t("Đang tải \(app.name)...", "Downloading \(app.name)...", lang: store.language)
        }
    }

    private func triggerDownloadAndSign(app: StoreApp, version: StoreAppVersion?) {
        guard let urlStr = version?.downloadURL ?? app.primaryDownloadURL,
              let url = URL(string: urlStr) else { return }
        statusBanner = L10n.t("Đang tải & chuẩn bị ký \(app.name)...", "Downloading & preparing to sign \(app.name)...", lang: store.language)
        downloader.enqueue(
            title: app.name,
            subtitle: app.sourceName,
            url: url,
            iconURL: app.iconURL,
            autoSignAfterDownload: true
        ) { importedItem in
            Task {
                var opts = SigningOptions()
                opts.adHocSign = (store.activeCertificate == nil)
                do {
                    let signed = try await signer.signIPA(item: importedItem, certificate: store.activeCertificate, options: opts, store: store)
                    statusBanner = L10n.t("Đã ký xong \(signed.displayName)", "Signed \(signed.displayName)", lang: store.language)
                    if store.autoInstallAfterSign {
                        pendingOTAItem = signed
                    }
                } catch {
                    statusBanner = error.localizedDescription
                }
            }
        }
    }
}

private struct StoreAppRow: View {
    let app: StoreApp
    let language: AppLanguage
    let showDivider: Bool
    let onTap: () -> Void
    let onDownload: () -> Void

    @EnvironmentObject var downloader: TurboDownloadManager
    @Environment(\.tAppIOSPalette) var palette

    private var activeTask: DownloadTaskItem? {
        guard let u = app.primaryDownloadURL else { return nil }
        return downloader.tasks.first(where: { $0.sourceURL.absoluteString == u && $0.state == .downloading })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                AsyncAppIconView(urlString: app.iconURL, localURL: nil, fallbackName: app.name, size: 48, cornerRadius: 12)

                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    Text((app.subtitle?.isEmpty == false ? app.subtitle! : app.sourceName))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        if let ver = app.latestVersion?.version {
                            Text("v\(ver)")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(palette.accent)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        if app.formattedSize != "—" {
                            Text(app.formattedSize)
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        }
                        Text(app.sourceName)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)

                Spacer(minLength: 8)

                if let task = activeTask {
                    ZStack {
                        Circle()
                            .stroke(palette.cardSecondary, lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: task.progress)
                            .stroke(palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(Int(task.progress * 100))%")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(palette.primaryText)
                    }
                    .frame(width: 36, height: 36)
                } else {
                    Button(action: onDownload) {
                        Text(L10n.t("Tải", "GET", lang: language))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(palette.editPillBg)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)

            if showDivider {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.67)
                    .padding(.leading, 74)
            }
        }
    }
}
