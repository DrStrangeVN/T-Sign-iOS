// language: Swift, file: SigningStudioSheet.swift, target: iOS 17+ / Swift 5.9

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct SigningStudioSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var signer: TSignEngine
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let item: LocalIPAItem
    var initialOptions: SigningOptions? = nil
    let onSigned: (LocalIPAItem) -> Void

    enum StudioTab: Int, CaseIterable {
        case basic = 0
        case plist = 1
        case binaries = 2
        case advanced = 3

        func title(_ lang: AppLanguage) -> String {
            switch (self, lang) {
            case (.basic, .vi): return "Cơ bản"
            case (.basic, .en): return "General"
            case (.plist, .vi): return "Info.plist"
            case (.plist, .en): return "Info.plist"
            case (.binaries, .vi): return "PlugIns & Dylib"
            case (.binaries, .en): return "Binaries"
            case (.advanced, .vi): return "Nâng cao"
            case (.advanced, .en): return "Advanced"
            }
        }
    }

    enum StudioMode: Int, CaseIterable {
        case quick = 0
        case expert = 1
    }

    @State private var studioMode: StudioMode = .quick
    @State private var activeTab: StudioTab = .basic
    @State private var options = SigningOptions()
    @State private var selectedCertID: UUID?
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var presetName: String = ""
    @State private var showSavePresetAlert: Bool = false
    @State private var errorMessage: String?

    // Info.plist custom KV & URL schemes inputs
    @State private var newScheme: String = ""
    @State private var newPlistKey: String = ""
    @State private var newPlistType: PlistValueType = .string
    @State private var newPlistStringVal: String = ""
    @State private var newPlistBoolVal: Bool = true
    @State private var newPlistIntVal: String = "0"

    // Deep inspection
    @State private var inspection: BundleInspectionResult?
    @State private var isInspecting: Bool = false
    @State private var customEntitlementsText: String = ""
    @State private var pickerRequest: DocumentPickerSheetRequest?

    // Dylib path rewrite
    @State private var dylibRewriteOld: String = ""
    @State private var dylibRewriteNew: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        appHeaderCard

                        Picker("", selection: $studioMode) {
                            Text(L10n.t("Nhanh (Cơ bản)", "Quick Mode", lang: store.language)).tag(StudioMode.quick)
                            Text(L10n.t("Chuyên gia (4 tab)", "Expert Mode", lang: store.language)).tag(StudioMode.expert)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: studioMode) { _, _ in
                            TSignHaptics.selection()
                        }

                        if studioMode == .quick {
                            certificateSection
                            identitySection
                            if !store.tweaks.isEmpty {
                                tweakInjectionSection
                            }
                            if !store.presets.isEmpty { presetsSection }
                        } else {
                            studioTabStrip

                            switch activeTab {
                            case .basic:
                                certificateSection
                                identitySection
                                compressionSection
                                if !store.presets.isEmpty { presetsSection }
                            case .plist:
                                capabilitiesSection
                                appearanceSection
                                urlSchemesSection
                                customPlistSection
                            case .binaries:
                                machOSummaryCard
                                plugInsSection
                                frameworksAndExportSection
                                tweakInjectionSection
                                if !item.dylibs.isEmpty || !(inspection?.linkedDylibs.isEmpty ?? true) {
                                    existingDylibsSection
                                }
                            case .advanced:
                                entitlementsOverrideSection
                                extraSigningFlagsSection
                            }
                        }

                        if signer.isSigning {
                            VStack(spacing: 8) {
                                ProgressView(value: signer.progress)
                                    .tint(palette.accent)
                                Text(signer.statusText)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .padding(14)
                            .tAppBorderlessCard(palette: palette)
                        }

                        Button {
                            runSign()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: primaryActionIcon)
                                Text(primaryActionTitle)
                                    .font(.system(size: 16, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(palette.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(signer.isSigning)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.t("Phòng Ký T-Sign", "Signing Studio", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Huỷ", "Cancel", lang: store.language)) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSavePresetAlert = true } label: {
                        Image(systemName: "bookmark.fill")
                    }
                }
            }
            .onAppear {
                if let initialOptions {
                    options = initialOptions
                } else {
                    options = SigningOptions.fromDefaults(store.signingDefaults)
                    options.displayName = store.signingDefaults.displayNameReplacements[item.bundleIdentifier] ?? item.displayName
                    options.bundleIdentifier = store.signingDefaults.bundleIDReplacements[item.bundleIdentifier] ?? item.bundleIdentifier
                    options.version = item.version
                    options.minOSVersion = item.minOSVersion ?? ""
                }
                selectedCertID = store.selectedCertificateID ?? store.certificates.first?.id
                if selectedCertID == nil && options.signingMode == .certificate {
                    options.adHocSign = true
                    options.signingMode = .adHoc
                } else {
                    options.adHocSign = (options.signingMode == .adHoc)
                }
                customEntitlementsText = options.customEntitlementsXML ?? ""
            }
            .task {
                await loadDeepInspection()
            }
            .onChange(of: photoPickerItem) { _, newItem in
                Task {
                    if let data = try? await newItem?.loadTransferable(type: Data.self) {
                        options.customIconData = data
                    }
                }
            }
            .sheet(item: $pickerRequest) { req in
                TSignDocumentPicker(allowedTypes: req.allowedTypes, allowsMultipleSelection: req.allowsMultipleSelection, onPick: req.onPick)
            }
            .alert(L10n.t("Lưu cấu hình ký mẫu", "Save Signing Preset", lang: store.language), isPresented: $showSavePresetAlert) {
                TextField(L10n.t("Tên mẫu (vd: Clone + NoWatch)", "Preset name", lang: store.language), text: $presetName)
                Button(L10n.t("Lưu", "Save", lang: store.language)) {
                    let name = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty {
                        store.presets.insert(SigningPreset(name: name, options: options), at: 0)
                        store.savePresets()
                    }
                    presetName = ""
                }
                Button(L10n.t("Huỷ", "Cancel", lang: store.language), role: .cancel) { presetName = "" }
            }
            .alert("T-Sign", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var selectedCertificate: CertificateRecord? {
        guard options.signingMode == .certificate else { return nil }
        if let id = selectedCertID {
            return store.certificates.first(where: { $0.id == id })
        }
        return store.activeCertificate
    }

    private var primaryActionIcon: String {
        options.signingMode == .onlyModify ? "wrench.and.screwdriver.fill" : "signature"
    }

    private var primaryActionTitle: String {
        if options.signingMode == .onlyModify {
            return L10n.t("Chỉ sửa & Đóng gói IPA", "Modify & Repack IPA", lang: store.language)
        }
        return store.autoInstallAfterSign
            ? L10n.t("Ký & Cài đặt ngay", "Sign & Install Now", lang: store.language)
            : L10n.t("Bắt đầu ký IPA", "Start Signing IPA", lang: store.language)
    }

    private var studioTabStrip: some View {
        HStack(spacing: 5) {
            ForEach(StudioTab.allCases, id: \.rawValue) { tab in
                let active = activeTab == tab
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                        activeTab = tab
                    }
                } label: {
                    Text(tab.title(store.language))
                        .font(.system(size: 12, weight: active ? .bold : .medium))
                        .foregroundStyle(active ? .white : palette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(active ? palette.accent : palette.cardSecondary)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .tAppBorderlessCard(palette: palette, cornerRadius: 14)
    }

    private var appHeaderCard: some View {
        let iconURL = store.iconURL(for: item)
        return HStack(spacing: 14) {
            PhotosPicker(selection: $photoPickerItem, matching: .images) {
                ZStack(alignment: .bottomTrailing) {
                    if let data = options.customIconData, let img = UIImage(data: data) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    } else {
                        AsyncAppIconView(urlString: nil, localURL: iconURL, fallbackName: item.displayName, size: 64, cornerRadius: 15)
                    }
                    Image(systemName: "camera.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.accent)
                        .background(Circle().fill(palette.card))
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(options.displayName.isEmpty ? item.displayName : options.displayName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Text("\(item.formattedSize) · v\(item.version)")
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
                Text(L10n.t("Chạm biểu tượng để đổi Icon ứng dụng", "Tap icon to replace app artwork", lang: store.language))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.accent)
            }
            Spacer()
        }
        .padding(14)
        .tAppBorderlessCard(palette: palette)
    }

    private var certificateSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Chế độ & Chứng chỉ ký", "Signing Mode & Certificate", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                Picker("", selection: $options.signingMode) {
                    ForEach(SigningExecutionMode.allCases, id: \.rawValue) { mode in
                        Text(mode.label(store.language)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(12)
                .onChange(of: options.signingMode) { _, newMode in
                    options.adHocSign = (newMode == .adHoc)
                }

                if options.signingMode == .onlyModify {
                    divider
                    Text(L10n.t("Chỉ sửa Info.plist, Icon, PlugIns, Tweak và đóng gói lại IPA mà không ký chữ ký mã.", "Modifies Info.plist, Icon, PlugIns & Tweaks and repacks IPA without code signing.", lang: store.language))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .padding(14)
                } else if options.signingMode == .certificate {
                    divider
                    if store.certificates.isEmpty {
                        Text(L10n.t("Chưa có chứng chỉ nào. Vào tab Chứng chỉ để nhập .p12 hoặc gói .zip.", "No certificates imported yet.", lang: store.language))
                            .font(.system(size: 13))
                            .foregroundStyle(palette.warning)
                            .padding(14)
                    } else {
                        ForEach(Array(store.certificates.enumerated()), id: \.element.id) { idx, cert in
                            Button { selectedCertID = cert.id } label: {
                                HStack(spacing: 10) {
                                    TAppIOSStatusDot(active: cert.ocspStatus == .valid || (!cert.isExpired && cert.matchesProvisionProfile != false))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cert.name)
                                            .font(.system(size: 14.5, weight: .medium))
                                            .foregroundStyle(palette.primaryText)
                                        HStack(spacing: 6) {
                                            Text("\(cert.teamName) · \(cert.daysRemaining)d · \(cert.ocspStatus.label(store.language))")
                                                .font(.system(size: 11.5).monospacedDigit())
                                                .foregroundStyle(palette.secondaryText)
                                            Text(cert.explicitBundleID != nil ? "Explicit" : "Wildcard")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(cert.explicitBundleID != nil ? palette.success : palette.accent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background((cert.explicitBundleID != nil ? palette.success : palette.accent).opacity(0.12))
                                                .clipShape(Capsule())
                                            if cert.matchesProvisionProfile == false {
                                                Text(L10n.t("Không khớp!", "Mismatch!", lang: store.language))
                                                    .font(.system(size: 10.5, weight: .bold))
                                                    .foregroundStyle(palette.danger)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: selectedCertID == cert.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedCertID == cert.id ? palette.accent : palette.secondaryText)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                            .buttonStyle(.plain)
                            if idx < store.certificates.count - 1 { divider }
                        }
                    }
                }
            }
        }
    }

    private var identitySection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Thông tin định danh & PPQ", "Bundle Identity & PPQ", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                inputRow(L10n.t("Tên hiển thị", "Display Name", lang: store.language), text: $options.displayName)
                divider
                HStack {
                    inputRow("Bundle ID", text: $options.bundleIdentifier)
                    if selectedCertificate?.explicitBundleID == nil {
                        Button {
                            let suffix = String(UUID().uuidString.prefix(5)).lowercased()
                            options.bundleIdentifier += ".\(suffix)"
                        } label: {
                            Text("PPQ")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(palette.editPillBg)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 14)
                    }
                }
                if options.signingMode == .certificate, let explicitID = selectedCertificate?.explicitBundleID {
                    divider
                    Button {
                        TSignHaptics.selection()
                        options.bundleIdentifier = explicitID
                        options.ppqProtection = false
                        options.ppqRandomSuffix = false
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: options.bundleIdentifier == explicitID ? "checkmark.seal.fill" : "person.text.rectangle.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.success)
                            Text(L10n.t("Dùng Bundle ID chứng chỉ: \(explicitID)", "Use certificate Bundle ID: \(explicitID)", lang: store.language))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.success)
                                .lineLimit(2)
                                .minimumScaleFactor(0.84)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(palette.success.opacity(0.08))
                    }
                    .buttonStyle(.plain)
                }
                divider
                inputRow(L10n.t("Phiên bản", "Version", lang: store.language), text: $options.version)
                divider
                inputRow(L10n.t("iOS Tối thiểu", "Min iOS", lang: store.language), text: $options.minOSVersion)
                divider
                inputRow(
                    L10n.t("Nhãn Clone", "Icon Badge", lang: store.language),
                    text: Binding(
                        get: { options.iconBadgeText ?? "" },
                        set: { options.iconBadgeText = $0.isEmpty ? nil : $0 }
                    )
                )
                divider
                toggleRow(L10n.t("Bảo vệ PPQ tự động", "Auto PPQ Protection", lang: store.language), binding: $options.ppqProtection)
                Text(L10n.t("PPQ tự thêm hậu tố ngẫu nhiên vào Bundle ID để tránh trùng App ID trên máy chủ Apple khi dùng chứng chỉ chung.", "PPQ appends a unique suffix to Bundle ID to avoid Apple server App ID collisions on shared certs.", lang: store.language))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
    }

    private var compressionSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Mức nén đóng gói IPA", "IPA ZIP Compression", lang: store.language),
            palette: palette
        ) {
            HStack(spacing: 6) {
                ForEach(ZipCompressionLevel.allCases, id: \.rawValue) { level in
                    let active = options.compressionLevel == level
                    Button { options.compressionLevel = level } label: {
                        Text(level.label(store.language))
                            .font(.system(size: 11.5, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? .white : palette.primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(active ? palette.accent : palette.cardSecondary)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
    }

    private var capabilitiesSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Cấu hình Info.plist nhanh", "Quick Info.plist Flags", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                toggleRow(L10n.t("Bật chia sẻ tệp (Files App)", "Enable File Sharing (UIFileSharing)", lang: store.language), binding: $options.enableFileSharing)
                divider
                toggleRow(L10n.t("Hỗ trợ Document Browser", "Supports Document Browser", lang: store.language), binding: $options.supportsDocumentBrowser)
                divider
                toggleRow(L10n.t("Hỗ trợ đa nhiệm iPad", "Enable iPad Support", lang: store.language), binding: $options.enableiPadSupport)
                divider
                toggleRow(L10n.t("Toàn màn hình (UIRequiresFullScreen)", "Force Full Screen", lang: store.language), binding: $options.forceFullscreen)
                divider
                toggleRow(L10n.t("Xoá giới hạn thiết bị (UISupportedDevices)", "Remove SupportedDevices Limit", lang: store.language), binding: $options.removeSupportedDevices)
                divider
                toggleRow(L10n.t("Xoá MinimumOSVersion", "Remove MinimumOSVersion", lang: store.language), binding: $options.removeMinimumOSVersion)
                divider
                toggleRow(L10n.t("Mở khoá 120Hz ProMotion", "Enable 120Hz ProMotion", lang: store.language), binding: $options.disableMinFrameDuration)
                divider
                toggleRow(L10n.t("Bật Chế độ Game (GCSupportsGameMode)", "Enable iOS Game Mode", lang: store.language), binding: $options.enableGameMode)
                divider
                toggleRow(L10n.t("Tắt Liquid Glass iOS 26 (Compat Mode)", "Disable Liquid Glass (Compat Mode)", lang: store.language), binding: Binding(
                    get: { options.liquidGlassCompat },
                    set: { newVal in
                        options.liquidGlassCompat = newVal
                        if newVal { options.forceEnableLiquidGlass = false }
                    }
                ))
                divider
                toggleRow(L10n.t("Bật Liquid Glass iOS 26 (Patch SDK 26)", "Force Enable Liquid Glass (SDK 26 Patch)", lang: store.language), binding: Binding(
                    get: { options.forceEnableLiquidGlass },
                    set: { newVal in
                        options.forceEnableLiquidGlass = newVal
                        if newVal { options.liquidGlassCompat = false }
                    }
                ))
                divider
                toggleRow(L10n.t("Đồng bộ tên trong tệp ngôn ngữ (.lproj)", "Patch Localized Display Names (.lproj)", lang: store.language), binding: $options.updateLocalizedDisplayNames)
                divider
                toggleRow(L10n.t("Xoá toàn bộ URL Schemes", "Remove All URL Schemes", lang: store.language), binding: $options.removeURLSchemes)
                divider
                toggleRow(L10n.t("Cho phép HTTP (NSAllowsArbitraryLoads)", "Allow Arbitrary HTTP Loads", lang: store.language), binding: $options.allowArbitraryLoads)
            }
        }
    }

    private var appearanceSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Ép giao diện ứng dụng", "Force App Appearance", lang: store.language),
            palette: palette
        ) {
            HStack(spacing: 8) {
                ForEach(AppAppearanceOverride.allCases, id: \.rawValue) { mode in
                    let active = options.appearanceOverride == mode
                    Button { options.appearanceOverride = mode } label: {
                        Text(mode.label(store.language))
                            .font(.system(size: 13, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? .white : palette.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(active ? palette.accent : palette.cardSecondary)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
    }

    private var urlSchemesSection: some View {
        TAppIOSGroupedSection(
            title: "URL Schemes (CFBundleURLSchemes)",
            palette: palette
        ) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    TextField("myapp", text: $newScheme)
                        .font(.system(size: 14, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(9)
                        .background(palette.cardSecondary)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button {
                        let clean = newScheme.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty && !options.customURLSchemes.contains(clean) {
                            options.customURLSchemes.append(clean)
                            newScheme = ""
                        }
                    } label: {
                        Text(L10n.t("Thêm", "Add", lang: store.language))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(palette.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                let detected = inspection?.urlSchemes ?? []
                if !detected.isEmpty {
                    Text("Hiện có: \(detected.joined(separator: ", "))")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !options.customURLSchemes.isEmpty {
                    ForEach(options.customURLSchemes, id: \.self) { scheme in
                        HStack {
                            Text(scheme)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                            Button {
                                options.customURLSchemes.removeAll { $0 == scheme }
                            } label: {
                                Image(systemName: "trash").foregroundStyle(palette.danger)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private var customPlistSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Thêm Key Info.plist tuỳ chỉnh", "Custom Info.plist Key/Value", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 10) {
                TextField("Key (vd: ITSAppUsesNonExemptEncryption)", text: $newPlistKey)
                    .font(.system(size: 13, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(9)
                    .background(palette.cardSecondary)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Picker("Type", selection: $newPlistType) {
                    Text("String").tag(PlistValueType.string)
                    Text("Bool").tag(PlistValueType.bool)
                    Text("Int").tag(PlistValueType.int)
                }
                .pickerStyle(.segmented)

                HStack {
                    switch newPlistType {
                    case .string:
                        TextField("Value", text: $newPlistStringVal)
                            .font(.system(size: 13))
                            .padding(9)
                            .background(palette.cardSecondary)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    case .bool:
                        Toggle("Bool Value", isOn: $newPlistBoolVal).tint(palette.accent)
                    case .int:
                        TextField("0", text: $newPlistIntVal)
                            .keyboardType(.numberPad)
                            .font(.system(size: 13, design: .monospaced))
                            .padding(9)
                            .background(palette.cardSecondary)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    Button {
                        let k = newPlistKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty else { return }
                        let entry = PlistCustomEntry(
                            key: k,
                            valueType: newPlistType,
                            stringValue: newPlistStringVal,
                            boolValue: newPlistBoolVal,
                            intValue: Int(newPlistIntVal) ?? 0
                        )
                        options.customPlistEntries.append(entry)
                        newPlistKey = ""
                        newPlistStringVal = ""
                    } label: {
                        Text(L10n.t("Thêm", "Add", lang: store.language))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(palette.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                ForEach(options.customPlistEntries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.key).font(.caption.monospaced().weight(.bold)).foregroundStyle(palette.primaryText)
                            Text(displayValue(entry)).font(.caption2.monospaced()).foregroundStyle(palette.accent)
                        }
                        Spacer()
                        Button {
                            options.customPlistEntries.removeAll { $0.id == entry.id }
                        } label: {
                            Image(systemName: "trash").foregroundStyle(palette.danger)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
        }
    }

    private func displayValue(_ e: PlistCustomEntry) -> String {
        switch e.valueType {
        case .string: return "String: \(e.stringValue)"
        case .bool: return "Bool: \(e.boolValue ? "YES" : "NO")"
        case .int: return "Int: \(e.intValue)"
        }
    }

    private var machOSummaryCard: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Phân tích Mach-O", "Mach-O Inspector", lang: store.language),
            palette: palette
        ) {
            if isInspecting {
                HStack(spacing: 10) {
                    ProgressView().tint(palette.accent)
                    Text(L10n.t("Đang quét cấu trúc IPA...", "Scanning IPA structure...", lang: store.language))
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(14)
            } else if let ins = inspection {
                VStack(spacing: 0) {
                    infoRow("Executable", ins.executableName)
                    divider
                    infoRow("Architectures", ins.architectures.joined(separator: ", "))
                    divider
                    infoRow(L10n.t("Trạng thái chữ ký", "Code Signature", lang: store.language),
                            ins.isSigned ? L10n.t("Đã ký", "Signed", lang: store.language) : L10n.t("Chưa ký", "Unsigned", lang: store.language))
                }
            }
        }
    }

    private var plugInsSection: some View {
        TAppIOSGroupedSection(
            title: "PlugIns (.appex)",
            palette: palette
        ) {
            VStack(spacing: 0) {
                toggleRow(L10n.t("Gỡ toàn bộ PlugIns & Watch App", "Remove All PlugIns & Watch App", lang: store.language), binding: $options.removePlugIns)
                if let plugIns = inspection?.plugIns, !plugIns.isEmpty, !options.removePlugIns {
                    ForEach(plugIns) { plugin in
                        divider
                        let markedRemove = options.removedPlugInNames.contains(plugin.name)
                        Button {
                            if markedRemove { options.removedPlugInNames.remove(plugin.name) }
                            else { options.removedPlugInNames.insert(plugin.name) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(plugin.name)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(markedRemove ? palette.danger : palette.primaryText)
                                        .strikethrough(markedRemove)
                                    Text(plugin.formattedSize)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(palette.secondaryText)
                                }
                                Spacer()
                                Text(markedRemove ? L10n.t("Sẽ xoá", "Remove", lang: store.language) : L10n.t("Giữ lại", "Keep", lang: store.language))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(markedRemove ? palette.danger : palette.accent)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var frameworksAndExportSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Frameworks nhúng (Xuất vào Kho Tweak)", "Embedded Frameworks (Export to Vault)", lang: store.language),
            palette: palette
        ) {
            if let fws = inspection?.frameworks, !fws.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(fws.enumerated()), id: \.element.id) { idx, fw in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fw.name)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Text(fw.formattedSize)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Button {
                                exportToTweakVault(fw)
                            } label: {
                                Text(L10n.t("Xuất Tweak", "Export", lang: store.language))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(palette.editPillBg)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        if idx < fws.count - 1 { divider }
                    }
                }
            } else {
                Text(L10n.t("Không tìm thấy Framework rời trong Frameworks/", "No embedded Frameworks found", lang: store.language))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .padding(14)
            }
        }
    }

    private var tweakInjectionSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Nhúng Tweak (.dylib / .deb / .bundle)", "Tweak Injection (.dylib / .deb / .bundle)", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                toggleRow(L10n.t("Weak Inject (Khuyên dùng)", "Weak Inject (Recommended)", lang: store.language), binding: $options.weakInject)
                divider
                toggleRow(L10n.t("Tự động sửa @rpath CydiaSubstrate (trên cả tweak)", "Rewrite CydiaSubstrate Paths (Binary & Tweaks)", lang: store.language), binding: $options.rewriteSubstratePaths)
                divider
                toggleRow(L10n.t("Nhúng vào App Extensions (PlugIns/*.appex)", "Inject into App Extensions (.appex)", lang: store.language), binding: $options.injectIntoExtensions)
                divider
                HStack {
                    Text(L10n.t("Đường dẫn tải (Load Path)", "Inject Path", lang: store.language))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Picker("", selection: $options.injectPath) {
                        ForEach(TweakInjectPath.allCases, id: \.rawValue) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                divider
                HStack {
                    Text(L10n.t("Thư mục đích", "Inject Folder", lang: store.language))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Picker("", selection: $options.injectFolder) {
                        ForEach(TweakInjectFolder.allCases, id: \.rawValue) { f in
                            Text(f.label(store.language)).tag(f)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                if store.tweaks.isEmpty {
                    divider
                    Text(L10n.t("Kho Tweak trống. Thêm .dylib / .deb ở tab Công cụ.", "Tweak vault empty. Add .dylib/.deb in Tools tab.", lang: store.language))
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryText)
                        .padding(14)
                } else {
                    ForEach(store.tweaks) { tweak in
                        divider
                        let picked = options.selectedTweakIDs.contains(tweak.id)
                        Button {
                            if picked { options.selectedTweakIDs.removeAll { $0 == tweak.id } }
                            else { options.selectedTweakIDs.append(tweak.id) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tweak.name)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(palette.primaryText)
                                    Text("\(tweak.kind.rawValue.uppercased()) · \(tweak.formattedSize)")
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(palette.secondaryText)
                                }
                                Spacer()
                                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(picked ? palette.accent : palette.secondaryText)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var existingDylibsSection: some View {
        let dylibs = inspection?.linkedDylibs ?? item.dylibs
        return TAppIOSGroupedSection(
            title: L10n.t("Dylib liên kết (chạm để gỡ)", "Linked Dylibs (tap to remove)", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                ForEach(Array(dylibs.enumerated()), id: \.offset) { idx, dylib in
                    let marked = options.dylibsToRemove.contains(dylib)
                    Button {
                        if marked { options.dylibsToRemove.removeAll { $0 == dylib } }
                        else { options.dylibsToRemove.append(dylib) }
                    } label: {
                        HStack {
                            Text(dylib)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(marked ? palette.danger : palette.primaryText)
                                .strikethrough(marked)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: marked ? "trash.fill" : "minus.circle")
                                .foregroundStyle(marked ? palette.danger : palette.secondaryText)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    if idx < dylibs.count - 1 { divider }
                }
            }
        }
    }

    private var entitlementsOverrideSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Ghi đè Entitlements (.plist XML)", "Custom Entitlements Override", lang: store.language),
            palette: palette
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button {
                        pickerRequest = DocumentPickerSheetRequest(allowedTypes: TSignDocumentPicker.allFiles, allowsMultipleSelection: false) { urls in
                            guard let first = urls.first else { return }
                            let local = TSignDocumentPicker.copyToTempSandbox(first, tempDir: store.tempDir)
                            if let xml = try? String(contentsOf: local, encoding: .utf8) {
                                customEntitlementsText = xml
                                options.customEntitlementsXML = xml
                            }
                        }
                    } label: {
                        Label(L10n.t("Chọn file .entitlements", "Import .entitlements", lang: store.language), systemImage: "doc.badge.plus")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.editPillBg)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    if !customEntitlementsText.isEmpty {
                        Button(L10n.t("Xoá", "Clear", lang: store.language)) {
                            customEntitlementsText = ""
                            options.customEntitlementsXML = nil
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.danger)
                    }
                }

                TextEditor(text: $customEntitlementsText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 130)
                    .padding(10)
                    .background(palette.cardSecondary)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onChange(of: customEntitlementsText) { _, val in
                        options.customEntitlementsXML = val.isEmpty ? nil : val
                    }
            }
            .padding(12)
        }
    }

    private var extraSigningFlagsSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Tuỳ chọn chứng chỉ & Dylib Path", "Provisioning & Path Rewrite", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                toggleRow(L10n.t("Gộp Entitlements (Giữ Keychain Access Groups)", "Merge Binary Entitlements (Keychain Fix)", lang: store.language), binding: $options.mergeEntitlements)
                Text(L10n.t("Giữ quyền Keychain & App Groups gốc từ file binary khi ký lại — giúp fix lỗi mất đăng nhập hoặc crash trên ứng dụng mod.", "Preserves compatible Keychain & App Group entitlements from the original binary to prevent login crashes.", lang: store.language))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                divider
                toggleRow(L10n.t("Sửa lỗi slice arm64e (Chống crash iOS 26+)", "Fixup arm64e FAT Slices (iOS 26+)", lang: store.language), binding: $options.fixupARM64eSlices)
                divider
                toggleRow(L10n.t("Gỡ ứng dụng Apple Watch", "Remove Watch App", lang: store.language), binding: $options.removeWatchApp)
                divider
                toggleRow(L10n.t("Xoá file .mobileprovision sau khi ký (JB)", "Remove embedded.mobileprovision (JB Only)", lang: store.language), binding: $options.removeProvisioningAfterSign)
                divider
                VStack(spacing: 8) {
                    TextField("Old path (e.g. /Library/Frameworks/...)", text: $dylibRewriteOld)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(8)
                        .background(palette.cardSecondary)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    HStack {
                        TextField("New path (e.g. @rpath/...)", text: $dylibRewriteNew)
                            .font(.caption.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(8)
                            .background(palette.cardSecondary)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Button(L10n.t("Đổi", "Map", lang: store.language)) {
                            let old = dylibRewriteOld.trimmingCharacters(in: .whitespacesAndNewlines)
                            let new = dylibRewriteNew.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !old.isEmpty && !new.isEmpty {
                                options.dylibPathReplacements[old] = new
                                dylibRewriteOld = ""
                                dylibRewriteNew = ""
                            }
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(palette.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(12)
            }
        }
    }

    private var presetsSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Áp dụng mẫu đã lưu", "Apply Saved Preset", lang: store.language),
            palette: palette
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.presets) { preset in
                        Button {
                            var next = preset.options
                            next.displayName = options.displayName
                            next.bundleIdentifier = options.bundleIdentifier
                            next.version = options.version
                            if selectedCertID == nil && next.signingMode == .certificate {
                                next.signingMode = .adHoc
                            }
                            next.adHocSign = (next.signingMode == .adHoc)
                            options = next
                        } label: {
                            Text(preset.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(palette.editPillBg)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
        }
    }

    private func inputRow(_ label: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .frame(width: 98, alignment: .leading)
            TextField(label, text: text)
                .font(.system(size: 14))
                .foregroundStyle(palette.primaryText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.system(size: 13, weight: .medium)).foregroundStyle(palette.secondaryText)
            Spacer()
            Text(v).font(.system(size: 13, design: .monospaced)).foregroundStyle(palette.primaryText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var divider: some View {
        Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
    }

    private func toggleRow(_ title: String, binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding)
            .font(.system(size: 14.5))
            .foregroundStyle(palette.primaryText)
            .tint(palette.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
    }

    private func loadDeepInspection() async {
        isInspecting = true
        let ipaURL = store.ipaURL(for: item)
        let tempRoot = store.tempDir
        let result = try? await Task.detached(priority: .userInitiated) {
            try ArchiveAndDebTool.inspectIPA(at: ipaURL, tempRoot: tempRoot)
        }.value
        inspection = result
        isInspecting = false
    }

    private func exportToTweakVault(_ fw: BundleSubItem) {
        let ipaURL = store.ipaURL(for: item)
        let tweaksDir = store.tweaksDir
        let tempDir = store.tempDir
        Task {
            do {
                let exported: URL = try await Task.detached(priority: .userInitiated) {
                    try ArchiveAndDebTool.exportEmbeddedBinary(
                        from: ipaURL,
                        relativeSubpath: fw.relativePath,
                        to: tweaksDir,
                        tempRoot: tempDir
                    )
                }.value
                let kind: TweakKind = exported.pathExtension.lowercased() == "framework" ? .framework : .dylib
                let sz = store.directoryOrFileSize(exported)
                store.upsertTweak(name: exported.lastPathComponent, fileName: exported.lastPathComponent, kind: kind, fileSize: sz)
                errorMessage = L10n.t("Đã xuất \(exported.lastPathComponent) vào Kho Tweak.", "Exported \(exported.lastPathComponent) to Tweak Vault.", lang: store.language)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runSign() {
        let cert = store.certificates.first(where: { $0.id == selectedCertID })
        Task {
            do {
                let signed = try await signer.signIPA(item: item, certificate: cert, options: options, store: store)
                TSignHaptics.success()
                dismiss()
                onSigned(signed)
            } catch {
                TSignHaptics.error()
                errorMessage = error.localizedDescription
            }
        }
    }
}
