// language: Swift, file: TSignDocumentPicker.swift, target: iOS 17+ / Swift 5.9

import SwiftUI
import UIKit
import UniformTypeIdentifiers

public struct DocumentPickerSheetRequest: Identifiable {
    public let id = UUID()
    public let allowedTypes: [UTType]
    public let allowsMultipleSelection: Bool
    public let onPick: ([URL]) -> Void

    public init(
        allowedTypes: [UTType] = TSignDocumentPicker.allFiles,
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void
    ) {
        self.allowedTypes = allowedTypes
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onPick = onPick
    }
}

public struct TSignDocumentPicker: UIViewControllerRepresentable {
    public let allowedTypes: [UTType]
    public let allowsMultipleSelection: Bool
    public let onPick: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss

    public init(
        allowedTypes: [UTType] = TSignDocumentPicker.allFiles,
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void
    ) {
        self.allowedTypes = allowedTypes
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onPick = onPick
    }

    // Permissive UTTypes ensure iOS Files / iCloud / Downloads / Telegram never gray out .p12, .mobileprovision, or .zip packs.
    public static let certificateFiles: [UTType] = uniqueTypes([
        .item,
        .data,
        .content,
        .archive,
        .zip,
        .pkcs12,
        UTType(filenameExtension: "p12"),
        UTType(filenameExtension: "pfx"),
        UTType(filenameExtension: "mobileprovision"),
        UTType(filenameExtension: "zip"),
        UTType(filenameExtension: "ksign"),
        UTType(filenameExtension: "esigncert")
    ])

    public static let allFiles: [UTType] = uniqueTypes([
        .item,
        .data,
        .content,
        .archive,
        .zip,
        .pkcs12,
        .propertyList,
        .xml,
        .plainText,
        UTType(filenameExtension: "ipa"),
        UTType(filenameExtension: "tipa"),
        UTType(filenameExtension: "zip"),
        UTType(filenameExtension: "p12"),
        UTType(filenameExtension: "pfx"),
        UTType(filenameExtension: "mobileprovision"),
        UTType(filenameExtension: "ksign"),
        UTType(filenameExtension: "esigncert"),
        UTType(filenameExtension: "deb"),
        UTType(filenameExtension: "dylib"),
        UTType(filenameExtension: "framework"),
        UTType(filenameExtension: "bundle"),
        UTType(filenameExtension: "entitlements"),
        UTType(filenameExtension: "plist")
    ])

    private static func uniqueTypes(_ list: [UTType?]) -> [UTType] {
        var seen = Set<String>()
        var out: [UTType] = []
        for item in list {
            guard let t = item, seen.insert(t.identifier).inserted else { continue }
            out.append(t)
        }
        return out.isEmpty ? [.item] : out
    }

    /// Copies a security-scoped picker URL into app temporary storage so subsequent parsing never loses file permissions.
    nonisolated public static func copyToTempSandbox(_ url: URL, tempDir: URL) -> URL {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dest = tempDir.appendingPathComponent("pick-\(UUID().uuidString)-\(url.lastPathComponent)")
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        } catch {
            return url
        }
    }

    /// Off-main variant for external Open-In / iCloud / FileProvider URLs that may require cross-volume I/O.
    nonisolated public static func copyToTempSandboxAsync(_ url: URL, tempDir: URL) async -> URL {
        await Task.detached(priority: .userInitiated) {
            copyToTempSandbox(url, tempDir: tempDir)
        }.value
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: allowedTypes, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: TSignDocumentPicker

        init(parent: TSignDocumentPicker) {
            self.parent = parent
        }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.dismiss()
            parent.onPick(urls)
        }

        public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}
