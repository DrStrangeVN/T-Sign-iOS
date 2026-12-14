// language: Swift, file: MainTabView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var downloader: TurboDownloadManager
    @EnvironmentObject var signer: TSignEngine
    @EnvironmentObject var updater: AppUpdateManager
    @Environment(\.tAppIOSPalette) var palette

    @Binding var selectedTab: Int
    @Binding var pendingOTAItem: LocalIPAItem?
    @Binding var quickInstallPayload: QuickInstallPayload?

    var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView(selectedTab: $selectedTab, pendingOTAItem: $pendingOTAItem, quickInstallPayload: $quickInstallPayload)
                .tabItem {
                    Label(L10n.t("Thư viện", "Library", lang: store.language), systemImage: "shippingbox.fill")
                }
                .badge(sourceEngine.availableAppUpdates(for: store.localIPAs).count)
                .tag(0)

            SourcesView(selectedTab: $selectedTab, pendingOTAItem: $pendingOTAItem)
                .tabItem {
                    Label(L10n.t("Kho nguồn", "Sources", lang: store.language), systemImage: "square.stack.3d.up.fill")
                }
                .tag(1)

            FileManagerProView(isEmbeddedInTab: true)
                .tabItem {
                    Label(L10n.t("Tệp", "Files", lang: store.language), systemImage: "folder.fill")
                }
                .tag(2)

            CertificatesView()
                .tabItem {
                    Label(L10n.t("Chứng chỉ", "Certificates", lang: store.language), systemImage: "checkmark.seal.fill")
                }
                .tag(3)

            ToolsView()
                .tabItem {
                    Label(L10n.t("Cài đặt", "Settings", lang: store.language), systemImage: "gearshape.fill")
                }
                .badge(updater.availableUpdate != nil ? "1" : nil)
                .tag(4)
        }
        .task {
            if sourceEngine.apps.isEmpty {
                await sourceEngine.refreshAll(store: store)
            }
        }
    }
}

struct AsyncAppIconView: View {
    let urlString: String?
    let localURL: URL?
    let fallbackName: String
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 12
    @Environment(\.tAppIOSPalette) var palette

    var body: some View {
        Group {
            if let localURL, let uiImg = UIImage(contentsOfFile: localURL.path) {
                Image(uiImage: uiImg)
                    .resizable()
                    .scaledToFill()
            } else if let urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        fallbackPlaceholder
                    }
                }
            } else {
                fallbackPlaceholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var fallbackPlaceholder: some View {
        ZStack {
            palette.cardSecondary
            Text(String(fallbackName.prefix(1)).uppercased())
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(palette.accent)
        }
    }
}
