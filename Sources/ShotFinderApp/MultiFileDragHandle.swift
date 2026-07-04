import SwiftUI
import AppKit

/// A transparent overlay that owns mouse handling for a result card: it starts a native
/// multi-file drag on drag-motion and forwards plain clicks (and double-clicks) back to the
/// model for selection and open. SwiftUI's `.onDrag` only carries one item provider, so it
/// cannot drag several selected screenshots at once; this drops to AppKit to begin a real
/// `NSDraggingSession` with one dragging item per file, which Finder, Slack, Mail, and Messages
/// all accept as genuine file copies.
///
/// Owning both gestures in one AppKit view avoids the classic conflict where a drag overlay
/// swallows the clicks a separate SwiftUI tap gesture needs.
struct MultiFileDragHandle: NSViewRepresentable {

    /// File URLs to drag, evaluated when the drag begins so it reflects the live selection.
    let urlsProvider: () -> [URL]
    /// A click occurred. `additive` is true when Cmd or Shift was held.
    let onClick: (_ additive: Bool) -> Void
    /// A double-click occurred (open).
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> DragSourceView {
        let view = DragSourceView()
        view.configure(urlsProvider: urlsProvider, onClick: onClick, onDoubleClick: onDoubleClick)
        return view
    }

    func updateNSView(_ nsView: DragSourceView, context: Context) {
        nsView.configure(urlsProvider: urlsProvider, onClick: onClick, onDoubleClick: onDoubleClick)
    }

    final class DragSourceView: NSView, NSDraggingSource {
        private var urlsProvider: (() -> [URL])?
        private var onClick: ((Bool) -> Void)?
        private var onDoubleClick: (() -> Void)?

        private var mouseDownLocation: NSPoint?
        private var didDrag = false

        func configure(
            urlsProvider: @escaping () -> [URL],
            onClick: @escaping (Bool) -> Void,
            onDoubleClick: @escaping () -> Void
        ) {
            self.urlsProvider = urlsProvider
            self.onClick = onClick
            self.onDoubleClick = onDoubleClick
        }

        override func mouseDown(with event: NSEvent) {
            mouseDownLocation = event.locationInWindow
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = mouseDownLocation else { return }
            let current = event.locationInWindow
            // Only begin dragging once the pointer has moved past a small threshold, so a
            // slightly imprecise click is still treated as a click, not a drag.
            let moved = hypot(current.x - start.x, current.y - start.y)
            guard moved > 4 else { return }

            guard let urls = urlsProvider?(), !urls.isEmpty else { return }
            let items: [NSDraggingItem] = urls.compactMap { url in
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                let image = NSWorkspace.shared.icon(forFile: url.path)
                let size = NSSize(width: 48, height: 48)
                let origin = convert(event.locationInWindow, from: nil)
                item.setDraggingFrame(NSRect(x: origin.x - 24, y: origin.y - 24, width: size.width, height: size.height), contents: image)
                return item
            }
            guard !items.isEmpty else { return }
            didDrag = true
            beginDraggingSession(with: items, event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            defer { mouseDownLocation = nil }
            guard !didDrag else { return }
            if event.clickCount >= 2 {
                onDoubleClick?()
            } else {
                let additive = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
                onClick?(additive)
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            // Copy out to other apps; never move or delete the user's original screenshots.
            .copy
        }
    }
}
