import Foundation
import Photos
import AppKit
import ShotFinderEngine

/// Indexes iPhone screenshots from the Photos library via PhotoKit. Photos tags screenshots with
/// a media subtype, so we can pull just those out of a library of thousands of ordinary photos
/// without touching the rest.
///
/// This is a parallel ingestion path to folder scanning: same analyze -> embed -> upsert
/// pipeline, different source of files. Assets are identified by a stable `photos://<localId>`
/// path so re-runs skip already-indexed screenshots via the same fingerprint ledger.
@MainActor
final class PhotosIndexer {

    /// The synthetic source key for everything that comes from the Photos library.
    static let sourceKey = "photos://library"

    private let store: IndexStore
    private let embedder: Embedder

    init(store: IndexStore, embedder: Embedder) {
        self.store = store
        self.embedder = embedder
    }

    /// Current Photos authorization for reading the library.
    static var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    /// Ask for Photos access if not already decided. Returns whether access is granted.
    static func requestAccess() async -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .authorized || status == .limited { return true }
        let granted = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return granted == .authorized || granted == .limited
    }

    struct Progress: Sendable {
        let done: Int
        let total: Int
    }

    /// Index all screenshot assets. Skips ones already indexed (by their photos:// id and
    /// modification date). `onProgress` is called periodically on the main actor.
    func index(onProgress: @escaping (Progress) -> Void) async {
        guard await Self.requestAccess() else { return }

        let assets = screenshotAssets()
        let total = assets.count
        guard total > 0 else { onProgress(Progress(done: 0, total: 0)); return }

        let fingerprints = (try? store.indexedFingerprints()) ?? [:]

        var done = 0
        for asset in assets {
            let path = "photos://\(asset.localIdentifier)"
            let modified = asset.modificationDate?.timeIntervalSince1970 ?? 0

            // Resume ledger: skip screenshots we already have at this modification time.
            if let known = fingerprints[path], abs(known - modified) < 1.0 {
                done += 1
                if done % 25 == 0 { onProgress(Progress(done: done, total: total)) }
                continue
            }

            if let image = await requestImage(for: asset),
               let analyzed = analyze(image) {
                let embedding = embedder.vector(for: analyzed.ocrText)
                try? store.upsert(
                    path: path,
                    filename: "Screenshot \(Self.displayDate(asset.creationDate))",
                    source: Self.sourceKey,
                    capturedAt: asset.creationDate ?? Date(timeIntervalSince1970: modified),
                    modifiedAt: Date(timeIntervalSince1970: modified),
                    analyzed: analyzed,
                    embedding: embedding
                )
            }

            done += 1
            if done % 10 == 0 { onProgress(Progress(done: done, total: total)) }
        }
        onProgress(Progress(done: done, total: total))
    }

    // MARK: - PhotoKit

    /// Fetch every screenshot asset, newest first. `.photoScreenshot` is the subtype Photos
    /// assigns automatically to screenshots, so this is precise, not a heuristic.
    private func screenshotAssets() -> [PHAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "(mediaSubtype & %d) != 0",
            PHAssetMediaSubtype.photoScreenshot.rawValue
        )
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    /// Request a screenshot image at a resolution good enough for OCR. Allows network access so
    /// iCloud-only originals (Optimize Mac Storage) are downloaded before OCR.
    private func requestImage(for asset: PHAsset) async -> CGImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false
            options.resizeMode = .exact

            // Cap the long edge so OCR is fast but small UI text is still legible.
            let target = CGSize(width: 1600, height: 1600)
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: target,
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                // A degraded placeholder may arrive first; wait for the final image.
                if let degraded = info?[PHImageResultIsDegradedKey] as? Bool, degraded { return }
                continuation.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }
    }

    /// Run the shared image analysis on a rendered screenshot. Reuses the same OCR + color path
    /// as folder images by writing to a temp file the analyzer can read.
    private func analyze(_ cgImage: CGImage) -> AnalyzedImage? {
        // ImageAnalyzer reads from a URL; render to a temp PNG, analyze, then delete.
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? data.write(to: tmp)) != nil else { return nil }
        return AnalyzerRegistry.analyze(url: tmp)
    }

    private static func displayDate(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute())
    }
}
