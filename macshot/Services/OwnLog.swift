import Foundation
import OSLog

/// The lines this process wrote through `Log`, as Copy Diagnostics shows them.
///
/// macOS hands a process its own private values in the clear, also inside
/// `composedMessage`. So a line is put together again from its pieces: the
/// words of the source, and the values marked public.
nonisolated enum OwnLog {
    struct Entry: Sendable, Equatable {
        var date: Date
        var level: String
        var category: String
        var parts: [Part]
    }

    enum Part: Sendable, Equatable {
        /// The line's own words, as they stand in the source.
        case words(String)
        case value(String)
        case hidden
    }

    /// How far back it looks. A menu bar app can run for weeks.
    static let hours = 24

    /// This run's last `limit` lines. It asks the log service, which takes
    /// seconds on a busy Mac: never call it on the main thread.
    static func recent(_ limit: Int) throws -> [Entry] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        // Only forward: macOS ignores `.reverse` for the current process.
        let all = try store.getEntries(at: store.position(date: Date(timeIntervalSinceNow: -Double(hours) * 3600)),
                                       matching: NSPredicate(format: "subsystem == %@", Log.subsystem))
        var recent: [Entry] = []
        for case let entry as OSLogEntryLog in all {
            recent.append(Entry(date: entry.date, level: name(of: entry.level), category: entry.category,
                                parts: entry.components.flatMap(parts)))
            if recent.count >= limit * 2 { recent.removeFirst(limit) }
        }
        return recent.suffix(limit)
    }

    private static func parts(of component: OSLogMessageComponent) -> [Part] {
        let words = Part.words(component.formatSubstring)
        let mark = component.placeholder
        switch component.argumentCategory {
        case .undefined: return [words]
        case .string: return [words, value(component.argumentStringValue, isText: true, placeholder: mark)]
        case .int64: return [words, value(String(component.argumentInt64Value), isText: false, placeholder: mark)]
        case .uInt64: return [words, value(String(component.argumentUInt64Value), isText: false, placeholder: mark)]
        case .double:
            let number = component.argumentDoubleValue.formatted(
                .number.precision(.fractionLength(0...3)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
            return [words, value(number, isText: false, placeholder: mark)]
        case .data: return [words, .hidden]
        @unknown default: return [words, .hidden]
        }
    }

    /// A text is private unless its line marked it public. A number is public
    /// unless its line marked it private.
    static func value(_ value: String?, isText: Bool, placeholder: String) -> Part {
        guard let value, !placeholder.contains("private"), !placeholder.contains("sensitive"),
              !isText || placeholder.contains("public") else { return .hidden }
        return .value(value)
    }

    private static func name(of level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        case .undefined: return "?"
        @unknown default: return "?"
        }
    }
}
