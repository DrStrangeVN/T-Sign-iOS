// language: Swift, file: LibraryView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var downloader: TurboDownloadManager
    @EnvironmentObject var signer: TSignEngine
    @Environment(\.tAppIOSPalette) var palette

    @Binding var pendingOTAItem: LocalIPAItem?

    enum Segment: Int, CaseIterable {
        case unsigned = 0
        case signed = 1
        case downloads = 2
    }

    struct SigningRequest: Identifiable {
        let id = UUID()
        let item: LocalIPAItem
        let initialOptions: SigningOptions?
    }

    @State private var segment: Segment = .unsigned
    @State private var searchText: String = ""
    @State private var showFileImporter: Bool = false
    @State private var showURLDownloader: Bool = false
    @State private var showWebBrowser: Bool = false
    @State private var directDownloadURL: String = ""
    @State private var signingRequest: SigningRequest?
    @State private var inspectTarget: LocalIPAItem?
    @State private var selectedIDs: Set<UUID> = []
    @State private var isSelectionMode: Bool = false
    @State private var showBatchSign: Bool = false
    @State private var shareURL: URL?
    @State private var errorMessage: String?

    private var availableUpdatesByBundleID: [String: InstalledAppUpdate] {
        var map: [String: InstalledAppUpdate] = [:]
        for upd in sourceEngine.availableAppUpdates(for: store.localIPAs) {
            map[upd.localIPA.bundleIdentifier.lowercased()] = upd
        }
        return map
    }

    private var filteredIPAs: [LocalIPAItem] {
        let wantSigned = (segment == .signed)
        var list = store.localIPAs.filter { $0.isSigned == wantSigned }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter {
                $0.displayName.localizedCaseInsensitiveContains(q)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(q)
            }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerRow

                        segmentBar

                        if segment == .downloads {
                            downloadsSection
                        } else {
                            ipaListSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 22)
                }
                .safeAreaInset(edge: .bottom) {
                    if isSelectionMode && !selectedIDs.isEmpty {
                        batchActionBar
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                            .padding(.bottom, 10)
                    } else {
                        TAppIOSFloatingSearchContainer(
                            text: $searchText,
                            placeholder: L10n.t("Lọc thư viện IPA...", "Filter IPA library...", lang: store.language),
                            palette: palette
                        )
                    }
                }
            }
            .navigationBarHidden(true)
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                handleImportedFiles(result)
            }
            .alert(L10n.t("Tải IPA từ URL trực tiếp", "Download IPA from URL", lang: store.language), isPresented: $showURLDownloader) {
                TextField("https://example.com/app.ipa", text: $directDownloadURL)
                Button(L10n.t("Tải ngay", "Download", lang: store.language)) {
                    if let url = URL(string: directDownloadURL.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        let name = url.deletingPathExtension().lastPathComponent
                        downloader.enqueue(title: name.isEmpty ? "Direct IPA" : name, subtitle: url.host ?? "URL", url: url)
                        segment = .downloads
                    }
                    directDownloadURL = ""
                }
                Button(L10n.t("Huỷ", "Cancel", lang: store.language), role: .cancel) { directDownloadURL = "" }
            }
            .sheet(item: $signingRequest) { req in
                SigningStudioSheet(item: req.item, initialOptions: req.initialOptions) { signedItem in
                    segment = .signed
                    if store.autoInstallAfterSign {
                        pendingOTAItem = signedItem
                    }
                }
            }
            .sheet(item: $inspectTarget) { item in
                IPAInspectorSheet(item: item)
            }
            .sheet(isPresented: $showBatchSign) {
                let items = store.localIPAs.filter { selectedIDs.contains($0.id) }
                BatchSignSheet(items: items) {
                    isSelectionMode = false
                    selectedIDs.removeAll()
                    segment = .signed
                }
            }
            .sheet(isPresented: $showWebBrowser) {
                WebSnifferBrowserView()
            }
            .sheet(item: Binding(
                get: { shareURL.map { ShareFileWrapper(url: $0) } },
                set: { if $0 == nil { shareURL = nil } }
            )) { wrapper in
                ActivityShareSheet(items: [wrapper.url])
            }
            .alert("T-Sign", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("Thư viện", "Library", lang: store.language))
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Text(L10n.t("Nhập, nhân bản, ký hàng loạt & cài OTA", "Import, clone, batch sign & OTA install", lang: store.language))
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()

            Button { showWebBrowser = true } label: {
                TAppIOSCircleToolbarButton(systemName: "safari.fill", palette: palette)
            }
            .buttonStyle(.plain)

            if segment != .downloads && !filteredIPAs.isEmpty {
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        isSelectionMode.toggle()
                        selectedIDs.removeAll()
                    }
                } label: {
                    TAppIOSCircleToolbarButton(
                        systemName: isSelectionMode ? "xmark" : "checklist",
                        palette: palette,
                        tint: isSelectionMode ? palette.accent : palette.primaryText
                    )
                }
                .buttonStyle(.plain)
            }

            Menu {
                Button { showFileImporter = true } label: {
                    Label(L10n.t("Nhập IPA từ Tệp (Files)", "Import IPA from Files", lang: store.language), systemImage: "folder.badge.plus")
                }
                Button { showURLDownloader = true } label: {
                    Label(L10n.t("Tải IPA từ đường dẫn URL", "Download from Direct URL", lang: store.language), systemImage: "link.badge.plus")
                }
                Button { showWebBrowser = true } label: {
                    Label(L10n.t("Mở Trình duyệt Bắt IPA", "Open Web IPA Sniffer", lang: store.language), systemImage: "safari.fill")
                }
            } label: {
                TAppIOSCircleToolbarButton(systemName: "plus", palette: palette, tint: palette.accent)
            }
        }
    }

    private var segmentBar: some View {
        let unsignedCount = store.localIPAs.filter { !$0.isSigned }.count
        let signedCount = store.localIPAs.filter { $0.isSigned }.count
        let dlCount = downloader.tasks.count

        return HStack(spacing: 5) {
            segBtn(.unsigned, L10n.t("Chưa ký", "Unsigned", lang: store.language) + " (\(unsignedCount))")
            segBtn(.signed, L10n.t("Đã ký", "Signed", lang: store.language) + " (\(signedCount))")
            segBtn(.downloads, L10n.t("Tải xuống", "Downloads", lang: store.language) + " (\(dlCount))")
        }
        .padding(5)
        .tAppBorderlessCard(palette: palette, cornerRadius: 15)
    }

    private func segBtn(_ seg: Segment, _ title: String) -> some View {
        let active = segment == seg
        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                segment = seg
                isSelectionMode = false
                selectedIDs.removeAll()
            }
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: active ? .bold : .medium).monospacedDigit())
                .foregroundStyle(active ? .white : palette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(active ? palette.accent : palette.cardSecondary)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var ipaListSection: some View {
        Group {
            if filteredIPAs.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: segment == .signed ? "checkmark.seal" : "shippingbox")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Text(segment == .signed
                         ? L10n.t("Chưa có ứng dụng nào được ký", "No signed apps yet", lang: store.language)
                         : L10n.t("Chưa có file IPA. Chạm + để nhập hoặc tải từ tab Khám phá.", "No IPAs yet. Tap + to import or download from Discover.", lang: store.language))
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .padding(.horizontal, 20)
                .tAppBorderlessCard(palette: palette)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(filteredIPAs) { item in
                        let appUpdate = availableUpdatesByBundleID[item.bundleIdentifier.lowercased()]
                        LocalIPACard(
                            item: item,
                            updateAvailableVersion: appUpdate?.latestVersion,
                            language: store.language,
                            isSelectionMode: isSelectionMode,
                            isSelected: selectedIDs.contains(item.id),
                            onToggleSelect: {
                                if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                                else { selectedIDs.insert(item.id) }
                            },
                            onSign: { signingRequest = SigningRequest(item: item, initialOptions: nil) },
                            onClone: { signingRequest = SigningRequest(item: item, initialOptions: cloneOptions(for: item)) },
                            onInstall: { pendingOTAItem = item },
                            onInspect: { inspectTarget = item },
                            onShare: { shareURL = store.ipaURL(for: item) },
                            onDelete: { store.deleteIPA(item) }
                        )
                    }
                }
            }
        }
    }

    private func cloneOptions(for item: LocalIPAItem) -> SigningOptions {
        var opts = SigningOptions.fromDefaults(store.signingDefaults)
        opts.displayName = "\(item.displayName) 2"
        let suffix = String(UUID().uuidString.prefix(4)).lowercased()
        opts.bundleIdentifier = "\(item.bundleIdentifier).clone.\(suffix)"
        opts.version = item.version
        opts.iconBadgeText = "2"
        return opts
    }

    private var downloadsSection: some View {
        Group {
            if downloader.tasks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Text(L10n.t("Hàng đợi tải trống", "Download queue is empty", lang: store.language))
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .tAppBorderlessCard(palette: palette)
            } else {
                VStack(spacing: 10) {
                    HStack {
                        Spacer()
                        Button(L10n.t("Xoá mục đã xong", "Clear Finished", lang: store.language)) {
                            downloader.clearCompleted()
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    }
                    ForEach(downloader.tasks) { task in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                AsyncAppIconView(urlString: task.iconURL, localURL: nil, fallbackName: task.title, size: 42, cornerRadius: 10)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(task.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(palette.primaryText)
                                    Text(task.errorMessage ?? task.formattedProgress)
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(task.state == .failed ? palette.danger : palette.secondaryText)
                                }
                                Spacer()
                                if task.state == .downloading {
                                    Text(task.formattedSpeed)
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(palette.accent)
                                    Button { downloader.pause(id: task.id) } label: {
                                        Image(systemName: "pause.circle.fill").font(.system(size: 22)).foregroundStyle(palette.secondaryText)
                                    }
                                    .buttonStyle(.plain)
                                } else if task.state == .paused {
                                    Button { downloader.resume(id: task.id) } label: {
                                        Image(systemName: "play.circle.fill").font(.system(size: 22)).foregroundStyle(palette.accent)
                                    }
                                    .buttonStyle(.plain)
                                } else if task.state == .completed {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.success)
                                }
                                Button { downloader.cancel(id: task.id) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(palette.secondaryText)
                                }
                                .buttonStyle(.plain)
                            }
                            if task.state == .downloading || task.state == .paused {
                                ProgressView(value: task.progress)
                                    .tint(palette.accent)
                            }
                        }
                        .padding(14)
                        .tAppBorderlessCard(palette: palette)
                    }
                }
            }
        }
    }

    private var batchActionBar: some View {
        Button {
            showBatchSign = true
        } label: {
            HStack {
                Image(systemName: "signature")
                Text(L10n.t("Ký hàng loạt \(selectedIDs.count) ứng dụng", "Batch Sign \(selectedIDs.count) Apps", lang: store.language))
                    .font(.system(size: 15, weight: .bold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(palette.accent)
            .clipShape(Capsule())
            .shadow(color: palette.controlShadow, radius: 12, y: 4)
        }
        .buttonStyle(.plain)
    }

    private func handleImportedFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let ext = url.pathExtension.lowercased()
                if ext == "ipa" || ext == "tipa" || ext == "zip" {
                    do {
                        _ = try ArchiveAndDebTool.importIPA(from: url, into: store)
                        segment = .unsigned
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                } else {
                    errorMessage = L10n.t("Định dạng chưa hỗ trợ: .\(ext)", "Unsupported file: .\(ext)", lang: store.language)
                }
            }
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}

private struct LocalIPACard: View {
    let item: LocalIPAItem
    let updateAvailableVersion: String?
    let language: AppLanguage
    let isSelectionMode: Bool
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onSign: () -> Void
    let onClone: () -> Void
    let onInstall: () -> Void
    let onInspect: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void

    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette

    var body: some View {
        HStack(spacing: 12) {
            if isSelectionMode {
                Button(action: onToggleSelect) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                }
                .buttonStyle(.plain)
            }

            AsyncAppIconView(
                urlString: nil,
                localURL: store.iconURL(for: item),
                fallbackName: item.displayName,
                size: 50,
                cornerRadius: 13
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.displayName)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    if let newVer = updateAvailableVersion {
                        Text("-> v\(newVer)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(palette.accent))
                    }
                }

                Text(item.bundleIdentifier)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text("v\(item.version)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.accent)
                    Text(item.formattedSize)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                    if let certName = item.signedWithCertName {
                        Text(certName)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.success)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 6)

            if !isSelectionMode {
                Button(action: item.isSigned ? onInstall : onSign) {
                    Text(item.isSigned ? L10n.t("Cài đặt", "Install", lang: language) : L10n.t("Ký", "Sign", lang: language))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Menu {
                    Button(action: onSign) {
                        Label(L10n.t("Ký lại / Tuỳ chỉnh", "Re-sign / Customize", lang: language), systemImage: "signature")
                    }
                    Button(action: onClone) {
                        Label(L10n.t("Nhân bản ứng dụng (Clone + Badge)", "Clone App (New ID + Badge)", lang: language), systemImage: "doc.on.doc")
                    }
                    if item.isSigned {
                        Button(action: onInstall) {
                            Label(L10n.t("Cài đặt OTA", "Install via OTA", lang: language), systemImage: "arrow.down.app")
                        }
                    }
                    Button(action: onInspect) {
                        Label(L10n.t("Kiểm tra Mach-O & Chi tiết", "Inspect Mach-O & Info", lang: language), systemImage: "magnifyingglass")
                    }
                    Button(action: onShare) {
                        Label(L10n.t("Xuất file .ipa", "Export .ipa", lang: language), systemImage: "square.and.arrow.up")
                    }
                    Divider()
                    Button(role: .destructive, action: onDelete) {
                        Label(L10n.t("Xoá IPA", "Delete IPA", lang: language), systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .padding(13)
        .tAppBorderlessCard(palette: palette)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelectionMode { onToggleSelect() }
            else { onInspect() }
        }
    }
}

struct ShareFileWrapper: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
