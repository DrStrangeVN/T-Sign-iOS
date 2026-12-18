// language: Swift, file: MainTabView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var sourceEngine: SourceEngine
    @EnvironmentObject var downloader: TurboDownloadManager
    @EnvironmentObject var signer: TSignEngine
    @EnvironmentObject var otaServer: LocalOTAServer
    @EnvironmentObject var updater: AppUpdateManager
    @Environment(\.tAppIOSPalette) var palette

    @Binding var selectedTab: Int
    @Binding var pendingOTAItem: LocalIPAItem?
    @Binding var quickInstallPayload: QuickInstallPayload?

    private var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private var shouldShowFloatingPill: Bool {
        if otaServer.state.isStreaming && pendingOTAItem == nil && quickInstallPayload == nil {
            return true
        }
        if signer.isSigning && quickInstallPayload == nil {
            return true
        }
        if !downloader.activeTasks.isEmpty {
            return true
        }
        return false
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            tabViewContent
                .modifier(TSignScrollMinimizeTabBarModifier())

            if shouldShowFloatingPill {
                floatingLiveTaskPill
                    .padding(.horizontal, 16)
                    .padding(.bottom, 62)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: shouldShowFloatingPill)
        .task {
            guard !isRunningUnitTests else { return }
            if sourceEngine.apps.isEmpty {
                await sourceEngine.refreshAll(store: store)
            }
        }
    }

    private var tabViewContent: some View {
        TabView(selection: $selectedTab) {
            LibraryView(selectedTab: $selectedTab, pendingOTAItem: $pendingOTAItem, quickInstallPayload: $quickInstallPayload)
                .tabItem {
                    Label(L10n.t("Thư viện", "Library", lang: store.language), systemImage: "shippingbox.fill")
                }
                .badge(sourceEngine.cachedAppUpdates.count)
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
    }

    @ViewBuilder
    private var floatingLiveTaskPill: some View {
        if case .streamingIPA(let progress, _, _) = otaServer.state,
           pendingOTAItem == nil && quickInstallPayload == nil {
            HStack(spacing: 10) {
                ProgressView().tint(palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("Đang đẩy OTA: \(otaServer.activeAppName)", "Streaming OTA: \(otaServer.activeAppName)", lang: store.language))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    ProgressView(value: progress)
                        .tint(palette.accent)
                }
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.accent)
                Button {
                    otaServer.stop()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
            .shadow(color: palette.controlShadow, radius: 14, y: 4)
        } else if signer.isSigning && quickInstallPayload == nil {
            HStack(spacing: 10) {
                ProgressView().tint(palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(signer.statusText.isEmpty
                         ? L10n.t("Đang ký IPA bằng Zsign...", "Signing IPA with Zsign...", lang: store.language)
                         : signer.statusText)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    ProgressView(value: signer.progress)
                        .tint(palette.accent)
                }
                Text("\(Int(signer.progress * 100))%")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
            .shadow(color: palette.controlShadow, radius: 14, y: 4)
        } else if let dl = downloader.activeTasks.first {
            let count = downloader.activeTasks.count
            Button {
                TSignHaptics.light()
                selectedTab = 0
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(palette.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(count > 1
                                 ? "\(dl.title) (+\(count - 1))"
                                 : dl.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(dl.formattedSpeed)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                        }
                        ProgressView(value: dl.progress)
                            .tint(palette.accent)
                    }
                    Text("\(Int(dl.progress * 100))%")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(palette.accent)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .tAppBorderlessCard(palette: palette, cornerRadius: 16)
                .shadow(color: palette.controlShadow, radius: 14, y: 4)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct TSignScrollMinimizeTabBarModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// High-performance cached app icon view backed by `AppIconCache` (memory + disk cache, zero main-thread PNG decode).
struct AsyncAppIconView: View {
    let urlString: String?
    let localURL: URL?
    let fallbackName: String
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 12
    @Environment(\.tAppIOSPalette) var palette

    @State private var loadedImage: UIImage?
    @State private var loadedKey: String = ""

    private var cacheKey: String {
        "\(localURL?.path ?? "")|\(urlString ?? "")"
    }

    private var cachedHit: UIImage? {
        if let localURL, let hit = AppIconCache.shared.cachedImage(forKey: "file://\(localURL.path)") {
            return hit
        }
        if let urlString, !urlString.isEmpty, let hit = AppIconCache.shared.cachedImage(forKey: urlString) {
            return hit
        }
        return nil
    }

    var body: some View {
        let activeImage = (loadedKey == cacheKey ? loadedImage : nil) ?? cachedHit
        Group {
            if let img = activeImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                fallbackPlaceholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: cacheKey) {
            let targetKey = cacheKey
            guard localURL != nil || (urlString != nil && !(urlString?.isEmpty ?? true)) else {
                loadedImage = nil
                loadedKey = targetKey
                return
            }
            if let hit = cachedHit {
                loadedImage = hit
                loadedKey = targetKey
                return
            }
            var resolved: UIImage? = nil
            if let localURL {
                resolved = await AppIconCache.shared.loadLocalImage(at: localURL)
            }
            if resolved == nil, let urlString, let url = URL(string: urlString) {
                resolved = await AppIconCache.shared.loadRemoteImage(from: url)
            }
            guard !Task.isCancelled else { return }
            loadedImage = resolved
            loadedKey = targetKey
        }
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
