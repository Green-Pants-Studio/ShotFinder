# ShotFinder

A fast, local, private search engine for your own visual memory on macOS. Find any screenshot (and, increasingly, any file) by the text on it or by what it means, even when you have forgotten the name, the folder, or the format.

Finder searches filenames. Spotlight does not read the content of images. ShotFinder runs OCR and on-device semantic embedding over your library so you can search for "the insurance card" or "that flight to Austin" and actually find it.

## Why it exists

The real job: "I'm pretty sure a while ago I got something from someone about X." You do not remember whether it was a screenshot, a PDF, or a photo. ShotFinder is built so the format and location do not matter, because when you are searching, you do not remember them either.

## How it works

Everything runs on-device. Nothing is uploaded.

- **OCR** (Apple Vision) extracts the text on every image.
- **Image recognition** (Apple Vision) tags what each image depicts, so "beach" or "dog" finds a photo with no text on it at all.
- **Semantic embedding** (Apple NaturalLanguage) captures meaning, so a query can match content that shares no literal words.
- **SQLite + FTS5** stores the index, with the embedding cached in memory for instant search.
- **Tiered ranking** puts exact text matches above semantically related ones, with phrase and recency boosts.

## Building

Requires macOS 14+ and a Swift toolchain.

```sh
swift build                 # build everything (engine, CLI, app)
./build-app.sh release      # assemble and sign the .app bundle
open build/ShotFinder.app   # run it
```

The CLI is a proving ground for the engine:

```sh
shotfinder index <folder>          # build or update the index
shotfinder search <query>          # keyword + semantic search
shotfinder search <query> --exact  # precision: literal matches only, no semantic
shotfinder stats                   # index size and model status
```

A quoted query means a verbatim phrase: `shotfinder search '"insurance card"'`.

## Layout

- `Sources/ShotFinderEngine`: the core. OCR, embedding, index store, search, snippet extraction.
- `Sources/shotfinder-cli`: command-line interface to the engine.
- `Sources/ShotFinderApp`: the SwiftUI menu-bar app.

## What it indexes

Any of these files, in any folder you add as a source:

- **Images** (`.png .jpg .heic` and more): OCR plus scene/object recognition via Apple Vision.
- **PDFs**: the embedded text layer, with an OCR fallback for scanned documents.
- **Text**: `.txt .md .csv .rtf .log`.
- **Documents**: `.docx` and legacy `.pages`.

Adding a format is a one-file analyzer plus a one-line registration, thanks to a pluggable analyzer registry.

## Status

Active development. In place: multi-format search across multiple folders, on-device image recognition so photos are findable by what they depict, iCloud Photos (iPhone screenshots) via PhotoKit, filters (date, light/dark, color, source, file type, and recognized content), an exact/precision mode for when you know the literal word or phrase, tiered ranking with phrase and recency boosts, auto-indexing, a global hotkey, multi-file drag-out, grid and list views, and a welcoming home screen.
