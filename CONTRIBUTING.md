# Contributing to ShotFinder

ShotFinder is currently proprietary (see `LICENSE`). This guide is for authorized
contributors. It documents how the project is built and the standards to hold to.

## Development setup

Requires macOS 14+ and a Swift toolchain (Xcode or the Swift toolchain alone).

```sh
swift build                 # build engine, CLI, and app
swift test                  # run the test suite
./build-app.sh release      # assemble the runnable .app bundle
open build/ShotFinder.app
```

The CLI is the engine's proving ground and the fastest way to test search behavior:

```sh
swift run shotfinder search "your query"
swift run shotfinder stats
```

## Architecture

- `Sources/ShotFinderEngine` is a pure library: OCR, embedding, the SQLite index, search, and the file analyzers. It has no UI dependencies and is where the testable logic lives.
- `Sources/ShotFinderApp` is the SwiftUI app: it composes the engine and owns all UI, PhotoKit, and window concerns.
- `Sources/shotfinder-cli` is a thin CLI over the engine.

New file formats are added by writing a `FileAnalyzer` and registering it in `AnalyzerRegistry`; nothing else changes.

## Conventions

- All database access goes through `IndexStore`, which serializes every operation on a private queue. Any new public method there must run inside `sync { }`.
- Prefer parameterized SQL; never interpolate user input into a query.
- Handle errors rather than swallowing them: log with `os.Logger` where a failure matters.
- Keep the engine free of UI imports so it stays testable and reusable.
- No em dashes in code, comments, or docs (project style).

## Before opening a pull request

- `swift build` is warning-free.
- `swift test` passes.
- New behavior has a test.
- Commits explain why, not just what.
