// language: Swift, file: LibraryView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var downloader: TurboDownloadManager
    @EnvironmentObject var signer: TSignEngine
    @EnvironmentObject var updater: AppUpdateManager
    @Environment(\.tAppIOSPalette) var palette

    @Binding var selectedTab: Int
    @Binding var pendingOTAItem: LocalIPAItem?
    @Binding var quickInstallPayload: QuickInstallPayload?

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

    struct LibraryCertPrompt: Identifiable {
        let id = UUID()
        let p12URL: URL
        let provisionURL: URL?
        let hint: String?
    }

    @State private var segment: Segment = .unsigned
    @State private var searchText: String = ""
    @State private var pickerRequest: DocumentPickerSheetRequest?
    @State private var showURLDownloader: Bool = false
    @State private var showWebBrowser: Bool = false
    @State private var directDownloadURL: String = ""
    @State private var signingRequest: SigningRequest?
    @State private var inspectTarget: LocalIPAItem?
    @State private var selectedIDs: Set<UUID> = []
    @State private var isSelectionMode: Bool = false
    @State private var showBatchSign: Bool = false
    @State private var showBulkInstall: Bool = false
    @State private var isImportingFiles: Bool = false
    @State private var certPrompt: LibraryCertPrompt?
    @State private var shareURL: URL?
    @State private var alertMessage: String?

    private var availableUpdatesByBundleID: [String: InstalledAppUpdate] {
        var map: [String: InstalledAppUpdate] = [:]
        for upd in sourceEngine.cachedAppUpdates {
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

                List {
                    if let update = updater.availableUpdate {
                        Section {
                            AppUpdateBanner(
                                update: update,
                                onTapUpdate: { updater.showUpdateSheet = true },
                                onTapDismiss: { updater.skipUpdate(update, store: store) }
                            )
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    Section {
                        activeCertificateBanner
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    if isImportingFiles {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView().tint(palette.accent)
                                Text(L10n.t("Đang nhập & phân tích IPA...", "Importing & indexing IPA...", lang: store.language))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 14)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    Section {
                        Picker("", selection: $segment) {
                            let unsignedCount = store.localIPAs.filter { !$0.isSigned }.count
                            let signedCount = store.localIPAs.filter { $0.isSigned }.count
                            let dlCount = downloader.tasks.count
                            Text(L10n.t("Chưa ký (\(unsignedCount))", "Unsigned (\(unsignedCount))", lang: store.language)).tag(Segment.unsigned)
                            Text(L10n.t("Đã ký (\(signedCount))", "Signed (\(signedCount))", lang: store.language)).tag(Segment.signed)
                            Text(L10n.t("Tải về (\(dlCount))", "Queue (\(dlCount))", lang: store.language)).tag(Segment.downloads)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: segment) { _, _ in
                            TSignHaptics.selection()
                            isSelectionMode = false
                            selectedIDs.removeAll()
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    if segment == .downloads {
                        downloadsListSection
                    } else {
                        ipaListSections
                    }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(12)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, isSelectionMode && !selectedIDs.isEmpty ? 88 : 28, for: .scrollContent)

                if isSelectionMode && !selectedIDs.isEmpty {
                    batchActionBar
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            .navigationTitle(L10n.t("Thư viện", "Library", lang: store.language))
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: L10n.t("Tìm IPA, Bundle ID...", "Search IPA, Bundle ID...", lang: store.language)
            )
            .toolbar {
                if segment != .downloads && !filteredIPAs.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(isSelectionMode
                               ? L10n.t("Xong", "Done", lang: store.language)
                               : L10n.t("Chọn", "Select", lang: store.language)) {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                isSelectionMode.toggle()
                                selectedIDs.removeAll()
                            }
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showWebBrowser = true } label: {
                        Image(systemName: "safari")
                    }
                    Menu {
                        Button {
                            pickerRequest = DocumentPickerSheetRequest(
                                allowedTypes: TSignDocumentPicker.allFiles,
                                allowsMultipleSelection: true
                            ) { urls in
                                handleImportedFiles(urls)
                            }
                        } label: {
                            Label(L10n.t("Nhập IPA từ Tệp (Files)", "Import IPA from Files", lang: store.language), systemImage: "folder.badge.plus")
                        }
                        Button { showURLDownloader = true } label: {
                            Label(L10n.t("Tải IPA từ đường dẫn URL", "Download from Direct URL", lang: store.language), systemImage: "link.badge.plus")
                        }
                        Button { showWebBrowser = true } label: {
                            Label(L10n.t("Mở Trình duyệt Bắt IPA", "Open Web IPA Sniffer", lang: store.language), systemImage: "safari.fill")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $pickerRequest) { req in
                TSignDocumentPicker(allowedTypes: req.allowedTypes, allowsMultipleSelection: req.allowsMultipleSelection, onPick: req.onPick)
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
                SigningStudioSheet(item: req.item, initialOptions: req.initialOptions) { resultItem in
                    if resultItem.isSigned {
                        segment = .signed
                        if store.autoInstallAfterSign {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                                pendingOTAItem = resultItem
                            }
                        }
                    } else {
                        segment = .unsigned
                        let msg = L10n.t(
                            "Đã sửa & đóng gói \(resultItem.displayName) vào mục Chưa ký (không ký chữ ký mã). Bạn có thể xuất tệp hoặc ký trước khi cài OTA.",
                            "Modified & repacked \(resultItem.displayName) into Unsigned (not code-signed). Export the .ipa or sign it before OTA install.",
                            lang: store.language
                        )
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                            alertMessage = msg
                        }
                    }
                }
            }
            .sheet(item: $certPrompt) { prompt in
                ImportCertSheet(
                    preselectedP12URL: prompt.p12URL,
                    preselectedProvisionURL: prompt.provisionURL,
                    initialHint: prompt.hint
                )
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
            .sheet(isPresented: $showBulkInstall) {
                let items = store.localIPAs.filter { selectedIDs.contains($0.id) }
                BulkInstallSheet(items: items)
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
            .alert("T-Sign", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private var activeCertificateBanner: some View {
        Button {
            selectedTab = 3
        } label: {
            HStack(spacing: 12) {
                if let cert = store.activeCertificate {
                    let statusDotColor: Color = {
                        switch cert.ocspStatus {
                        case .valid: return palette.success
                        case .revoked, .expired: return palette.danger
                        case .error: return palette.warning
                        case .unknown: return cert.isExpired ? palette.danger : palette.accent
                        }
                    }()

                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.accent.opacity(0.14))
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.accent)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Circle().fill(statusDotColor).frame(width: 7, height: 7)
                            Text(cert.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                        }
                        Text("\(cert.teamName) · \(cert.profileType) · \(cert.daysRemaining) " + L10n.t("ngày", "days", lang: store.language))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                    TAppIOSChevronCircle(palette: palette, size: 22)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.warning.opacity(0.14))
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.warning)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("Chưa có chứng chỉ ký", "No Active Signing Certificate", lang: store.language))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Text(L10n.t("Ký mặc định Ad-Hoc · Chạm để nhập .p12 / .zip", "Using Ad-Hoc mode · Tap to import .p12 / .zip", lang: store.language))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    TAppIOSChevronCircle(palette: palette, size: 22)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var ipaListSections: some View {
        if filteredIPAs.isEmpty {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: segment == .signed ? "checkmark.seal" : "shippingbox")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Text(segment == .signed
                         ? L10n.t("Chưa có ứng dụng nào được ký", "No signed apps yet", lang: store.language)
                         : L10n.t("Chưa có file IPA. Chạm + để nhập từ Tệp hoặc tải từ Kho nguồn.", "No IPAs yet. Tap + to import or download from Sources.", lang: store.language))
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .padding(.horizontal, 20)
                .tAppBorderlessCard(palette: palette, cornerRadius: 16)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
            Section {
                ForEach(filteredIPAs) { item in
                    let appUpdate = availableUpdatesByBundleID[item.bundleIdentifier.lowercased()]
                    LocalIPARow(
                        item: item,
                        updateAvailableVersion: appUpdate?.latestVersion,
                        language: store.language,
                        isSelectionMode: isSelectionMode,
                        isSelected: selectedIDs.contains(item.id),
                        showDivider: false,
                        onToggleSelect: {
                            TSignHaptics.selection()
                            if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                            else { selectedIDs.insert(item.id) }
                        },
                        onSign: {
                            TSignHaptics.light()
                            signingRequest = SigningRequest(item: item, initialOptions: nil)
                        },
                        onQuickInstall: {
                            TSignHaptics.medium()
                            quickInstallPayload = QuickInstallPayload(source: .localIPA(item, autoStart: true))
                        },
                        onClone: {
                            TSignHaptics.light()
                            signingRequest = SigningRequest(item: item, initialOptions: cloneOptions(for: item))
                        },
                        onInstall: {
                            TSignHaptics.medium()
                            pendingOTAItem = item
                        },
                        onInspect: { inspectTarget = item },
                        onShare: { shareURL = store.ipaURL(for: item) },
                        onDelete: {
                            TSignHaptics.warning()
                            store.deleteIPA(item)
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(palette.card)
                    .listRowSeparatorTint(palette.divider)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            TSignHaptics.medium()
                            if item.isSigned {
                                pendingOTAItem = item
                            } else {
                                quickInstallPayload = QuickInstallPayload(source: .localIPA(item, autoStart: true))
                            }
                        } label: {
                            Label(
                                item.isSigned ? L10n.t("Cài OTA", "Install", lang: store.language) : L10n.t("Cài luôn", "Quick", lang: store.language),
                                systemImage: item.isSigned ? "arrow.down.app.fill" : "bolt.fill"
                            )
                        }
                        .tint(palette.accent)

                        Button {
                            TSignHaptics.light()
                            signingRequest = SigningRequest(item: item, initialOptions: nil)
                        } label: {
                            Label(L10n.t("Phòng ký", "Studio", lang: store.language), systemImage: "signature")
                        }
                        .tint(Color(tAppHex: 0x3D68FF))
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            TSignHaptics.warning()
                            store.deleteIPA(item)
                        } label: {
                            Label(L10n.t("Xoá", "Delete", lang: store.language), systemImage: "trash")
                        }

                        Button {
                            TSignHaptics.light()
                            shareURL = store.ipaURL(for: item)
                        } label: {
                            Label(L10n.t("Xuất", "Share", lang: store.language), systemImage: "square.and.arrow.up")
                        }
                        .tint(Color(tAppHex: 0x0EA5E9))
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

    @ViewBuilder
    private var downloadsListSection: some View {
        if downloader.tasks.isEmpty {
            Section {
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
                .tAppBorderlessCard(palette: palette, cornerRadius: 16)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
            Section {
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
                    .padding(.vertical, 6)
                    .listRowBackground(palette.card)
                    .listRowSeparatorTint(palette.divider)
                }
            } header: {
                HStack {
                    Text(L10n.t("Tải nền (Background)", "Background Queue", lang: store.language))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .textCase(nil)
                    Spacer()
                    Button(L10n.t("Xoá mục đã xong", "Clear Finished", lang: store.language)) {
                        downloader.clearCompleted()
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .textCase(nil)
                }
            }
        }
    }

    private var batchActionBar: some View {
        HStack(spacing: 10) {
            Button {
                showBatchSign = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "signature")
                    Text(L10n.t("Ký (\(selectedIDs.count))", "Sign (\(selectedIDs.count))", lang: store.language))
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

            if segment == .signed {
                Button {
                    showBulkInstall = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.app.fill")
                        Text(L10n.t("Cài (\(selectedIDs.count))", "Install (\(selectedIDs.count))", lang: store.language))
                            .font(.system(size: 15, weight: .bold))
                    }
                    .foregroundStyle(palette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(palette.card)
                    .clipShape(Capsule())
                    .shadow(color: palette.controlShadow, radius: 12, y: 4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func handleImportedFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let copies = urls.map { TSignDocumentPicker.copyToTempSandbox($0, tempDir: store.tempDir) }
        isImportingFiles = true
        Task {
            defer { isImportingFiles = false }
            for localCopy in copies {
                defer { try? FileManager.default.removeItem(at: localCopy) }
                let ext = localCopy.pathExtension.lowercased()
                if ext == "ipa" || ext == "tipa" || ext == "zip" {
                    do {
                        _ = try await ArchiveAndDebTool.importIPAAsync(from: localCopy, into: store)
                        segment = .unsigned
                    } catch {
                        if ext == "zip" {
                            do {
                                let cert = try await MobileProvisionParser.importCertificatePackAsync(from: localCopy, into: store)
                                selectedTab = 3
                                alertMessage = L10n.t("Đây là gói chứng chỉ — đã nhập \(cert.name) vào tab Chứng chỉ.", "Detected cert pack — imported \(cert.name).", lang: store.language)
                            } catch CertImportError.passwordRequiredForPack(let p12URL, let provURL) {
                                let hint = L10n.t(
                                    "Phát hiện gói chứng chỉ .zip cần mật khẩu. Nhập mật khẩu P12 bên dưới để hoàn tất.",
                                    "Detected password-protected cert pack .zip. Enter the P12 password below.",
                                    lang: store.language
                                )
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                                    certPrompt = LibraryCertPrompt(p12URL: p12URL, provisionURL: provURL, hint: hint)
                                }
                            } catch {
                                alertMessage = error.localizedDescription
                            }
                        } else {
                            alertMessage = error.localizedDescription
                        }
                    }
                } else {
                    alertMessage = L10n.t("Định dạng chưa hỗ trợ: .\(ext)", "Unsupported file: .\(ext)", lang: store.language)
                }
            }
        }
    }
}

private struct LocalIPARow: View {
    let item: LocalIPAItem
    let updateAvailableVersion: String?
    let language: AppLanguage
    let isSelectionMode: Bool
    let isSelected: Bool
    let showDivider: Bool
    let onToggleSelect: () -> Void
    let onSign: () -> Void
    let onQuickInstall: () -> Void
    let onClone: () -> Void
    let onInstall: () -> Void
    let onInspect: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void

    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette

    private var metadataLine: Text {
        var result = Text("v\(item.version)")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundColor(palette.accent)
        result = result + Text(" · \(item.formattedSize)")
            .font(.system(size: 11).monospacedDigit())
            .foregroundColor(palette.secondaryText)
        if let minOS = item.minOSVersion, !minOS.isEmpty {
            result = result + Text(" · iOS \(minOS)+")
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundColor(palette.secondaryText)
        }
        if let certName = item.signedWithCertName {
            result = result + Text(" · \(certName)")
                .font(.system(size: 11))
                .foregroundColor(item.isSigned ? palette.success : palette.accent)
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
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
                    size: 46,
                    cornerRadius: 11
                )

                VStack(alignment: .leading, spacing: 2.5) {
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

                    metadataLine
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }

                Spacer(minLength: 6)

                if !isSelectionMode {
                    Button(action: item.isSigned ? onInstall : onQuickInstall) {
                        Label(
                            item.isSigned ? L10n.t("Cài đặt", "Install", lang: language) : L10n.t("Cài luôn", "Install", lang: language),
                            systemImage: item.isSigned ? "arrow.down.app" : "bolt.fill"
                        )
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(palette.accent)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(2)

                    Menu {
                        Button(action: onSign) {
                            Label(item.isSigned ? L10n.t("Ký lại / Tuỳ chỉnh", "Re-sign / Customize", lang: language) : L10n.t("Tuỳ chỉnh & Ký (Studio)", "Customize & Sign (Studio)", lang: language), systemImage: "signature")
                        }
                        if !item.isSigned {
                            Button(action: onQuickInstall) {
                                Label(L10n.t("Ký & Cài luôn", "Quick Sign & Install", lang: language), systemImage: "bolt.fill")
                            }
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
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 20))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelectionMode { onToggleSelect() }
                else { onInspect() }
            }

            if showDivider {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)
                    .padding(.leading, 72)
            }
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
