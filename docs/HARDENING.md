# Hardening Plan

A professional-grade pass before demo users. Findings are from an audit of the actual code, ranked by what a reviewer would flag first.

## Audit summary (what is already good)

- SQL is parameterized throughout; the one interpolated migration value is escaped (`''` doubling). No injection surface in the query path.
- The `unzip` shell-out uses `Process.arguments` (an array), not a shell string, so a hostile filename cannot inject a command.
- One `try!`, zero `as!`, zero `fatalError`: a very small crash surface.
- No hardcoded secrets, no network calls, no telemetry. Fully local by design.
- Database access is serialized on a dedicated queue (thread-safe).

## Findings and tasks, by priority

### P0: release blockers

1. **Graceful database-open failure.** `AppModel` opens the index with `try!`; a corrupt or unwritable index hard-crashes on launch. Handle the error and show a recoverable state (offer to rebuild the index) instead of crashing.
2. **Notarization-ready build.** `build-app.sh` ad-hoc signs with no hardened runtime. Add a signed-release path (see RELEASE.md).

### P1: professional standards

3. **Test suite.** No tests exist today. Add an `XCTest` target covering the engine core: FTS query building, tier assignment, filter matching, snippet extraction, date extraction, and the color-bucket logic. These are pure and high-value. (Sequenced AFTER Wave 5 lands so tests target the final schema.)
4. **Error handling and logging.** ~31 `try?` calls swallow errors silently, leaving no diagnostic trail in the field. Introduce a lightweight logger (`os.Logger`) and log where failures matter (index writes, analyzer failures, Photos requests), while keeping genuinely ignorable failures explicit.
5. **Analyzer input hardening.** File analyzers run over arbitrary user files (including a junk-drawer Downloads folder). Confirm each fails closed on malformed input: truncated images, encrypted or corrupt PDFs, zip bombs in `.docx`, huge files. Add size/time caps where missing.

### P2: repo hygiene and polish

6. **LICENSE** and a short **CONTRIBUTING** note.
7. **Continuous integration** (GitHub Actions): build + test on push, so the main branch is always green.
8. **Inline docs pass** on the public engine API so the library reads as a deliberate interface.

## Coordination note

Wave 5 (visual recognition) is in progress in a separate session and will modify `IndexStore` (schema), `SearchEngine`, and the analyzers. To avoid conflicts:

- Do the P0 DB-open fix, the build script, and P2 repo hygiene FIRST (they do not touch Wave 5's files, or touch them minimally).
- Do the engine test suite and analyzer hardening AFTER Wave 5 merges, so they target the final code.
- Coordinate any `IndexStore` edit against the Wave 5 branch before committing.
