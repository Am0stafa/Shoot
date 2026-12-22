import Foundation
import os

/// How the run before this one ended, as far as anybody can tell.
nonisolated enum LastExit: Equatable, Sendable {
    /// It quit, or there was none.
    case nothingUnusual
    case unexpected(RunNote, Cause)

    enum Cause: Equatable, Sendable {
        /// macOS or another program told it to stop (SIGTERM), for example to
        /// get memory back.
        case stopped
        /// The Mac was shut down, restarted or lost power while it ran.
        case macRestarted
        /// It crashed, or it was forced to quit.
        case crashed
    }

    /// - Parameters:
    ///   - notes: What earlier runs left, by the process that wrote it.
    ///   - running: Other processes of this app. The one that "Restart
    ///     macshot" replaces is still on its way out while this one starts.
    ///   - stopped: When a run last wrote down that it was told to stop.
    ///   - booted: When this Mac started.
    init(notes: [pid_t: RunNote], running: [pid_t], stopped: Date?, booted: Date) {
        let left = notes.filter { !running.contains($0.key) }.values
        guard let note = left.max(by: { ($0.launched ?? .distantPast) < ($1.launched ?? .distantPast) }) else {
            self = .nothingUnusual
            return
        }
        guard let launched = note.launched else { self = .unexpected(note, .crashed); return }
        if let stopped, stopped >= launched {
            self = .unexpected(note, .stopped)
        } else {
            self = .unexpected(note, booted > launched ? .macRestarted : .crashed)
        }
    }
}

/// What a run writes down about itself when it starts.
nonisolated struct RunNote: Codable, Equatable, Sendable {
    var launched: Date?
    var version: String?

    init(launched: Date?, version: String?) {
        self.launched = launched
        self.version = version
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        launched = values.decodeOptional(.launched)
        version = values.decodeOptional(.version)
    }
}

/// Keeps a small file while macshot runs and removes it when it quits, after
/// everything a quit waits for. A file that is still there at the next launch
/// tells that the run which wrote it never got that far. Nothing pops up: the
/// log and Copy Diagnostics say so.
///
/// Every process has a file of its own, named after the app's identifier and
/// the process, so nobody removes or reads another's: neither a second copy
/// that quits at once, nor the two that overlap when macshot restarts, nor a
/// build with another identifier that shares the folder.
@MainActor
final class RunRecord {
    static let shared = RunRecord()

    private(set) var lastExit = LastExit.nothingUnusual
    private(set) var launched: Date?
    private let folder: URL
    private let prefix: String
    private let pid: pid_t
    private var file: URL?

    init(folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("macshot", isDirectory: true),
         bundleID: String = Log.subsystem, pid: pid_t = getpid()) {
        self.folder = folder
        prefix = "running-\(bundleID)-"
        self.pid = pid
    }

    /// Not for a copy that is about to quit because another one runs.
    func begin(otherPIDs: [pid_t], launched: Date, version: String,
               stopped: Date? = RunRecord.lastTimeToldToStop(), booted: Date = RunRecord.bootDate()) {
        self.launched = launched
        let notes = leftNotes()
        lastExit = LastExit(notes: notes.mapValues { $0.note }, running: otherPIDs, stopped: stopped, booted: booted)
        for (pid, left) in notes where !otherPIDs.contains(pid) { try? FileManager.default.removeItem(at: left.url) }

        Log.lifecycle.notice("Started version \(version, privacy: .public)")
        if case .unexpected(let note, let cause) = lastExit {
            Log.lifecycle.error("The run before ended unexpectedly: \(String(describing: cause), privacy: .public), version \(note.version ?? "?", privacy: .public)")
        }

        let url = folder.appendingPathComponent("\(prefix)\(pid).json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(RunNote(launched: launched, version: version)).write(to: url, options: .atomic)
            file = url
        } catch {
            Log.lifecycle.error("This run was not written down: \(Log.describe(error), privacy: .public)")
        }
    }

    /// The very last thing before the process exits.
    func end() {
        guard let file else { return }
        try? FileManager.default.removeItem(at: file)
        self.file = nil
    }

    private func leftNotes() -> [pid_t: (url: URL, note: RunNote)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var notes: [pid_t: (url: URL, note: RunNote)] = [:]
        for url in files where url.pathExtension == "json" && url.lastPathComponent.hasPrefix(prefix) {
            guard let pid = pid_t(url.deletingPathExtension().lastPathComponent.dropFirst(prefix.count)) else { continue }
            // The file alone says the run didn't quit, even if nothing in it
            // can be read.
            let note = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(RunNote.self, from: $0) }
            notes[pid] = (url, note ?? RunNote(launched: nil, version: nil))
        }
        return notes
    }

    // MARK: - What the system knows

    /// The file the SIGTERM handler writes a line to (`setupSignalHandlers`).
    nonisolated static let terminationLogURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/macshot/termination.log")

    nonisolated static func lastTimeToldToStop(log: URL = terminationLogURL) -> Date? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: log.path),
              (values[.size] as? Int ?? 0) > 0 else { return nil }
        return values[.modificationDate] as? Date
    }

    /// This clock also runs while the Mac sleeps, unlike `systemUptime`.
    nonisolated static func bootDate(now: Date = Date()) -> Date {
        now.addingTimeInterval(-Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000)
    }
}
