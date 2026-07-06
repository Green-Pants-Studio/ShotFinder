import Foundation
import Quartz
import AppKit
import Photos
import ShotFinderEngine

/// Drives Quick Look (spacebar preview) for a result. Files preview directly; Photos-library
/// screenshots, which are not files, are exported to a temp image first so Quick Look has
/// something to show. This is also the graceful path for files the system cannot "open."
@MainActor
final class PreviewController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {

    static let shared = PreviewController()

    /// The URL currently being previewed (a real file, or a temp export of a Photos asset).
    private var previewURL: URL?
    private var tempExport: URL?

    /// Show Quick Look for a hit. For a Photos asset this may take a moment while the image is
    /// exported; the panel opens as soon as the URL is ready.
    func preview(_ hit: SearchHit) {
        Task {
            guard let url = await resolveURL(for: hit) else { return }
            previewURL = url
            guard let panel = QLPreviewPanel.shared() else { return }
            panel.dataSource = self
            panel.delegate = self
            panel.makeKeyAndOrderFront(nil)
            panel.reloadData()
        }
    }

    /// Whether a preview panel is currently open, so a second spacebar toggles it closed.
    var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    func toggle(_ hit: SearchHit) {
        if isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else {
            preview(hit)
        }
    }

    // MARK: - URL resolution

    private func resolveURL(for hit: SearchHit) async -> URL? {
        let path = hit.screenshot.path
        if !path.hasPrefix("photos://") {
            let url = URL(fileURLWithPath: path)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        return await exportPhotosAsset(localID: String(path.dropFirst("photos://".count)))
    }

    /// Export a Photos-library screenshot to a temp PNG so Quick Look can preview it. Cleans up
    /// the previous export first so only one temp file lingers at a time.
    private func exportPhotosAsset(localID: String) async -> URL? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
        guard let asset = assets.firstObject else { return nil }

        let image: NSImage? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: PHImageManagerMaximumSize,
                contentMode: .default,
                options: options
            ) { img, info in
                if let degraded = info?[PHImageResultIsDegradedKey] as? Bool, degraded { return }
                continuation.resume(returning: img)
            }
        }

        guard let image,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:])
        else { return nil }

        if let old = tempExport { try? FileManager.default.removeItem(at: old) }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotfinder-preview-\(localID.replacingOccurrences(of: "/", with: "_")).png")
        guard (try? data.write(to: tmp)) != nil else { return nil }
        tempExport = tmp
        return tmp
    }

    // MARK: - QLPreviewPanelDataSource

    // Quick Look invokes these on the main thread. They are nonisolated to satisfy the
    // non-isolated protocol, and safely reach main-actor state via assumeIsolated.
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int {
        MainActor.assumeIsolated { previewURL == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { previewURL as NSURL? }
    }
}
