import Foundation
import os

/// Times one capture from the shortcut to the end of its overlay. It exists
/// to hunt slow captures, so a release build makes none unless the hidden
/// setting asks for it:
///
///     defaults write com.sw33tlie.macshot.macshot debugTimingTrace -bool true
nonisolated final class CaptureTimingTrace: @unchecked Sendable {
    static let enabledKey = "debugTimingTrace"

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if let stored = defaults.object(forKey: enabledKey) as? Bool { return stored }
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    private struct Entry {
        let label: String
        let elapsed: TimeInterval
        let delta: TimeInterval
        let thread: String
    }

    private let lock = NSLock()
    private let startTime: CFAbsoluteTime
    private var lastTime: CFAbsoluteTime
    private var entries: [Entry] = []

    init(startAbsoluteTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        self.startTime = startAbsoluteTime
        self.lastTime = startAbsoluteTime
        Log.capture.info("=== TRACE START ===")
    }

    /// `mark` for code that takes a closure. Without a trace it gets nil and
    /// builds no labels.
    var marker: @Sendable (String) -> Void { { [self] in mark($0) } }

    func mark(_ label: String) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let entry = Entry(
            label: label,
            elapsed: now - startTime,
            delta: now - lastTime,
            thread: Thread.isMainThread ? "main" : "bg")
        entries.append(entry)
        lastTime = now
        lock.unlock()
        Log.capture.info("\(entry.elapsed * 1000, format: .fixed(precision: 1))ms (+\(entry.delta * 1000, format: .fixed(precision: 1))) [\(entry.thread, privacy: .public)] \(label, privacy: .public)")
    }

    func measure<T>(_ label: String, _ work: () -> T) -> T {
        mark("\(label) begin")
        let result = work()
        mark("\(label) end")
        return result
    }

    func report(finalLabel: String) -> String {
        mark(finalLabel)

        lock.lock()
        let snapshot = entries
        lock.unlock()

        let total = snapshot.last?.elapsed ?? 0
        var lines: [String] = []
        lines.append("macshot capture timing — total: \(Self.format(total))")
        lines.append("")
        lines.append(" elapsed    delta  thread  event")
        lines.append("-----------------------------------------------")
        for entry in snapshot {
            lines.append(String(
                format: "%8.1f  %7.1f  %-6@  %@",
                entry.elapsed * 1000,
                entry.delta * 1000,
                entry.thread as NSString,
                entry.label as NSString))
        }
        return lines.joined(separator: "\n")
    }

    private static func format(_ interval: TimeInterval) -> String {
        String(format: "%.1f ms", interval * 1000)
    }
}

/// The file the traces go to, `timing.log` in the app's Application Support
/// folder. A full one becomes `timing.old.log`, in place of the one before it,
/// so the two never take more than twice `limit`.
nonisolated struct TimingLog: Sendable {
    static let shared = TimingLog(folder: folder)
    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("macshot", isDirectory: true)
    private static let queue = DispatchQueue(label: "com.sw33tlie.macshot.timing-log", qos: .utility)

    let folder: URL
    var limit = 1_000_000

    var url: URL { folder.appendingPathComponent("timing.log") }
    var oldURL: URL { folder.appendingPathComponent("timing.old.log") }

    /// Adds a trace in the background, with the time it ended so a first and a
    /// later capture are easy to compare.
    func save(_ report: String, at date: Date = Date()) {
        Self.queue.async {
            do {
                try append("\n========== \(ISO8601DateFormatter().string(from: date)) ==========\n\(report)\n")
            } catch {
                Log.capture.error("The timing report was not written: \(Log.describe(error), privacy: .public)")
            }
        }
    }

    func append(_ text: String) throws {
        let files = FileManager.default
        let entry = Data(text.utf8).prefix(limit)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = (try? files.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > 0, size + entry.count > limit {
            // The file kept from last time goes first, or the move would fail.
            try? files.removeItem(at: oldURL)
            // An always-on trace of an older version could have grown to any size.
            if size > limit { try files.removeItem(at: url) } else { try files.moveItem(at: url, to: oldURL) }
        }
        guard files.fileExists(atPath: url.path) else { return try entry.write(to: url, options: .atomic) }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: entry)
    }
}

/// Removes traces nobody added to for a week. Older versions traced every
/// capture into a file without a limit, which would otherwise stay for good.
struct TimingLogCleaner: LaunchCleaner {
    let name = "TimingLogCleaner"
    var log = TimingLog.shared

    func sweep() -> DirectorySweeper.Result {
        let names = [log.url.lastPathComponent, log.oldURL.lastPathComponent]
        return DirectorySweeper.sweep(directory: log.folder, olderThan: 7 * 24 * 60 * 60) { names.contains($0) }
    }
}
