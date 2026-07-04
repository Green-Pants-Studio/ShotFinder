import Foundation
import SwiftUI
import ImageIO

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
}
