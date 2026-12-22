import SwiftUI
import ShotFinderEngine
import AppKit

/// The Sources settings sheet: manage which folders ShotFinder indexes and searches. Add or
/// remove folders, toggle each on or off, and see how many items each holds. Downloads and
/// Desktop are offered as one-click presets since they are the other big folders on most Macs.
struct SourcesPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// A folder awaiting confirmation because it is large enough to be worth a heads-up before
    /// indexing grinds through it.
    @State private var pendingLargeFolder: PendingFolder?

    private let accent = Color(.sRGB, red: 0.184, green: 0.435, blue: 0.922)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            sourceList
            Divider()
            footer
        }
        .frame(width: 460, height: 420)
        .alert(item: $pendingLargeFolder) { pending in
            Alert(
                title: Text("Index \(pending.name)?"),
                message: Text("\(pending.name) has about \(pending.imageCount.formatted()) images. Indexing runs in the background and you can keep working, but the first pass may take a few minutes."),
                primaryButton: .default(Text("Index \(pending.name)")) {
                    model.addSource(pending.url)
                },
                secondaryButton: .cancel()
            )
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Text("Sources")
                .font(.system(size: 15, weight: .semibold))
            Spacer()
            Text("\(model.indexedCount.formatted()) items indexed")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - List

    private var sourceList: some View {
        ScrollView {
            VStack(spacing: 0) {
                photosRow
                Divider().opacity(0.4)
                ForEach(model.sources.sources) { source in
                    sourceRow(source)
                    Divider().opacity(0.4)
                }
            }
        }
    }

    /// The Photos library as a special source: iPhone screenshots synced via iCloud.
    private var photosRow: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { model.photosEnabled },
                set: { model.setPhotosEnabled($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)

            Image(systemName: "photo.on.rectangle.angled")
                .foregroundStyle(model.photosEnabled ? accent : .secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text("Photos Library")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(model.photosEnabled ? .primary : .secondary)
                Text(model.isIndexingPhotos ? model.photosProgressText : "iPhone screenshots via iCloud")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer()

            if model.isIndexingPhotos {
                ProgressView().controlSize(.small)
            } else {
                Text("\(model.sourceCounts[PhotosIndexer.sourceKey]?.formatted() ?? "0")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private func sourceRow(_ source: Source) -> some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { source.isEnabled },
                set: { model.setSourceEnabled($0, for: source) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)

            Image(systemName: "folder.fill")
                .foregroundStyle(source.isEnabled ? accent : .secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(source.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(source.isEnabled ? .primary : .secondary)
                Text(source.url.path.abbreviatingHome())
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text("\(model.sourceCounts[source.url.path]?.formatted() ?? "0")")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Button {
                model.removeSource(source)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove this source and its indexed items")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            presetButton("Downloads", systemName: "arrow.down.circle", folder: downloadsURL)
            presetButton("Desktop", systemName: "menubar.dock.rectangle", folder: desktopURL)
            Spacer()
            Button {
                chooseFolder()
            } label: {
                Label("Add Folder\u{2026}", systemImage: "plus")
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    /// A one-click preset for a common folder. Hidden once that folder is already a source.
    @ViewBuilder
    private func presetButton(_ name: String, systemName: String, folder: URL) -> some View {
        if !model.sources.sources.contains(where: { $0.url.path == folder.path }) {
            Button {
                considerAdding(folder)
            } label: {
                Label(name, systemImage: systemName)
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Add flow

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        if panel.runModal() == .OK, let url = panel.url {
            considerAdding(url)
        }
    }

    /// Add the folder, but first count its images and, if that count is large, ask for
    /// confirmation so a big first-time index is never a surprise.
    private func considerAdding(_ url: URL) {
        let count = imageCount(in: url)
        if count > 500 {
            pendingLargeFolder = PendingFolder(url: url, imageCount: count)
        } else {
            model.addSource(url)
        }
    }

    /// A quick, shallow count of image files, just enough to decide whether to warn. Bounded so
    /// it never stalls on a huge tree.
    private func imageCount(in url: URL) -> Int {
        let exts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "bmp"]
        guard let e = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var count = 0
        for case let f as URL in e {
            if exts.contains(f.pathExtension.lowercased()) { count += 1 }
            if count > 5000 { break } // enough to know it is "large"
        }
        return count
    }

    private var downloadsURL: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    private var desktopURL: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }
}

/// A folder queued for a confirm-before-index prompt.
private struct PendingFolder: Identifiable {
    let url: URL
    let imageCount: Int
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

private extension String {
    /// Replace the home directory prefix with "~" for compact display.
    func abbreviatingHome() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return hasPrefix(home) ? "~" + dropFirst(home.count) : self
    }
}
