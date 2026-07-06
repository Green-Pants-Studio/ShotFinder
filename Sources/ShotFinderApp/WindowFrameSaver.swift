import SwiftUI
import AppKit

/// Persists the main window's size and position across quit and relaunch. SwiftUI's `Window`
/// scene does not reliably restore its frame for a menu-bar app that stays alive after the
/// window closes, so we set an `NSWindow` frame autosave name, which macOS saves to preferences
/// and restores on the next launch.
struct WindowFrameSaver: NSViewRepresentable {
    let autosaveName: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        // The window is not attached yet when makeNSView runs; defer until it is.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            // Setting the autosave name both saves future moves and applies the saved frame if
            // one exists. cascade off so it does not nudge the restored position each launch.
            window.setFrameAutosaveName(autosaveName)
            window.setFrameUsingName(autosaveName)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
