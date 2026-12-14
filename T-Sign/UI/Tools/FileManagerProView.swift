// language: Swift, file: FileManagerProView.swift, target: iOS 17+ / Swift 5.9

import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation

struct FileManagerProView: View {
    var isEmbeddedInTab: Bool = false

    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    @State private var currentDir: URL?
    @State private var entries: [URL] = []
    @State private var searchText: String = ""
    @State private var plistTarget: URL?
    @State private var hexTarget: URL?
    @State private var quickLookTarget: URL?
    @State private var showCreateFolder: Bool = false
    @State private var newFolderName: String = ""
    @State private var renameTarget: URL?
    @State private var renameText: String = ""
    @State private var pickerRequest: DocumentPickerSheetRequest?
    @State private var shareURL: URL?
    @State private var alertMessage: String?

    private var activeDir: URL { currentDir ?? store.rootDir }
    private var isAtRoot: Bool {
        activeDir.standardizedFileURL == store.rootDir.standardizedFileURL
    }

    private var filteredEntries: [URL] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return entries }
        return entries.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        breadcrumbStrip

                        if filteredEntries.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "folder")
                                    .font(.system(size: 30))
                                    .foregroundStyle(palette.secondaryText)
                                Text(L10n.t("Thư mục trống", "Empty Folder", lang: store.language))
                                    .font(.subheadline)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 44)
                            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(filteredEntries.enumerated()), id: \.element) { idx, url in
                                    fileRow(url: url, showDivider: idx < filteredEntries.count - 1)
                                }
                            }
                            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle(isAtRoot
                             ? (isEmbeddedInTab ? L10n.t("Tệp", "Files", lang: store.language) : "Workspace")
                             : activeDir.lastPathComponent)
            .navigationBarTitleDisplayMode(isEmbeddedInTab && isAtRoot ? .large : .inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: L10n.t("Lọc tên tệp hoặc thư mục...", "Filter files & folders...", lang: store.language)
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !isAtRoot {
                        Button {
                            currentDir = activeDir.deletingLastPathComponent()
                            reload()
                        } label: {
                            Label(L10n.t("Quay lại", "Back", lang: store.language), systemImage: "chevron.left")
                        }
                    } else if !isEmbeddedInTab {
                        Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showCreateFolder = true
                        } label: {
                            Label(L10n.t("Tạo thư mục mới", "New Folder", lang: store.language), systemImage: "folder.badge.plus")
                        }
                        Button {
                            pickerRequest = DocumentPickerSheetRequest(
                                allowedTypes: TSignDocumentPicker.allFiles,
                                allowsMultipleSelection: true
                            ) { urls in
                                for src in urls {
                                    let tempCopy = TSignDocumentPicker.copyToTempSandbox(src, tempDir: store.tempDir)
                                    let dest = activeDir.appendingPathComponent(src.lastPathComponent)
                                    try? FileManager.default.removeItem(at: dest)
                                    try? FileManager.default.moveItem(at: tempCopy, to: dest)
                                }
                                reload()
                            }
                        } label: {
                            Label(L10n.t("Nhập tệp vào đây", "Import Files Here", lang: store.language), systemImage: "square.and.arrow.down")
                        }
                        Button {
                            compressFolder(activeDir)
                        } label: {
                            Label(L10n.t("Nén thư mục hiện tại (.zip)", "Zip Current Folder", lang: store.language), systemImage: "archivebox")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .onAppear { reload() }
            .sheet(item: $pickerRequest) { req in
                TSignDocumentPicker(allowedTypes: req.allowedTypes, allowsMultipleSelection: req.allowsMultipleSelection, onPick: req.onPick)
            }
            .alert(L10n.t("Tạo thư mục mới", "New Folder", lang: store.language), isPresented: $showCreateFolder) {
                TextField(L10n.t("Tên thư mục", "Folder name", lang: store.language), text: $newFolderName)
                Button(L10n.t("Tạo", "Create", lang: store.language)) {
                    let clean = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        try? FileManager.default.createDirectory(at: activeDir.appendingPathComponent(clean), withIntermediateDirectories: true)
                        reload()
                    }
                    newFolderName = ""
                }
                Button(L10n.t("Huỷ", "Cancel", lang: store.language), role: .cancel) { newFolderName = "" }
            }
            .alert(L10n.t("Đổi tên", "Rename", lang: store.language), isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
                TextField(L10n.t("Tên mới", "New name", lang: store.language), text: $renameText)
                Button(L10n.t("Lưu", "Save", lang: store.language)) {
                    if let target = renameTarget {
                        let clean = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty {
                            let dest = target.deletingLastPathComponent().appendingPathComponent(clean)
                            try? FileManager.default.moveItem(at: target, to: dest)
                            reload()
                        }
                    }
                    renameTarget = nil
                }
                Button(L10n.t("Huỷ", "Cancel", lang: store.language), role: .cancel) { renameTarget = nil }
            }
            .sheet(item: Binding(get: { plistTarget.map { ShareFileWrapper(url: $0) } }, set: { if $0 == nil { plistTarget = nil } })) { wrapper in
                EditablePlistTextView(url: wrapper.url)
            }
            .sheet(item: Binding(get: { hexTarget.map { ShareFileWrapper(url: $0) } }, set: { if $0 == nil { hexTarget = nil } })) { wrapper in
                HexViewerSheet(url: wrapper.url)
            }
            .sheet(item: Binding(get: { quickLookTarget.map { ShareFileWrapper(url: $0) } }, set: { if $0 == nil { quickLookTarget = nil } })) { wrapper in
                QuickLookSheet(url: wrapper.url)
            }
            .sheet(item: Binding(get: { shareURL.map { ShareFileWrapper(url: $0) } }, set: { if $0 == nil { shareURL = nil } })) { wrapper in
                ActivityShareSheet(items: [wrapper.url])
            }
            .alert("T-Sign", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private var breadcrumbStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                let quickRoots: [(String, URL)] = [
                    ("Root", store.rootDir),
                    ("IPAs", store.ipasDir),
                    ("Signed", store.signedDir),
                    ("Tweaks", store.tweaksDir),
                    ("Certs", store.certsDir),
                    ("Extracted", store.extractedDir)
                ]
                ForEach(quickRoots, id: \.1) { title, dir in
                    let active = activeDir.standardizedFileURL == dir.standardizedFileURL
                    Button {
                        currentDir = dir
                        reload()
                    } label: {
                        Text(title)
                            .font(.system(size: 12, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? .white : palette.primaryText)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(active ? palette.accent : palette.card)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func fileRow(url: URL, showDivider: Bool) -> some View {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let size = store.directoryOrFileSize(url)
        let ext = url.pathExtension.lowercased()

        return VStack(spacing: 0) {
            Button {
                if isDir {
                    currentDir = url
                    reload()
                } else if ["plist", "json", "txt", "xml", "entitlements", "log", "strings", "md", "yaml", "yml"].contains(ext) {
                    plistTarget = url
                } else if ["zip", "ipa", "tipa", "ksign", "esigncert"].contains(ext) {
                    unzipFile(url)
                } else {
                    hexTarget = url
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: iconFor(url: url, isDir: isDir))
                        .foregroundStyle(isDir ? Color(tAppHex: 0xF59E0B) : palette.accent)
                        .frame(width: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.lastPathComponent)
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()

                    if isDir {
                        TAppIOSChevronCircle(palette: palette)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if isDir {
                    Button { compressFolder(url, isIPA: false) } label: {
                        Label(L10n.t("Nén thành .zip", "Compress to .zip", lang: store.language), systemImage: "archivebox")
                    }
                    if url.lastPathComponent == "Payload" || FileManager.default.fileExists(atPath: url.appendingPathComponent("Payload").path) {
                        Button { compressFolder(url, isIPA: true) } label: {
                            Label(L10n.t("Đóng gói thành .ipa", "Pack as .ipa", lang: store.language), systemImage: "shippingbox")
                        }
                    }
                } else {
                    Button { plistTarget = url } label: {
                        Label(L10n.t("Sửa Text / Plist", "Edit Text / Plist", lang: store.language), systemImage: "pencil.and.outline")
                    }
                    Button { hexTarget = url } label: {
                        Label(L10n.t("Xem mã Hex (Mach-O)", "Hex Viewer", lang: store.language), systemImage: "number.square")
                    }
                    Button { quickLookTarget = url } label: {
                        Label(L10n.t("Xem trước (QuickLook)", "QuickLook Preview", lang: store.language), systemImage: "eye")
                    }
                    if ["zip", "ipa", "tipa", "ksign", "esigncert", "deb"].contains(ext) {
                        Button { unzipFile(url) } label: {
                            Label(L10n.t("Giải nén tại đây", "Extract Archive", lang: store.language), systemImage: "arrow.up.bin")
                        }
                    }
                    if ["zip", "ksign", "esigncert"].contains(ext) {
                        Button {
                            do {
                                let cert = try MobileProvisionParser.importCertificatePack(from: url, into: store)
                                alertMessage = L10n.t("Đã nhập gói chứng chỉ \(cert.name).", "Imported certificate pack \(cert.name).", lang: store.language)
                            } catch {
                                alertMessage = error.localizedDescription
                            }
                        } label: {
                            Label(L10n.t("Nhập làm Chứng chỉ (.p12)", "Import as Certificate Pack", lang: store.language), systemImage: "checkmark.seal")
                        }
                    }
                    if ext == "ipa" || ext == "tipa" {
                        Button {
                            do {
                                let imported = try ArchiveAndDebTool.importIPA(from: url, into: store)
                                alertMessage = L10n.t("Đã nhập \(imported.displayName) vào Thư viện.", "Imported \(imported.displayName).", lang: store.language)
                            } catch {
                                alertMessage = error.localizedDescription
                            }
                        } label: {
                            Label(L10n.t("Nhập vào Thư viện IPA", "Import to IPA Library", lang: store.language), systemImage: "shippingbox.fill")
                        }
                    }
                    if ext == "dylib" || ext == "deb" {
                        Button {
                            let dest = store.tweaksDir.appendingPathComponent(url.lastPathComponent)
                            try? FileManager.default.removeItem(at: dest)
                            try? FileManager.default.copyItem(at: url, to: dest)
                            let sz = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                            store.tweaks.insert(TweakItem(name: url.lastPathComponent, fileName: url.lastPathComponent, kind: ext == "deb" ? .deb : .dylib, fileSize: sz), at: 0)
                            store.saveTweaks()
                            alertMessage = L10n.t("Đã thêm vào Kho Tweak.", "Added to Tweak Vault.", lang: store.language)
                        } label: {
                            Label(L10n.t("Nhập vào Kho Tweak", "Add to Tweak Vault", lang: store.language), systemImage: "puzzlepiece.extension")
                        }
                    }
                    Button {
                        let sha = ArchiveAndDebTool.sha256Hex(of: url) ?? "—"
                        let md5 = ArchiveAndDebTool.md5Hex(of: url) ?? "—"
                        alertMessage = "\(url.lastPathComponent)\n\nSHA-256:\n\(sha)\n\nMD5:\n\(md5)"
                    } label: {
                        Label(L10n.t("Tính SHA-256 / MD5", "Checksums", lang: store.language), systemImage: "checkmark.shield")
                    }
                }

                Button {
                    renameTarget = url
                    renameText = url.lastPathComponent
                } label: {
                    Label(L10n.t("Đổi tên", "Rename", lang: store.language), systemImage: "pencil")
                }

                Button { shareURL = url } label: {
                    Label(L10n.t("Chia sẻ", "Share", lang: store.language), systemImage: "square.and.arrow.up")
                }

                Divider()
                Button(role: .destructive) {
                    try? FileManager.default.removeItem(at: url)
                    reload()
                } label: {
                    Label(L10n.t("Xoá", "Delete", lang: store.language), systemImage: "trash")
                }
            }

            if showDivider {
                Rectangle().fill(palette.divider).frame(height: 0.5).padding(.leading, 48)
            }
        }
    }

    private func iconFor(url: URL, isDir: Bool) -> String {
        if isDir { return "folder.fill" }
        switch url.pathExtension.lowercased() {
        case "ipa", "tipa": return "shippingbox.fill"
        case "plist", "json", "xml", "entitlements": return "curlybraces"
        case "dylib", "deb", "framework": return "puzzlepiece.extension.fill"
        case "p12", "pfx", "mobileprovision": return "key.fill"
        case "zip", "ksign", "esigncert": return "archivebox.fill"
        default: return "doc.fill"
        }
    }

    private func unzipFile(_ url: URL) {
        let baseName = url.deletingPathExtension().lastPathComponent
        let dest = activeDir.appendingPathComponent(baseName + "-extracted", isDirectory: true)
        do {
            if url.pathExtension.lowercased() == "deb" {
                let extracted = try ArchiveAndDebTool.extractTweaksFromDeb(debURL: url, into: dest)
                alertMessage = L10n.t("Đã giải nén \(extracted.count) tweak từ .deb.", "Extracted \(extracted.count) tweak(s) from .deb.", lang: store.language)
            } else {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
                try FileManager.default.unzipItem(at: url, to: dest)
                alertMessage = L10n.t("Đã giải nén vào \(dest.lastPathComponent).", "Extracted to \(dest.lastPathComponent).", lang: store.language)
            }
            reload()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func compressFolder(_ url: URL, isIPA: Bool = false) {
        let ext = isIPA ? "ipa" : "zip"
        let dest = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).\(ext)")
        do {
            let keepParent = isIPA ? (url.lastPathComponent == "Payload") : true
            try ArchiveAndDebTool.compressDirectory(url, to: dest, level: store.signingDefaults.defaultCompression, shouldKeepParent: keepParent)
            reload()
            alertMessage = L10n.t("Đã nén thành \(dest.lastPathComponent).", "Compressed to \(dest.lastPathComponent).", lang: store.language)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func reload() {
        let items = (try? FileManager.default.contentsOfDirectory(at: activeDir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey])) ?? []
        entries = items.sorted { a, b in
            let aDir = (try? a.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let bDir = (try? b.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if aDir != bDir { return aDir && !bDir }
            return a.lastPathComponent.localizedCaseInsensitiveCompare(b.lastPathComponent) == .orderedAscending
        }
    }
}

struct EditablePlistTextView: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let url: URL
    @State private var textContent: String = ""
    @State private var wasBinaryPlist: Bool = false
    @State private var isPlist: Bool = false
    @State private var saveNotice: String?

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                VStack(spacing: 10) {
                    if let saveNotice {
                        Text(saveNotice)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .padding(.top, 6)
                    }
                    TextEditor(text: $textContent)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .scrollContentBackground(.hidden)
                        .padding(12)
                        .tAppBorderlessCard(palette: palette)
                        .padding(14)
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Lưu", "Save", lang: store.language)) { saveEdits() }
                        .fontWeight(.bold)
                        .foregroundStyle(palette.accent)
                }
            }
            .onAppear { load() }
        }
    }

    private func load() {
        let ext = url.pathExtension.lowercased()
        if ext == "plist" || ext == "entitlements" {
            isPlist = true
            if let res = try? ArchiveAndDebTool.readPlistAsXML(at: url) {
                textContent = res.xml
                wasBinaryPlist = res.wasBinary
                return
            }
        }
        textContent = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func saveEdits() {
        do {
            if isPlist {
                try ArchiveAndDebTool.writeXMLToPlist(textContent, at: url, preserveBinary: wasBinaryPlist)
            } else {
                try textContent.write(to: url, atomically: true, encoding: .utf8)
            }
            saveNotice = L10n.t("Đã lưu thay đổi", "Saved successfully", lang: store.language)
        } catch {
            saveNotice = error.localizedDescription
        }
    }
}

struct HexViewerSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    let url: URL
    @State private var hexText: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()
                ScrollView([.vertical, .horizontal]) {
                    Text(hexText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .textSelection(.enabled)
                        .padding(14)
                }
                .tAppBorderlessCard(palette: palette)
                .padding(12)
            }
            .navigationTitle("Hex · \(url.lastPathComponent)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                }
            }
            .onAppear {
                if let handle = try? FileHandle(forReadingFrom: url) {
                    let data = handle.readData(ofLength: 32_768)
                    try? handle.close()
                    hexText = ArchiveAndDebTool.formatHexDump(data: data, maxBytes: 32_768)
                } else {
                    hexText = "Unable to read binary."
                }
            }
        }
    }
}

struct QuickLookSheet: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
