import Foundation
import os

/// The one way macshot writes to the system log. Every line carries the app's
/// bundle identifier as its subsystem and one of a few categories, so a single
/// filter shows them all, in Console and in Settings › About › Copy
/// Diagnostics:
///
///     import os   // where a line interpolates values
///
///     Log.recording.notice("The take has \(frames) frames")
///     Log.export.error("A file was not written: \(Log.describe(error), privacy: .public)")
///
/// What a line may hold:
/// - Its fixed text and its numbers are readable by everybody. A string value
///   is hidden (`<private>`) unless it is marked `.public`.
/// - Only mark something `.public` that can't name the user, a file or
///   anything they typed or captured: a state, a format, a count, an error
///   through `describe(_:)`, or a text somebody else wrote through
///   `scrub(_:)`. Never a path, a file or window title, a device name, a
///   link, a key, or `localizedDescription`, which quotes file names.
///
/// `.info` stays in memory until the system needs the room, `.notice` is kept,
/// `.error` is something that went wrong. `.fault` is for a bug in macshot
/// itself: macOS collects those in its own reports.
nonisolated enum Log {
    enum Category: String, CaseIterable, Sendable {
        case capture, recording, export, ocr, hotkeys, history, ui, lifecycle
    }

    static let subsystem = Bundle.main.bundleIdentifier ?? "com.sw33tlie.macshot.macshot"

    static let capture = logger(.capture)
    static let recording = logger(.recording)
    static let export = logger(.export)
    static let ocr = logger(.ocr)
    static let hotkeys = logger(.hotkeys)
    static let history = logger(.history)
    static let ui = logger(.ui)
    static let lifecycle = logger(.lifecycle)

    private static func logger(_ category: Category) -> Logger {
        Logger(subsystem: subsystem, category: category.rawValue)
    }

    /// An error as its domain and code, with the errors behind it, such as
    /// "NSCocoaErrorDomain 640 (NSPOSIXErrorDomain 28)". Its text stays out:
    /// `localizedDescription` quotes file names, and so do the values some of
    /// the app's own errors carry.
    static func describe(_ error: Error) -> String { describe(error, depth: 0) }

    private static func describe(_ error: Error, depth: Int) -> String {
        let bridged = error as NSError
        var text = "\(bridged.domain) \(caseName(of: error) ?? String(bridged.code))"
        // Deep enough for the POSIX error behind a Cocoa one behind an
        // AVFoundation one, and never endless.
        if depth < 3, let cause = bridged.underlyingErrors.first {
            text += " (\(describe(cause, depth: depth + 1)))"
        }
        return text
    }

    /// The name of a Swift enum's case, without what it carries. An error's
    /// code is only the position of its case, which tells a reader nothing.
    private static func caseName(of error: Error) -> String? {
        let mirror = Mirror(reflecting: error)
        guard mirror.displayStyle == .enum else { return nil }
        if let label = mirror.children.first?.label { return label }
        // As `Any`: every `Error` can be read as an NSError, which has a
        // description, and the compiler takes the test for always true.
        return (error as Any) is CustomStringConvertible ? nil : String(describing: error)
    }

    /// A text macshot didn't word itself, such as macOS explaining a failure,
    /// without the names in it.
    static func scrub(_ text: String) -> String { scrubber.scrub(text) }

    private static let scrubber = PrivateTextScrubber(names: PrivateTextScrubber.ownNames)
}
