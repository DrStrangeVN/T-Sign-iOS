// language: Swift, file: AppMediaCache.swift, target: iOS 17+ / Swift 5.9

import CoreImage.CIFilterBuiltins
import Foundation
import SafariServices
import SwiftUI
import UIKit

/// High-performance shared memory + disk image cache eliminating main-thread PNG decoding and redundant icon downloads.
public final class AppIconCache: @unchecked Sendable {
    public static let shared = AppIconCache()

    private let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 180 * 1024 * 1024,
            diskPath: "tsign_icon_cache"
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 12
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config)
    }()

    private init() {}

    public func cachedImage(forKey key: String) -> UIImage? {
        memoryCache.object(forKey: key as NSString)
    }

    public func store(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        memoryCache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    public func loadLocalImage(at url: URL) async -> UIImage? {
        let key = "file://\(url.path)"
        if let hit = cachedImage(forKey: key) {
            return hit
        }
        return await Task.detached(priority: .utility) { [weak self] () -> UIImage? in
            guard let data = try? Data(contentsOf: url),
                  let decoded = UIImage(data: data)?.preparingForDisplay() ?? UIImage(data: data) else {
                return nil
            }
            self?.store(decoded, forKey: key)
            return decoded
        }.value
    }

    public func loadRemoteImage(from url: URL) async -> UIImage? {
        let key = url.absoluteString
        if let hit = cachedImage(forKey: key) {
            return hit
        }
        do {
            let (data, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return await Task.detached(priority: .utility) { [weak self] () -> UIImage? in
                guard let img = UIImage(data: data) else { return nil }
                let ready = img.preparingForDisplay() ?? img
                self?.store(ready, forKey: key)
                return ready
            }.value
        } catch {
            return nil
        }
    }

    public func clear() {
        memoryCache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

/// Shared QR code generator with a single persistent CIContext and memoized output cache.
public final class QRCodeGenerator: @unchecked Sendable {
    public static let shared = QRCodeGenerator()

    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 40
        return c
    }()
    private let lock = NSLock()

    private init() {}

    public func image(for text: String, scale: CGFloat = 8) -> UIImage? {
        let key = "\(scale)::\(text)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        lock.lock()
        defer { lock.unlock() }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let uiImage = UIImage(cgImage: cgImage)
        cache.setObject(uiImage, forKey: key)
        return uiImage
    }
}

/// Native SFSafariViewController wrapper for reliable Semi-Local OTA `itms-services://` handoff.
public struct SafariSheetView: UIViewControllerRepresentable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        config.barCollapsingEnabled = true
        let vc = SFSafariViewController(url: url, configuration: config)
        vc.dismissButtonStyle = .close
        return vc
    }

    public func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
