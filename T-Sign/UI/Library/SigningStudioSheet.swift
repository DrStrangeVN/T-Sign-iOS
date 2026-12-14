// language: Swift, file: SigningStudioSheet.swift, target: iOS 17+ / Swift 5.9

import PhotosUI
import SwiftUI

struct SigningStudioSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var signer: TSignEngine
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let item: LocalIPAItem
    let onSigned: (LocalIPAItem) -> Void

    @State private var options = SigningOptions()
    @State private var selectedCertID: UUID?
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var presetName: String = ""
    @State private var showSavePresetAlert: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        appHeaderCard

                        certificateSection

                        identitySection

                        capabilitiesSection

                        tweakInjectionSection

                        if !item.dylibs.isEmpty {
                            existingDylibsSection
                        }

                        if !store.presets.isEmpty {
                            presetsSection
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
                                Image(systemName: "signature")
                                Text(store.autoInstallAfterSign
                                     ? L10n.t("Ký & Cài đặt ngay", "Sign & Install Now", lang: store.language)
                                     : L10n.t("Bắt đầu ký IPA", "Start Signing IPA", lang: store.language))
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
                    Button {
                        showSavePresetAlert = true
                    } label: {
                        Image(systemName: "bookmark.fill")
                    }
                }
            }
            .onAppear {
                options.displayName = item.displayName
                options.bundleIdentifier = item.bundleIdentifier
                options.version = item.version
                options.minOSVersion = item.minOSVersion ?? ""
                selectedCertID = store.selectedCertificateID ?? store.certificates.first?.id
                options.adHocSign = (selectedCertID == nil)
            }
            .onChange(of: photoPickerItem) { _, newItem in
                Task {
                    if let data = try? await newItem?.loadTransferable(type: Data.self) {
                        options.customIconData = data
                    }
                }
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

    private var appHeaderCard: some View {
        HStack(spacing: 14) {
            PhotosPicker(selection: $photoPickerItem, matching: .images) {
                ZStack(alignment: .bottomTrailing) {
                    if let data = options.customIconData, let img = UIImage(data: data) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    } else {
                        AsyncAppIconView(urlString: nil, localURL: store.iconURL(for: item), fallbackName: item.displayName, size: 64, cornerRadius: 15)
                    }
                    Image(systemName: "camera.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.accent)
                        .background(Circle().fill(palette.card))
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayName)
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
            title: L10n.t("Chứng chỉ ký", "Signing Certificate", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                Toggle(isOn: $options.adHocSign) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("Ký Ad-Hoc (TrollStore / AppSync)", "Ad-Hoc Sign (TrollStore / AppSync)", lang: store.language))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                        Text(L10n.t("Không cần file .p12", "No .p12 certificate required", lang: store.language))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .tint(palette.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                if !options.adHocSign {
                    Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                    if store.certificates.isEmpty {
                        Text(L10n.t("Chưa có chứng chỉ nào. Vào tab Chứng chỉ để nhập .p12 & .mobileprovision.", "No certificates imported yet.", lang: store.language))
                            .font(.system(size: 13))
                            .foregroundStyle(palette.warning)
                            .padding(14)
                    } else {
                        ForEach(Array(store.certificates.enumerated()), id: \.element.id) { idx, cert in
                            Button {
                                selectedCertID = cert.id
                            } label: {
                                HStack(spacing: 10) {
                                    TAppIOSStatusDot(active: cert.ocspStatus == .valid || !cert.isExpired)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cert.name)
                                            .font(.system(size: 14.5, weight: .medium))
                                            .foregroundStyle(palette.primaryText)
                                        Text("\(cert.teamName) · \(cert.daysRemaining)d · \(cert.ocspStatus.label(store.language))")
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    Spacer()
                                    Image(systemName: selectedCertID == cert.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedCertID == cert.id ? palette.accent : palette.secondaryText)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                            .buttonStyle(.plain)

                            if idx < store.certificates.count - 1 {
                                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 34)
                            }
                        }
                    }
                }
            }
        }
    }

    private var identitySection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Thông tin định danh", "Bundle Metadata", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                inputRow(L10n.t("Tên hiển thị", "Display Name", lang: store.language), text: $options.displayName)
                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                HStack {
                    inputRow("Bundle ID", text: $options.bundleIdentifier)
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
                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                inputRow(L10n.t("Phiên bản", "Version", lang: store.language), text: $options.version)
                Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
                inputRow(L10n.t("iOS Tối thiểu", "Min iOS", lang: store.language), text: $options.minOSVersion)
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

    private var capabilitiesSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Tuỳ chỉnh nâng cao", "Power Modifications", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                toggleRow(L10n.t("Bật chia sẻ tệp (Files App)", "Enable File Sharing (UIFileSharing)", lang: store.language), binding: $options.enableFileSharing)
                divider
                toggleRow(L10n.t("Hỗ trợ đa nhiệm iPad", "Enable iPad Support", lang: store.language), binding: $options.enableiPadSupport)
                divider
                toggleRow(L10n.t("Xoá giới hạn thiết bị (UISupportedDevices)", "Remove SupportedDevices Limit", lang: store.language), binding: $options.removeSupportedDevices)
                divider
                toggleRow(L10n.t("Gỡ ứng dụng Apple Watch", "Remove Watch App", lang: store.language), binding: $options.removeWatchApp)
                divider
                toggleRow(L10n.t("Gỡ Extensions / PlugIns", "Remove PlugIns", lang: store.language), binding: $options.removePlugIns)
                divider
                toggleRow(L10n.t("Mở khoá 120Hz ProMotion", "Enable 120Hz ProMotion", lang: store.language), binding: $options.disableMinFrameDuration)
                divider
                toggleRow(L10n.t("Xoá file .mobileprovision sau khi ký", "Remove embedded.mobileprovision", lang: store.language), binding: $options.removeProvisioningAfterSign)
                divider
                toggleRow(L10n.t("Thêm hậu tố PPQ ngẫu nhiên", "Append PPQ Random Suffix", lang: store.language), binding: $options.ppqRandomSuffix, showDivider: false)
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(palette.divider).frame(height: 0.67).padding(.leading, 14)
    }

    private func toggleRow(_ title: String, binding: Binding<Bool>, showDivider: Bool = true) -> some View {
        Toggle(title, isOn: binding)
            .font(.system(size: 14.5))
            .foregroundStyle(palette.primaryText)
            .tint(palette.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
    }

    private var tweakInjectionSection: some View {
        TAppIOSGroupedSection(
            title: L10n.t("Nhúng Tweak (.dylib / .deb)", "Tweak Injection", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                toggleRow(L10n.t("Weak Inject (Khuyên dùng)", "Weak Inject (Recommended)", lang: store.language), binding: $options.weakInject)
                divider
                toggleRow(L10n.t("Tự động sửa @rpath CydiaSubstrate", "Rewrite CydiaSubstrate Paths", lang: store.language), binding: $options.rewriteSubstratePaths)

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
        TAppIOSGroupedSection(
            title: L10n.t("Dylib có sẵn (chạm để gỡ)", "Existing Dylibs (tap to remove)", lang: store.language),
            palette: palette
        ) {
            VStack(spacing: 0) {
                ForEach(Array(item.dylibs.enumerated()), id: \.offset) { idx, dylib in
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
                    if idx < item.dylibs.count - 1 { divider }
                }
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

    private func runSign() {
        let cert = store.certificates.first(where: { $0.id == selectedCertID })
        Task {
            do {
                let signed = try await signer.signIPA(item: item, certificate: cert, options: options, store: store)
                dismiss()
                onSigned(signed)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
