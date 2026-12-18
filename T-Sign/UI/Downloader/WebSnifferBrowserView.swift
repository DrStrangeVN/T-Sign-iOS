// language: Swift, file: WebSnifferBrowserView.swift, target: iOS 17+ / Swift 5.9

import SwiftUI
import WebKit

struct WebSnifferBrowserView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var downloader: TurboDownloadManager
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    @StateObject private var model = WebSnifferModel()
    @State private var urlInput: String = "https://github.com"
    @State private var sniffedMessage: String?
    @State private var pendingSniffedFile: SniffedDownloadCandidate?
    @State private var isDesktopMode: Bool = false

    struct SniffedDownloadCandidate: Identifiable {
        let id = UUID()
        let url: URL
        let suggestedFileName: String
    }

    private let bookmarks: [(title: String, url: String)] = [
        ("GitHub", "https://github.com"),
        ("Decrypt.day", "https://decrypt.day"),
        ("iOSGods", "https://app.iosgods.com"),
        ("AltStore", "https://altstore.io"),
        ("Feather", "https://github.com/khcrysalis/Feather/releases"),
        ("UTM", "https://getutm.app")
    ]

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                palette.canvas.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Address bar & bookmarks
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(palette.accent)
                            TextField("https://...", text: $urlInput)
                                .font(.system(size: 14))
                                .foregroundStyle(palette.primaryText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .submitLabel(.go)
                                .onSubmit {
                                    model.load(urlInput)
                                }
                            Button {
                                model.reload()
                            } label: {
                                Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(palette.card)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        if model.isLoading {
                            ProgressView(value: model.estimatedProgress)
                                .tint(palette.accent)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(bookmarks, id: \.url) { bm in
                                    Button {
                                        urlInput = bm.url
                                        model.load(bm.url)
                                    } label: {
                                        Text(bm.title)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(palette.accent)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(palette.editPillBg)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(palette.canvas)

                    WebSnifferContainer(model: model, isDesktopMode: isDesktopMode) { detectedURL, suggestedName in
                        pendingSniffedFile = SniffedDownloadCandidate(url: detectedURL, suggestedFileName: suggestedName)
                    }
                    .onChange(of: model.currentURLString) { _, newValue in
                        if !newValue.isEmpty {
                            urlInput = newValue
                        }
                    }
                }

                if let msg = sniffedMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.white)
                        Text(msg)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(palette.accent))
                    .padding(.top, 92)
                    .shadow(color: palette.controlShadow, radius: 10, y: 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationTitle(L10n.t("Trình duyệt Bắt IPA", "IPA Sniffer Browser", lang: store.language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 14) {
                        Button(L10n.t("Đóng", "Close", lang: store.language)) { dismiss() }
                        Button { model.goBack() } label: { Image(systemName: "chevron.backward") }
                            .disabled(!model.canGoBack)
                        Button { model.goForward() } label: { Image(systemName: "chevron.forward") }
                            .disabled(!model.canGoForward)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isDesktopMode.toggle()
                        model.setDesktopUserAgent(isDesktopMode)
                    } label: {
                        Image(systemName: isDesktopMode ? "desktopcomputer" : "iphone")
                            .foregroundStyle(isDesktopMode ? palette.accent : palette.secondaryText)
                    }
                }
            }
            .alert(
                L10n.t("Phát hiện tệp tải về", "Downloadable File Detected", lang: store.language),
                isPresented: Binding(get: { pendingSniffedFile != nil }, set: { if !$0 { pendingSniffedFile = nil } }),
                presenting: pendingSniffedFile
            ) { item in
                Button(L10n.t("Tải về Thư viện", "Download to Library", lang: store.language)) {
                    handleSniffedDownload(item.url, fileName: item.suggestedFileName)
                    pendingSniffedFile = nil
                }
                Button(L10n.t("Huỷ", "Cancel", lang: store.language), role: .cancel) {
                    pendingSniffedFile = nil
                }
            } message: { item in
                Text("\(item.suggestedFileName)\n\(item.url.host ?? item.url.absoluteString)")
            }
        }
    }

    private func handleSniffedDownload(_ url: URL, fileName: String) {
        let name = fileName.isEmpty ? (url.lastPathComponent.isEmpty ? "Download.ipa" : url.lastPathComponent) : fileName
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        downloader.enqueue(title: name, subtitle: url.host ?? "Web", url: url)
        store.appendLog("Sniffer", "Bắt link tải .\(ext): \(name)", level: .success)
        withAnimation {
            sniffedMessage = L10n.t("Đang tải \(name) vào Thư viện...", "Downloading \(name) to Library...", lang: store.language)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            withAnimation { sniffedMessage = nil }
        }
    }
}

