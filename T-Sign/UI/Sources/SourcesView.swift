// language: Swift, file: SourcesView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

enum DiscoverCategory: String, CaseIterable, Identifiable {
    case all
    case favorites
    case emulators
    case utilities
    case developer
    case social

    var id: String { rawValue }

    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.all, .vi): return "Tất cả"
        case (.all, .en): return "All"
        case (.favorites, .vi): return "Đã lưu"
        case (.favorites, .en): return "Saved"
        case (.emulators, .vi): return "Giả lập"
        case (.emulators, .en): return "Emulators"
        case (.utilities, .vi): return "Tiện ích"
        case (.utilities, .en): return "Utilities"
        case (.developer, .vi): return "Công cụ Dev"
        case (.developer, .en): return "Developer"
        case (.social, .vi): return "Giải trí"
        case (.social, .en): return "Social & Media"
        }
    }
}

enum DiscoverSortOrder: String, CaseIterable, Identifiable {
    case latest
    case nameAZ
    case sizeDesc

    var id: String { rawValue }

    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.latest, .vi): return "Mới cập nhật"
        case (.latest, .en): return "Latest"
        case (.nameAZ, .vi): return "Tên A-Z"
        case (.nameAZ, .en): return "Name A-Z"
        case (.sizeDesc, .vi): return "Dung lượng lớn"
        case (.sizeDesc, .en): return "Size"
        }
    }
}

