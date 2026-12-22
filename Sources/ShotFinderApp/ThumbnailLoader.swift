import Foundation
import SwiftUI
import ImageIO
import PDFKit
import Photos

/// Loads and caches downsampled thumbnails. Screenshots are large (2000px+), so we never
/// load them full-size into a grid. Decode happens off the main actor; each SwiftUI view keeps
/// its own `@State` image so finishing one decode never re-renders every other card.
@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSString, NSImage>()
    /// In-flight loads coalesced by path so a fast scroll does not decode the same file twice.
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    private init() {
        cache.countLimit = 400
        // ~80MB of decoded thumbnails is plenty for a session; older entries drop under pressure.
        cache.totalCostLimit = 80 * 1024 * 1024
    }

    /// Immediate cache hit, if any. Safe to call from a view body.
    func cached(for path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    /// Load (or await an in-flight load of) a downsampled thumbnail for `path`.
    func image(for path: String, maxPixel: CGFloat = 320) async -> NSImage? {
        if let cached = cache.object(forKey: path as NSString) {
            return cached
        }
        if let existing = inFlight[path] {
            return await existing.value
        }

        let task = Task.detached(priority: .userInitiated) {
            Self.downsample(path: path, maxPixel: maxPixel)
        }
        inFlight[path] = task
        let image = await task.value
        inFlight[path] = nil

        if let image {
            // Cost ≈ RGBA bytes of the decoded thumbnail so NSCache can evict by memory, not just count.
            let cost = max(1, Int(image.size.width * image.size.height * 4))
            cache.setObject(image, forKey: path as NSString, cost: cost)
        }
        return image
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

/// Renders one thumbnail with local state. Only this view updates when its image arrives —
/// unlike a shared `ObservableObject`, sibling cards are left alone.
struct ThumbnailImage: View {
    let path: String
    var maxPixel: CGFloat = 320
    var contentMode: ContentMode = .fill
    /// SF Symbol shown when the path cannot produce a bitmap (text/docs).
    var placeholderIcon: String? = nil

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if let placeholderIcon {
                Image(systemName: placeholderIcon)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: path) {
            // Show a cache hit immediately without awaiting; otherwise wait for decode.
            if let cached = ThumbnailLoader.shared.cached(for: path) {
                image = cached
                return
            }
            image = await ThumbnailLoader.shared.image(for: path, maxPixel: maxPixel)
        }
    }
}
