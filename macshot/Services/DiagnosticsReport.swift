import Foundation

/// What Settings › About › Copy Diagnostics copies: plain text somebody can
/// read through before they send it.
///
/// It is made from plain values. A display has a size but no name, a
/// microphone is only allowed or not, and settings come in through
/// `DiagnosticsSettings`. The log is the one place where a text from
/// elsewhere can turn up, so what isn't macshot's own wording there goes
/// through `PrivateTextScrubber` once more.
nonisolated struct DiagnosticsReport: Sendable {
    struct Display: Sendable {
        /// In points.
        var size: CGSize
        var scale: Double
        var refreshRate: Int
        var isBuiltIn: Bool
        var isMain: Bool
    }

    enum OwnLines: Sendable {
        case entries([OwnLog.Entry])
        /// Why there are none.
        case missing(String)
    }

    var app: String
    var version: String
    var signing: BuildOrigin.Signing
    var isSandboxed: Bool
    var launched: Date?
    var lastExit: LastExit
    var system: String
    /// Model, chip and memory.
    var mac: String
    var displays: [Display]
    var permissions: [AppPermission: AppPermission.State]
    /// Nil for one that has no chord.
    var shortcuts: [(slot: String, chord: String?)]
    var settings: [String]
    var log: OwnLines = .missing("it was not read")
    /// Names that must not come out of the log, besides those of the account
    /// and the Mac: devices, accounts, buckets, folders.
    var names: [String] = []

    /// A log line never fills the report on its own.
    static let longestLine = 400

    func text(at now: Date, in zone: TimeZone = .current) -> String {
        let date = Self.formatter("yyyy-MM-dd HH:mm:ss", zone)
        let sections: [(title: String, lines: [String])] = [
            ("\(app) diagnostics, \(Self.formatter("yyyy-MM-dd HH:mm:ss ZZZZZ", zone).string(from: now))", [
                "Names, paths, links and keys are left out, and so is everything you typed or captured. Read it before you share it.",
            ]),
            ("App", [
                "Version: \(version)",
                "Signed with: \(signing.description)",
                "Sandbox: \(isSandboxed ? "yes" : "no")",
                "Running since: \(launched.map(date.string) ?? "unknown")",
                "The run before: \(describe(lastExit, date))",
            ]),
            ("Mac", [system, mac] + displays.enumerated().map { "Display \($0.offset + 1): \(describe($0.element))" }),
            ("Permissions", AppPermission.allCases.map {
                "\(Self.words($0.rawValue)): \(permissions[$0].map { Self.words($0.rawValue) } ?? "unknown")"
            }),
            ("Shortcuts", shortcutLines),
            ("Settings (all others have their default)", settings.isEmpty ? ["None"] : settings),
            ("Log of this run", logLines(Self.formatter("MM-dd HH:mm:ss.SSS", zone))),
        ]
        return sections.map { ([$0.title] + $0.lines).joined(separator: "\n") }.joined(separator: "\n\n") + "\n"
    }

    private var shortcutLines: [String] {
        let unset = shortcuts.filter { $0.chord == nil }.map { Self.words($0.slot) }
        return shortcuts.compactMap { slot, chord in chord.map { "\(Self.words(slot)): \($0)" } }
            + (unset.isEmpty ? [] : ["Not set: \(unset.joined(separator: ", "))"])
    }

    private func describe(_ display: Display) -> String {
        let facts = [
            "\(Int(display.size.width)) x \(Int(display.size.height)) points at \(String(format: "%g", display.scale))x",
            "\(display.refreshRate) Hz", display.isBuiltIn ? "built-in" : nil, display.isMain ? "main" : nil,
        ]
        return facts.compactMap { $0 }.joined(separator: ", ")
    }

    private func describe(_ exit: LastExit, _ date: DateFormatter) -> String {
        guard case .unexpected(let note, let cause) = exit else { return "nothing unusual" }
        let reason: String
        switch cause {
        case .stopped: reason = "macOS or another program stopped it"
        case .macRestarted: reason = "the Mac restarted or lost power while it ran"
        case .crashed: reason = "it crashed or was forced to quit"
        }
        return "ended unexpectedly: \(reason)"
            + " (version \(note.version ?? "unknown"), started \(note.launched.map(date.string) ?? "at an unknown time"))"
    }

    // MARK: - Log

    private func logLines(_ time: DateFormatter) -> [String] {
        switch log {
        case .missing(let reason): return ["No lines: \(reason)"]
        case .entries(let entries) where entries.isEmpty: return ["No lines in the last \(OwnLog.hours) hours"]
        case .entries(let entries):
            let scrubber = PrivateTextScrubber(names: PrivateTextScrubber.ownNames + names)
            return entries.map { entry in
                let message = entry.parts.map { part -> String in
                    switch part {
                    case .words(let words): return words
                    case .value(let value): return scrubber.scrub(value)
                    case .hidden: return "<private>"
                    }
                }.joined().split(whereSeparator: \.isNewline).joined(separator: " ")
                let line = "\(time.string(from: entry.date)) \(entry.level) \(entry.category): \(message)"
                return line.count > Self.longestLine ? line.prefix(Self.longestLine) + "…" : line
            }
        }
    }

    // MARK: - Wording

    /// "screenRecording" as "Screen recording".
    static func words(_ name: String) -> String {
        let spaced = name.reduce(into: "") { text, character in
            // Only at the start of a hump, so "GIF" stays one word.
            if character.isUppercase, let last = text.last, last.isLowercase { text.append(" ") }
            text.append(character)
        }
        let lowered = spaced.split(separator: " ").map { $0.dropFirst().contains(where: \.isUppercase) ? String($0) : $0.lowercased() }
        let sentence = lowered.joined(separator: " ")
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter
    }
}
