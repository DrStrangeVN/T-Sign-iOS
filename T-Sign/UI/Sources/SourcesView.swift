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
        case (.developer, .vi): return "Dev"
        case (.developer, .en): return "Developer"
        case (.social, .vi): return "Giải trí"
        case (.social, .en): return "Media"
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

enum SourcesCatalogMode: Int, CaseIterable {
    case apps = 0
    case tweaks = 1
}

struct SourcesView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var tweakRepoEngine: TweakRepoEngine
    @EnvironmentObject var downloader: TurboDownloadManager
    @EnvironmentObject var signer: TSignEngine
    @EnvironmentObject var updater: AppUpdateManager
    @Environment(\.tAppIOSPalette) var palette

    @Binding var selectedTab: Int
    @Binding var pendingOTAItem: LocalIPAItem?

    @State private var catalogMode: SourcesCatalogMode = .apps
    @State private var searchText: String = ""
    @State private var selectedSourceFilter: String = "ALL"
    @State private var selectedTweakRepoFilter: String = "ALL"
    @State private var selectedCategory: DiscoverCategory = .all
    @State private var sortOrder: DiscoverSortOrder = .latest
    @State private var selectedApp: StoreApp?
    @State private var selectedNews: StoreNewsItem?
    @State private var showAddSource: Bool = false
    @State private var showAddTweakRepo: Bool = false
    @State private var newTweakRepoURL: String = ""
    @State private var showSourceManager: Bool = false
    @State private var showWebBrowser: Bool = false
    @State private var statusBanner: String?
    @State private var visibleLimit: Int = 80
    @State private var tweakVisibleLimit: Int = 80

    private var appUpdatesAvailable: [InstalledAppUpdate] {
        sourceEngine.cachedAppUpdates
    }

    private var enabledSources: [RepoSource] {
        store.sources.filter(\.isEnabled)
    }

    private var selectedSourceName: String {
        if selectedSourceFilter == "ALL" {
            return L10n.t("Tất cả nguồn", "All Sources", lang: store.language)
        }
        return enabledSources.first(where: { $0.url == selectedSourceFilter })?.name
            ?? L10n.t("Nguồn", "Source", lang: store.language)
    }

    private var disabledMegaRepo: RepoSource? {
        store.sources.first {
            !$0.isEnabled && ($0.url.lowercased().contains("apptesters.org") || $0.name.lowercased().contains("apptesters"))
        }
    }

    private var filteredApps: [StoreApp] {
        var list = sourceEngine.apps

        if selectedSourceFilter != "ALL" {
            list = list.filter { app in
                app.sourceURL == selectedSourceFilter
                    || app.mirrors.contains(where: { $0.sourceURL == selectedSourceFilter })
            }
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

    private var filteredTweaks: [RemoteTweakPackage] {
        var list = tweakRepoEngine.packages
        if selectedTweakRepoFilter != "ALL" {
            list = list.filter { $0.repoURL == selectedTweakRepoFilter }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(q)
                || $0.packageID.localizedCaseInsensitiveContains(q)
                || $0.section.localizedCaseInsensitiveContains(q)
                || ($0.author?.localizedCaseInsensitiveContains(q) ?? false)
                || ($0.summary?.localizedCaseInsensitiveContains(q) ?? false)
            }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let update = updater.availableUpdate {
                            AppUpdateBanner(
                                update: update,
                                onTapUpdate: { updater.showUpdateSheet = true },
                                onTapDismiss: { updater.skipUpdate(update, store: store) }
                            )
                        }

                        Picker("", selection: $catalogMode) {
                            Text(L10n.t("Ứng dụng IPA (\(sourceEngine.apps.count))", "IPA Apps (\(sourceEngine.apps.count))", lang: store.language))
                                .tag(SourcesCatalogMode.apps)
                            Text(L10n.t("Kho Tweak .deb (\(tweakRepoEngine.packages.count))", "Tweak Repos (\(tweakRepoEngine.packages.count))", lang: store.language))
                                .tag(SourcesCatalogMode.tweaks)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: catalogMode) { _, mode in
                            TSignHaptics.selection()
                            if mode == .tweaks && tweakRepoEngine.packages.isEmpty && !tweakRepoEngine.isRefreshing {
                                Task { await tweakRepoEngine.refreshAll(store: store) }
                            }
                        }

                        if let statusBanner {
                            HStack(spacing: 10) {
                                Image(systemName: "bolt.fill")
                                    .foregroundStyle(palette.accent)
                                Text(statusBanner)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Spacer()
                                Button {
                                    selectedTab = 0
                                } label: {
                                    Text(L10n.t("Xem", "Open", lang: store.language))
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(palette.accent)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                        }

                        if catalogMode == .apps {
                            if !appUpdatesAvailable.isEmpty {
                                installedAppUpdatesSection
                            }

                            compactControlBar

                            if sourceEngine.isRefreshing && sourceEngine.refreshProgress > 0 && sourceEngine.refreshProgress < 1 {
                                ProgressView(value: sourceEngine.refreshProgress)
                                    .tint(palette.accent)
                                    .padding(.horizontal, 4)
                            }

                            if let mega = disabledMegaRepo, searchText.isEmpty {
                                megaRepoUnlockBanner(mega)
                            }

                            let recent = sourceEngine.recentlyUpdatedApps(withinDays: 7, limit: 16)
                            if !recent.isEmpty && searchText.isEmpty && selectedCategory == .all && selectedSourceFilter == "ALL" {
                                recentlyUpdatedStrip(recent)
                            }

                            if !sourceEngine.news.isEmpty && searchText.isEmpty {
                                newsCarouselSection
                            }

                            appsListSection
                        } else {
                            tweakReposContentSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                }
                .refreshable {
                    if catalogMode == .apps {
                        await sourceEngine.refreshAll(store: store)
                    } else {
                        await tweakRepoEngine.refreshAll(store: store)
                    }
                }
            }
            .navigationTitle(L10n.t("Kho nguồn", "Sources", lang: store.language))
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: catalogMode == .apps
                    ? L10n.t("Tìm ứng dụng, Bundle ID, tác giả...", "Search apps, bundle ID, developer...", lang: store.language)
                    : L10n.t("Tìm Tweak .deb, gói APT, tác giả...", "Search .deb tweaks, package ID, author...", lang: store.language)
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSourceManager = true } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "tray.full.fill")
                            Text(L10n.t("Nguồn (\(enabledSources.count))", "Repos (\(enabledSources.count))", lang: store.language))
                                .font(.system(size: 14, weight: .semibold))
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showWebBrowser = true } label: {
                        Image(systemName: "safari")
                    }
                    Button {
                        Task {
                            if catalogMode == .apps {
                                await sourceEngine.refreshAll(store: store)
                            } else {
                                await tweakRepoEngine.refreshAll(store: store)
                            }
                        }
                    } label: {
                        let busy = (catalogMode == .apps ? sourceEngine.isRefreshing : tweakRepoEngine.isRefreshing)
                        Image(systemName: busy ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                    }
                    Button {
                        if catalogMode == .apps { showAddSource = true }
                        else { showAddTweakRepo = true }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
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
            .alert(L10n.t("Thêm kho Tweak APT / JSON", "Add APT / JSON Tweak Repo", lang: store.language), isPresented: $showAddTweakRepo) {
                TextField("https://poomsmart.github.io/repo/", text: $newTweakRepoURL)
                Button(L10n.t("Thêm & Đồng bộ", "Add & Sync", lang: store.language)) {
                    let raw = newTweakRepoURL
                    newTweakRepoURL = ""
                    Task {
                        if let err = await tweakRepoEngine.addCustomRepo(rawURL: raw, store: store) {
                            statusBanner = err
                        } else {
                            TSignHaptics.success()
                            statusBanner = L10n.t("Đã thêm & đồng bộ kho Tweak mới.", "Added & synced Tweak repo.", lang: store.language)
                        }
                    }
                }
                Button(L10n.t("Huỷ", "Cancel", lang: store.language), role: .cancel) { newTweakRepoURL = "" }
            }
            .onChange(of: searchText) { _, _ in
                visibleLimit = 80
                tweakVisibleLimit = 80
            }
            .onChange(of: selectedCategory) { _, _ in visibleLimit = 80 }
            .onChange(of: selectedSourceFilter) { _, _ in visibleLimit = 80 }
        }
    }

    private var compactControlBar: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Menu {
                        Button {
                            selectedSourceFilter = "ALL"
                        } label: {
                            HStack {
                                Text(L10n.t("Tất cả nguồn (\(sourceEngine.apps.count))", "All Sources (\(sourceEngine.apps.count))", lang: store.language))
                                if selectedSourceFilter == "ALL" { Image(systemName: "checkmark") }
                            }
                        }
                        Divider()
                        ForEach(enabledSources) { src in
                            Button {
                                selectedSourceFilter = src.url
                            } label: {
                                HStack {
                                    Text(src.name)
                                    if selectedSourceFilter == src.url { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            Text(selectedSourceName)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(selectedSourceFilter == "ALL" ? palette.accent : .white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(selectedSourceFilter == "ALL" ? palette.editPillBg : palette.accent)
                        .clipShape(Capsule())
                    }

                    ForEach(DiscoverCategory.allCases) { cat in
                        filterPill(title: cat.title(store.language), isSelected: selectedCategory == cat) {
                            selectedCategory = cat
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var installedAppUpdatesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("Cập nhật có sẵn (\(appUpdatesAvailable.count))", "Updates Available (\(appUpdatesAvailable.count))", lang: store.language))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(appUpdatesAvailable) { upd in
                        HStack(spacing: 10) {
                            AsyncAppIconView(
                                urlString: upd.remoteApp.iconURL,
                                localURL: store.iconURL(for: upd.localIPA),
                                fallbackName: upd.localIPA.displayName,
                                size: 38,
                                cornerRadius: 9
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(upd.localIPA.displayName)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Text("\(upd.localIPA.version) -> \(upd.latestVersion)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(palette.accent)
                                    .lineLimit(1)
                            }
                            Button {
                                triggerDownloadAndSign(app: upd.remoteApp, version: upd.remoteApp.latestVersion)
                            } label: {
                                Text(L10n.t("Cập nhật", "Update", lang: store.language))
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(palette.accent))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                    }
                }
            }
        }
    }

    private func megaRepoUnlockBanner(_ mega: RepoSource) -> some View {
        HStack(spacing: 12) {
            TAppIOSIconTile(systemName: "sparkles.rectangle.stack.fill", color: Color(tAppHex: 0x3D68FF), size: 36, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(mega.name)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Text(L10n.t("Mở khóa thêm 10.900+ IPA khi cần (file lớn ~11 MB)", "Unlock 10,900+ extra IPAs on demand (~11 MB JSON)", lang: store.language))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button {
                TSignHaptics.medium()
                if let idx = store.sources.firstIndex(where: { $0.id == mega.id }) {
                    store.sources[idx].isEnabled = true
                    store.saveSources()
                    Task { await sourceEngine.refreshAll(store: store) }
                }
            } label: {
                Text(L10n.t("Bật", "Enable", lang: store.language))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(palette.accent))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }

    private func recentlyUpdatedStrip(_ recent: [StoreApp]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.t("Mới cập nhật 7 ngày qua", "Updated in Last 7 Days", lang: store.language))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Text("\(recent.count)")
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.accent)
            }
            .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(recent) { app in
                        Button {
                            selectedApp = app
                        } label: {
                            HStack(spacing: 10) {
                                AsyncAppIconView(urlString: app.iconURL, localURL: nil, fallbackName: app.name, size: 42, cornerRadius: 10)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    Text("v\(app.shortVersionLabel)")
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(palette.accent)
                                    Text(app.sourceName)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.secondaryText)
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: 175, alignment: .leading)
                            .padding(10)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var tweakReposContentSection: some View {
        let matched = filteredTweaks
        return VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    filterPill(
                        title: L10n.t("Tất cả kho (\(tweakRepoEngine.packages.count))", "All Repos (\(tweakRepoEngine.packages.count))", lang: store.language),
                        isSelected: selectedTweakRepoFilter == "ALL"
                    ) {
                        selectedTweakRepoFilter = "ALL"
                    }
                    ForEach(store.tweakRepos.filter(\.isEnabled)) { repo in
                        filterPill(
                            title: "\(repo.name) (\(repo.packageCount))",
                            isSelected: selectedTweakRepoFilter == repo.baseURL
                        ) {
                            selectedTweakRepoFilter = repo.baseURL
                        }
                    }
                }
            }

            if tweakRepoEngine.isRefreshing {
                VStack(spacing: 6) {
                    ProgressView(value: tweakRepoEngine.refreshProgress)
                        .tint(palette.accent)
                    Text(L10n.t("Đang giải nén Packages.gz từ \(store.tweakRepos.filter(\.isEnabled).count) kho APT...", "Parsing APT Packages.gz feeds...", lang: store.language))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(12)
                .tAppBorderlessCard(palette: palette, cornerRadius: 14)
            }

            if matched.isEmpty && !tweakRepoEngine.isRefreshing {
                VStack(spacing: 10) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Text(L10n.t("Chưa có gói Tweak nào — kéo xuống để đồng bộ 8 kho APT chuẩn", "No tweaks loaded — pull to sync 8 verified APT repos", lang: store.language))
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await tweakRepoEngine.refreshAll(store: store) }
                    } label: {
                        Text(L10n.t("Đồng bộ ngay", "Sync Now", lang: store.language))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(palette.accent))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .padding(.horizontal, 16)
                .tAppBorderlessCard(palette: palette, cornerRadius: 16)
            } else {
                let visible = Array(matched.prefix(tweakVisibleLimit))
                LazyVStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { idx, pkg in
                        VStack(spacing: 0) {
                            HStack(spacing: 12) {
                                TAppIOSIconTile(systemName: "puzzlepiece.extension.fill", color: Color(tAppHex: 0x3D68FF), size: 42, cornerRadius: 10)

                                VStack(alignment: .leading, spacing: 2.5) {
                                    Text(pkg.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    if let summary = pkg.summary, !summary.isEmpty {
                                        Text(summary)
                                            .font(.system(size: 12))
                                            .foregroundStyle(palette.secondaryText)
                                            .lineLimit(1)
                                    }
                                    HStack(spacing: 6) {
                                        Text("v\(pkg.version)")
                                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                                            .foregroundStyle(palette.accent)
                                        if pkg.formattedSize != "—" {
                                            Text(pkg.formattedSize)
                                                .font(.system(size: 11).monospacedDigit())
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                        Text(pkg.repoName)
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.secondaryText)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer(minLength: 6)

                                Button {
                                    if let url = URL(string: pkg.downloadURL) {
                                        TSignHaptics.medium()
                                        let filename = url.lastPathComponent.hasSuffix(".deb") || url.lastPathComponent.hasSuffix(".dylib")
                                            ? url.lastPathComponent
                                            : "\(pkg.packageID).deb"
                                        downloader.enqueue(title: filename, subtitle: pkg.repoName, url: url)
                                        statusBanner = L10n.t("Đang tải tweak \(pkg.name) vào Kho Tweak...", "Downloading \(pkg.name) to Tweak Vault...", lang: store.language)
                                    }
                                } label: {
                                    Text(L10n.t("Tải .deb", "Get", lang: store.language))
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(palette.editPillBg)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10.5)

                            if idx < visible.count - 1 {
                                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 68)
                            }
                        }
                    }
                }
                .tAppBorderlessCard(palette: palette, cornerRadius: 16)

                if matched.count > tweakVisibleLimit {
                    Button {
                        tweakVisibleLimit += 100
                    } label: {
                        Text(L10n.t("Hiển thị thêm (\(matched.count - tweakVisibleLimit) tweak còn lại)", "Load More (\(matched.count - tweakVisibleLimit) remaining)", lang: store.language))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(palette.editPillBg)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var newsCarouselSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(sourceEngine.news.prefix(10)) { item in
                    Button {
                        selectedNews = item
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.sourceName.uppercased())
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(palette.accent)
                                .lineLimit(1)
                            Text(item.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                                .multilineTextAlignment(.leading)
                            if let caption = item.caption, !caption.isEmpty {
                                Text(caption)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(width: 220, height: 74, alignment: .topLeading)
                        .padding(12)
                        .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : palette.primaryText)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isSelected ? palette.accent : palette.card)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var appsListSection: some View {
        let matchedApps = filteredApps
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.t("Ứng dụng (\(matchedApps.count))", "Apps (\(matchedApps.count))", lang: store.language))
                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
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
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, 4)

            if matchedApps.isEmpty {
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
                .tAppBorderlessCard(palette: palette, cornerRadius: 16)
            } else {
                LazyVStack(spacing: 0) {
                    let visible = Array(matchedApps.prefix(visibleLimit))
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
                .tAppBorderlessCard(palette: palette, cornerRadius: 16)

                if matchedApps.count > visibleLimit {
                    Button {
                        visibleLimit += 100
                    } label: {
                        Text(L10n.t("Hiển thị thêm (\(matchedApps.count - visibleLimit) ứng dụng còn lại)", "Load More (\(matchedApps.count - visibleLimit) remaining)", lang: store.language))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(palette.editPillBg)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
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
                opts.signingMode = opts.adHocSign ? .adHoc : .certificate
                do {
                    let signed = try await signer.signIPA(item: importedItem, certificate: store.activeCertificate, options: opts, store: store)
                    statusBanner = signed.isSigned
                        ? L10n.t("Đã ký xong \(signed.displayName)", "Signed \(signed.displayName)", lang: store.language)
                        : L10n.t("Đã sửa & đóng gói \(signed.displayName)", "Modified \(signed.displayName)", lang: store.language)
                    if signed.isSigned && store.autoInstallAfterSign {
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
                AsyncAppIconView(urlString: app.iconURL, localURL: nil, fallbackName: app.name, size: 46, cornerRadius: 11)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        if isFavorite {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10))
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
                        if app.mirrors.count > 1 {
                            Text("+\(app.mirrors.count - 1)")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(palette.editPillBg)
                                .clipShape(Capsule())
                        }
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
            .padding(.vertical, 10.5)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)

            if showDivider {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)
                    .padding(.leading, 72)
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
