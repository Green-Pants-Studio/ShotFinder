import SwiftUI
import Carbon.HIToolbox

/// Posted when the global hotkey fires. The main scene observes it to open+focus search.
extension Notification.Name {
    static let shotFinderActivate = Notification.Name("shotFinderActivate")
}

@main
struct ShotFinderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // The primary window: a full search experience.
        Window("ShotFinder", id: "main") {
            ContentView()
                .environmentObject(model)
                .onReceive(NotificationCenter.default.publisher(for: .shotFinderActivate)) { _ in
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .windowResizability(.contentMinSize)

        // The menu-bar entry: a quick way to pop open search from anywhere.
        MenuBarExtra("ShotFinder", systemImage: "magnifyingglass.circle.fill") {
            MenuBarView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Keep the app alive as a menu-bar item even when the window closes, and own the global hotkey.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hotKey: GlobalHotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Cmd-Shift-Space pops search open from anywhere, Spotlight-style.
        hotKey = GlobalHotKey(
            keyCode: UInt32(kVK_Space),
            modifiers: UInt32(cmdKey | shiftKey)
        ) {
            NotificationCenter.default.post(name: .shotFinderActivate, object: nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

/// Compact popover from the menu bar: search field plus a button to open the full window.
struct MenuBarView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ShotFinder")
                .font(.system(size: 13, weight: .semibold))
            Text("\(model.indexedCount.formatted()) screenshots indexed")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Button {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Search", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            Divider()
            Button("Quit ShotFinder") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 240)
    }
}
