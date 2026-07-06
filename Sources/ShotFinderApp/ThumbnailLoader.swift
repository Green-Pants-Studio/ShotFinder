import Foundation
import SwiftUI
import ImageIO
import PDFKit
import Photos

/// Loads and caches downsampled thumbnails. Screenshots are large (2000px+), so we never
/// load them full-size into a grid. This decodes a small thumbnail on a background queue
/// and caches it, keeping scrolling smooth even across a result set of dozens of images.
@MainActor
final class ThumbnailLoader: ObservableObject {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: Set<String> = []

    private init() {
        cache.countLimit = 400
    }

    func thumbnail(for path: String, maxPixel: CGFloat = 320) -> NSImage? {
        if let cached = cache.object(forKey: path as NSString) {
            return cached
        }
        load(path: path, maxPixel: maxPixel)
        return nil
    }

    private func load(path: String, maxPixel: CGFloat) {
        guard !inFlight.contains(path) else { return }
        inFlight.insert(path)

        Task.detached(priority: .userInitiated) {
            let image = Self.downsample(path: path, maxPixel: maxPixel)
            await MainActor.run {
                self.inFlight.remove(path)
                if let image {
                    self.cache.setObject(image, forKey: path as NSString)
                    self.objectWillChange.send()
                }
            }
        }
    }

    private nonisolated static func downsample(path: String, maxPixel: CGFloat) -> NSImage? {
        // Photos-library screenshots are not files; fetch their thumbnail via PhotoKit.
        if path.hasPrefix("photos://") {
            return photosThumbnail(localID: String(path.dropFirst("photos://".count)), maxPixel: maxPixel)
        }
        // PDFs are not decodable by ImageIO; render their first page instead.
        if path.lowercased().hasSuffix(".pdf") {
            return pdfThumbnail(path: path, maxPixel: maxPixel)
        }
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    /// Fetch a thumbnail for a Photos-library screenshot by its local identifier. Synchronous
    /// request on this background queue keeps the loader's contract (returns an image or nil).
    private nonisolated static func photosThumbnail(localID: String, maxPixel: CGFloat) -> NSImage? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
        guard let asset = assets.firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.isSynchronous = true
        options.deliveryMode = .opportunistic
        var result: NSImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: maxPixel, height: maxPixel),
            contentMode: .aspectFit,
            options: options
        ) { image, _ in
            result = image
        }
        return result
    }

    /// Render the first page of a PDF as a thumbnail, scaled so its long edge is `maxPixel`.
    private nonisolated static func pdfThumbnail(path: String, maxPixel: CGFloat) -> NSImage? {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)),
              let page = doc.page(at: 0) else { return nil }
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = maxPixel / max(box.width, box.height)
        let size = NSSize(width: box.width * scale, height: box.height * scale)
        return page.thumbnail(of: size, for: .mediaBox)
    }
}