struct SourcesView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var downloader: TurboDownloadManager
    @EnvironmentObject var signer: TSignEngine
    @EnvironmentObject var updater: AppUpdateManager
    @Environment(\.tAppIOSPalette) var palette

    @Binding var selectedTab: Int
    @Binding var pendingOTAItem: LocalIPAItem?

    @State private var searchText: String = ""
    @State private var selectedSourceFilter: String = "ALL"
    @State private var selectedCategory: DiscoverCategory = .all
    @State private var sortOrder: DiscoverSortOrder = .latest
    @State private var selectedApp: StoreApp?
    @State private var selectedNews: StoreNewsItem?
    @State private var showAddSource: Bool = false
    @State private var showSourceManager: Bool = false
    @State private var showWebBrowser: Bool = false
    @State private var statusBanner: String?

    private var appUpdatesAvailable: [InstalledAppUpdate] {
        sourceEngine.availableAppUpdates(for: store.localIPAs)
    }

    private var filteredApps: [StoreApp] {
        var list = sourceEngine.apps

        if selectedSourceFilter != "ALL" {
            list = list.filter { $0.sourceURL == selectedSourceFilter }
        }

        switch selectedCategory {
        case .all:
            break
        case .favorites:
            list = list.filter { store.isFavorite($0.bundleIdentifier) }
        case .emulators:
            list = list.filter { app in
                let hay = "\(app.category ?? "") \(app.name) \(app.subtitle ?? "") \(app.sourceName)".lowercased()
                return hay.contains("emu") || hay.contains("game") || hay.contains("retro") || hay.contains("delta") || hay.contains("dolphin") || hay.contains("provenance")
            }
        case .utilities:
            list = list.filter { app in
                let hay = "\(app.category ?? "") \(app.subtitle ?? "")".lowercased()
                return hay.contains("util") || hay.contains("tool") || hay.contains("product") || hay.contains("other")
            }
        case .developer:
            list = list.filter { app in
                let hay = "\(app.category ?? "") \(app.name) \(app.sourceName)".lowercased()
                return hay.contains("dev") || hay.contains("signer") || hay.contains("shell") || hay.contains("utm") || hay.contains("feather") || hay.contains("t-sign")
            }
        case .social:
            list = list.filter { app in
                let hay = "\(app.category ?? "") \(app.name) \(app.subtitle ?? "")".lowercased()
                return hay.contains("social") || hay.contains("video") || hay.contains("music") || hay.contains("media") || hay.contains("yt")
            }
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

        switch sortOrder {
        case .latest:
            return list
        case .nameAZ:
            return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .sizeDesc:
            return list.sorted { ($0.latestVersion?.size ?? 0) > ($1.latestVersion?.size ?? 0) }
        }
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

                        if let update = updater.availableUpdate {
                            AppUpdateBanner(
                                update: update,
                                onTapUpdate: { updater.showUpdateSheet = true },
                                onTapDismiss: { updater.skipUpdate(update, store: store) }
                            )
                        }

                        bentoMetricsRow

                        if !appUpdatesAvailable.isEmpty {
                            installedAppUpdatesSection
                        }

                        if !sourceEngine.news.isEmpty && searchText.isEmpty {
                            newsCarouselSection
                        }

                        categoryChipsStrip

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
                    .padding(.bottom, 22)
                }
                .refreshable {
                    await sourceEngine.refreshAll(store: store)
                }
                .safeAreaInset(edge: .bottom) {
                    TAppIOSFloatingSearchContainer(
                        text: $searchText,
                        placeholder: L10n.t("Tìm ứng dụng, Bundle ID, tác giả...", "Search apps, bundle ID, developer...", lang: store.language),
                        palette: palette
                    )
                }
            }
            .navigationBarHidden(true)
            .sheet(item: $selectedApp) { app in
                AppDetailSheet(app: app, onDownloadAndSign: { version in
                    triggerDownloadAndSign(app: app, version: version)
                })
            }
            .sheet(item: $selectedNews) { item in
                NewsDetailSheet(news: item) { bundleID in
                    if let target = sourceEngine.apps.first(where: { $0.bundleIdentifier.lowercased() == bundleID.lowercased() }) {
                        selectedNews = nil
                        selectedApp = target
                    }
                }
            }
            .sheet(isPresented: $showAddSource) { AddSourceSheet() }
            .sheet(isPresented: $showSourceManager) { SourceManagerSheet() }
            .sheet(isPresented: $showWebBrowser) { WebSnifferBrowserView() }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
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

            Button { showWebBrowser = true } label: {
                TAppIOSCircleToolbarButton(systemName: "safari.fill", palette: palette)
            }
            .buttonStyle(.plain)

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
            Button { showSourceManager = true } label: {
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

            Button { selectedTab = 1 } label: {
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

    private var installedAppUpdatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("Bản cập nhật ứng dụng (\(appUpdatesAvailable.count))", "App Updates (\(appUpdatesAvailable.count))", lang: store.language))
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(appUpdatesAvailable) { upd in
                        HStack(spacing: 10) {
                            AsyncAppIconView(
                                urlString: upd.remoteApp.iconURL,
                                localURL: store.iconURL(for: upd.localIPA),
                                fallbackName: upd.localIPA.displayName,
                                size: 42,
                                cornerRadius: 10
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(upd.localIPA.displayName)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Text("\(upd.localIPA.version) -> \(upd.latestVersion)")
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(palette.accent)
                                    .lineLimit(1)
                            }
                            Button {
                                triggerDownloadAndSign(app: upd.remoteApp, version: upd.remoteApp.latestVersion)
                            } label: {
                                Text(L10n.t("Cập nhật", "Update", lang: store.language))
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(palette.accent))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
                    }
                }
            }
        }
    }

    private var newsCarouselSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("Tin mới từ nguồn", "Source News", lang: store.language))
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(sourceEngine.news.prefix(12)) { item in
                        Button {
                            selectedNews = item
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.sourceName.uppercased())
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(palette.accent)
                                    .lineLimit(1)
                                Text(item.title)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if let caption = item.caption, !caption.isEmpty {
                                    Text(caption)
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.secondaryText)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .frame(width: 230, alignment: .topLeading)
                            .padding(14)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var categoryChipsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DiscoverCategory.allCases) { cat in
                    filterPill(title: cat.title(store.language), isSelected: selectedCategory == cat) {
                        selectedCategory = cat
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var sourceFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(
                    title: L10n.t("Tất cả nguồn", "All Sources", lang: store.language) + " (\(sourceEngine.apps.count))",
                    isSelected: selectedSourceFilter == "ALL"
                ) {
                    selectedSourceFilter = "ALL"
                }

                ForEach(store.sources.filter(\.isEnabled)) { src in
                    filterPill(title: src.name, isSelected: selectedSourceFilter == src.url) {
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

                Menu {
                    ForEach(DiscoverSortOrder.allCases) { order in
                        Button {
                            sortOrder = order
                        } label: {
                            HStack {
                                Text(order.title(store.language))
                                if sortOrder == order { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(sortOrder.title(store.language))
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.editPillBg)
                    .clipShape(Capsule())
                }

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
                            isFavorite: store.isFavorite(app.bundleIdentifier),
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
                var opts = SigningOptions.fromDefaults(store.signingDefaults)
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
    let isFavorite: Bool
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
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        if isFavorite {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.warning)
                        }
                    }

                    Text((app.subtitle?.isEmpty == false ? app.subtitle! : app.sourceName))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Text("v\(app.shortVersionLabel)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(palette.accent)
                            .lineLimit(1)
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
                        Circle().stroke(palette.cardSecondary, lineWidth: 3)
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

private struct NewsDetailSheet: View {
    let news: StoreNewsItem
    let onOpenAppID: (String) -> Void
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var store: WorkspaceStore

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(news.sourceName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.accent)
                        Text(news.title)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(palette.primaryText)
                        if let date = news.date {
                            Text(date)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        if let caption = news.caption {
                            Text(caption)
                                .font(.body)
                                .foregroundStyle(palette.primaryText)
                                .lineSpacing(4)
                        }
                        if let appID = news.appID {
                            Button {
                                onOpenAppID(appID)
                            } label: {
                                Label(L10n.t("Xem ứng dụng liên quan", "View Linked App", lang: store.language), systemImage: "app.badge")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(palette.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        if let urlStr = news.url, let url = URL(string: urlStr) {
                            Link(destination: url) {
                                Label(L10n.t("Mở liên kết gốc", "Open Link", lang: store.language), systemImage: "safari")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                    }
                    .padding(16)
                    .tAppBorderlessCard(palette: palette)
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Tin tức", "News", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
            }
        }
    }
}