@MainActor
private final class WebSnifferModel: ObservableObject {
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var currentURLString: String = "https://github.com"

    weak var webView: WKWebView?

    func load(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let target: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            target = trimmed
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            target = "https://\(trimmed)"
        } else {
            let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            target = "https://duckduckgo.com/?q=\(encoded)"
        }
        if let url = URL(string: target) {
            webView?.load(URLRequest(url: url))
        }
    }

    func reload() {
        if isLoading { webView?.stopLoading() }
        else { webView?.reload() }
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }

    func setDesktopUserAgent(_ desktop: Bool) {
        webView?.customUserAgent = desktop
            ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            : nil
        webView?.reload()
    }
}

private struct WebSnifferContainer: UIViewRepresentable {
    @ObservedObject var model: WebSnifferModel
    let isDesktopMode: Bool
    let onDetectDownloadURL: (URL, String) -> Void

    private static let trackedExtensions: Set<String> = ["ipa", "tipa", "deb", "dylib", "zip", "ksign", "esigncert", "p12", "mobileprovision"]

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, onDetectDownloadURL: onDetectDownloadURL)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        model.webView = wv

        context.coordinator.progressObserver = wv.observe(\.estimatedProgress, options: [.new]) { webView, _ in
            Task { @MainActor in
                model.estimatedProgress = webView.estimatedProgress
            }
        }
        if let initialURL = URL(string: model.currentURLString) {
            wv.load(URLRequest(url: initialURL))
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let model: WebSnifferModel
        let onDetectDownloadURL: (URL, String) -> Void
        var progressObserver: NSKeyValueObservation?

        init(model: WebSnifferModel, onDetectDownloadURL: @escaping (URL, String) -> Void) {
            self.model = model
            self.onDetectDownloadURL = onDetectDownloadURL
        }

        // Intercept target="_blank" links so download portals open in-place instead of silently failing.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                let ext = url.pathExtension.lowercased()
                if WebSnifferContainer.trackedExtensions.contains(ext) {
                    let name = url.lastPathComponent
                    Task { @MainActor in
                        onDetectDownloadURL(url, name)
                    }
                } else {
                    webView.load(navigationAction.request)
                }
            }
            return nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                model.isLoading = true
                model.currentURLString = webView.url?.absoluteString ?? ""
                model.canGoBack = webView.canGoBack
                model.canGoForward = webView.canGoForward
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                model.isLoading = false
                model.currentURLString = webView.url?.absoluteString ?? ""
                model.canGoBack = webView.canGoBack
                model.canGoForward = webView.canGoForward
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url {
                let ext = url.pathExtension.lowercased()
                if WebSnifferContainer.trackedExtensions.contains(ext) {
                    let name = url.lastPathComponent
                    Task { @MainActor in
                        onDetectDownloadURL(url, name)
                    }
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if let url = navigationResponse.response.url {
                let suggested = navigationResponse.response.suggestedFilename ?? url.lastPathComponent
                let suggestedExt = URL(fileURLWithPath: suggested).pathExtension.lowercased()
                let urlExt = url.pathExtension.lowercased()
                let mime = (navigationResponse.response.mimeType ?? "").lowercased()
                let isTracked = WebSnifferContainer.trackedExtensions.contains(urlExt)
                    || WebSnifferContainer.trackedExtensions.contains(suggestedExt)
                    || (mime == "application/octet-stream" && (suggestedExt == "ipa" || suggestedExt == "tipa" || !navigationResponse.canShowMIMEType))
                if isTracked {
                    Task { @MainActor in
                        onDetectDownloadURL(url, suggested)
                    }
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }
    }
}
