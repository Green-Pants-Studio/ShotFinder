import Foundation
import os

/// The app's shared logger. Uses the unified logging system so diagnostics show up in Console
/// and `log` streams with a stable subsystem, instead of failures vanishing into swallowed
/// `try?` calls. Category-scoped loggers keep the signal readable.
///
/// Usage: `log.error("...")`, `log.info("...")`. Interpolated values default to private in
/// release builds; mark non-sensitive values `privacy: .public` when they aid debugging.
let log = Logger(subsystem: "com.isaiahmcpeak.shotfinder", category: "app")

extension Logger {
    /// Indexing pipeline events (analyzer failures, write errors, progress).
    static let indexing = Logger(subsystem: "com.isaiahmcpeak.shotfinder", category: "indexing")
    /// Photos / PhotoKit events.
    static let photos = Logger(subsystem: "com.isaiahmcpeak.shotfinder", category: "photos")
}
