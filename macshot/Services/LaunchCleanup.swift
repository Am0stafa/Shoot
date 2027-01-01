import Foundation
import os

// MARK: - DirectorySweeper
//
// One place that knows how to walk a directory, read modification times,
// and delete files older than a TTL that pass a caller-supplied filter.
// Every cleanup we do at launch boils down to this operation — sharing
// the implementation keeps each cleaner down to declarative config.

enum DirectorySweeper {

    /// Result of a sweep, handy for logging.
    struct Result {
        var removed: Int = 0
        var bytesFreed: UInt64 = 0
    }

    /// Walk `directory` (no recursion), and delete regular files that
    /// satisfy `shouldDelete`. When `olderThan` is non-nil, files
    /// modified more recently than `now - olderThan` are skipped so
    /// in-flight writes can't get clobbered. Returns counts for logging.
    ///
    /// - Parameters:
    ///   - directory: Directory to scan. Missing directory → empty result.
    ///   - olderThan: Age gate. Pass nil to skip the age check entirely
    ///     (e.g. when using an independent signal like "orphaned from
    ///     an index file").
    ///   - shouldDelete: Filter run on the filename (last path component
    ///     only). Return true to include the file, false to leave it.
    @discardableResult
    static func sweep(directory: URL,
                      olderThan ttl: TimeInterval?,
                      now: Date = Date(),
                      shouldDelete: (String) -> Bool) -> Result {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return Result() }

        let cutoff: Date? = ttl.map { now.addingTimeInterval(-$0) }
        var result = Result()

        for url in contents {
            guard shouldDelete(url.lastPathComponent) else { continue }
            guard let values = try? url.resourceValues(forKeys: [
                .contentModificationDateKey, .isRegularFileKey, .fileSizeKey,
            ]) else { continue }
            guard values.isRegularFile == true else { continue }
            if let cutoff = cutoff {
                guard let modified = values.contentModificationDate,
                      modified < cutoff else { continue }
            }

            let size = UInt64(values.fileSize ?? 0)
            if (try? fm.removeItem(at: url)) != nil {
                result.removed += 1
                result.bytesFreed += size
            }
        }
        return result
    }

    /// Same idea for subdirectories, which `sweep` deliberately skips. Used for
    /// the share scratch folder, where each share gets its own directory so two
    /// files with the same name can't collide.
    @discardableResult
    static func sweepDirectories(in directory: URL,
                                 olderThan ttl: TimeInterval,
                                 shouldDelete: (String) -> Bool = { _ in true }) -> Result {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return Result() }

        let cutoff = Date().addingTimeInterval(-ttl)
        var result = Result()

        for var url in contents {
            guard shouldDelete(url.lastPathComponent) else { continue }
            // A share can get a new day while this runs (see ScratchHold), and the
            // listing remembers the old one.
            url.removeAllCachedResourceValues()
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey]),
                  values.isDirectory == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }

            let size = directorySize(at: url)
            if (try? fm.removeItem(at: url)) != nil {
                result.removed += 1
                result.bytesFreed += size
            }
        }
        return result
    }

    private static func directorySize(at url: URL) -> UInt64 {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsSubdirectoryDescendants])) ?? []
        return contents.reduce(0) { total, file in
            total + UInt64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }
}

// MARK: - LaunchCleaner

/// One discrete cleanup task that runs at app launch. Each implementation
/// encodes a single rule ("sweep X older than Y") and nothing else —
/// add a new cleaner by conforming, then registering in `LaunchCleanup.all`.
/// What piles up while macshot stays open is also in `LaunchCleanup.periodic`.
protocol LaunchCleaner {
    /// Short name used for debug logging.
    var name: String { get }
    /// Do the work. Expected to run quickly (I/O only) and return. The
    /// caller dispatches to a background queue, so implementations are
    /// free to block.
    func sweep() -> DirectorySweeper.Result
}

// MARK: - Registry

enum LaunchCleanup {

    /// All cleaners that should run on launch. Order doesn't matter.
    /// Adding a new leak handler is a one-line addition here plus a new
    /// `LaunchCleaner`-conforming type.
    static let all: [LaunchCleaner] = [
        TmpFileCleaner(),
        EditorSourceCleaner(),
        ScratchDirectoryCleaner(),
        LegacyClipboardBackingDirectoryCleaner(),
        LegacyClipboardTmpDirectoryCleaner(),
        TimingLogCleaner(),
    ]

    /// Those that run again while macshot stays open, for days or weeks. Under
    /// disk pressure macOS purges the caches and temporary files of sandboxed
    /// apps, and it kills an idle app to do so (0xBADDD15C): the less there is,
    /// the less reason it has.
    static let periodic: [LaunchCleaner] = [
        TmpFileCleaner(),
        ScratchDirectoryCleaner(),
    ]

    private static var periodicTimer: DispatchSourceTimer?

    /// Keeps answers from the network in memory and empties what older versions
    /// stored in Library/Caches. A translation request has the recognized text
    /// in its address, which such a cache writes to disk.
    static func configureZeroDiskURLCache(memoryCapacity: Int = 4 * 1024 * 1024) {
        URLCache.shared.removeAllCachedResponses()
        URLCache.shared = URLCache(memoryCapacity: memoryCapacity, diskCapacity: 0)
    }

    /// Run every cleaner off the main thread. Safe to call from
    /// `applicationDidFinishLaunching`.
    static func runAll() {
        run(all)
    }

    /// Repeats the periodic sweep until `stopPeriodicSweep`. The leeway lets
    /// macOS fire the timer together with others.
    static func schedulePeriodicSweep(interval: TimeInterval = 60 * 60, cleaners: [LaunchCleaner] = periodic) {
        stopPeriodicSweep()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(60))
        timer.setEventHandler { MainActor.assumeIsolated { _ = sweepWhenIdle(cleaners) } }
        timer.resume()
        periodicTimer = timer
    }

    static func stopPeriodicSweep() {
        periodicTimer?.cancel()
        periodicTimer = nil
    }

    /// Leaves this round out while an export, a save or an upload runs: the
    /// files it works on can be older than any limit, for example after a
    /// weekend with the lid closed.
    static func sweepWhenIdle(_ cleaners: [LaunchCleaner] = periodic,
                              work: MediaExportCoordinator? = nil) -> Bool {
        guard !(work ?? .shared).hasActiveJobs else { return false }
        ClipboardFile.releaseIfReplaced()
        run(cleaners)
        return true
    }

    private static func run(_ cleaners: [LaunchCleaner]) {
        DispatchQueue.global(qos: .utility).async {
            for cleaner in cleaners {
                let result = cleaner.sweep()
                if result.removed > 0 {
                    Log.lifecycle.info("\(cleaner.name, privacy: .public) removed \(result.removed) files, \(result.bytesFreed) bytes")
                }
            }
        }
    }
}

// MARK: - Concrete cleaners

private struct EditorSourceCleaner: LaunchCleaner {
    let name = "EditorSourceCleaner"
    func sweep() -> DirectorySweeper.Result {
        // APFS clones can share blocks with the original, so a file's logical
        // size is not a meaningful estimate of reclaimed storage here.
        DirectorySweeper.Result(removed: VideoSourceSnapshot.removeAbandonedTemporaryCopies())
    }
}

/// Sweeps macshot-owned files from `NSTemporaryDirectory()` that match
/// known stale patterns — legacy UUID-named clipboard PNGs, date-named
/// captures, microphone scratch, debug logs, upload intermediates,
/// UUID-named GIF/MP4 scratch files, and macOS sandbox quarantine stubs.
///
/// Preserves:
///   - `macshot-clipboard.png` and `macshot-clipboard-recording.*`
///     (fixed paths that are always-overwritten by design).
///
/// `Recording *` files ARE swept after the 24-hour TTL — see the rationale on
/// `stalePrefixes` below. (An older version of this comment claimed they were
/// preserved, which contradicted the code.)
///
/// 24-hour TTL so in-flight operations can't get clobbered.
struct TmpFileCleaner: LaunchCleaner {
    let name = "TmpFileCleaner"
    var temporaryFolder = FileManager.default.temporaryDirectory

    /// One day — long enough to cover "copied yesterday, paste today"
    /// and short enough that abandoned temporaries don't accumulate.
    private let ttl: TimeInterval = 24 * 60 * 60

    /// Filename prefixes we know are ours. The `macshot-clipboard-`
    /// prefix here is intentional to catch the *legacy* UUID-named form
    /// from pre-fix builds; the current single-file `macshot-clipboard.png`
    /// is explicitly preserved in the filter below.
    ///
    /// "Recording " is included now that every `recordingOnStop` branch
    /// either moves the file out of tmp (editor save / finder reveal) or
    /// replaces it at a fixed path (clipboard). Any `Recording *` still
    /// in tmp after 24 hours was definitely abandoned — e.g. the user
    /// cancelled the Save panel on the finder path, or the app crashed
    /// mid-editor-session before `deleteOnClose` fired.
    private let stalePrefixes: [String] = [
        "macshot-clipboard-",
        "macshot_upload_",
        "macshot_mic_",
        "macshot_cursor_debug",
        "macshot_",
        "Recording ",
    ]

    /// Extensions that, when paired with a UUID basename, are our scratch
    /// output (GIF conversion, video re-encode, copy-with-edits export —
    /// which keeps the source container, so .mov and .m4v too).
    private let uuidScratchExtensions: Set<String> = ["gif", "mp4", "mov", "m4v"]

    func sweep() -> DirectorySweeper.Result {
        return DirectorySweeper.sweep(
            directory: temporaryFolder,
            olderThan: ttl,
            shouldDelete: isStale(name:)
        )
    }

    private func isStale(name: String) -> Bool {
        // Preserve always-overwritten fixed paths.
        if name == "macshot-clipboard.png" { return false }
        if name.hasPrefix("macshot-clipboard-recording.") { return false }
        if ScratchHold.isHeld(name) { return false }

        if stalePrefixes.contains(where: { name.hasPrefix($0) }) { return true }
        if isUUIDScratchFile(name: name) { return true }
        if isSandboxQuarantineFile(name: name) { return true }
        return false
    }

    /// "<UUID>.gif" / "<UUID>.mp4" — scratch tmps from GIF conversion and
    /// video re-encode paths.
    private func isUUIDScratchFile(name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard uuidScratchExtensions.contains(ext) else { return false }
        let base = (name as NSString).deletingPathExtension
        return UUID(uuidString: base) != nil
    }

    /// "<UUID>.gif.sb-XXXX-YYYY" — macOS sandbox write-quarantine stubs.
    /// They only appear in our container, so always safe to clean.
    private func isSandboxQuarantineFile(name: String) -> Bool {
        guard name.contains(".sb-") else { return false }
        guard let firstDot = name.firstIndex(of: ".") else { return false }
        return UUID(uuidString: String(name[..<firstDot])) != nil
    }
}

/// Sweeps the files that were made for one use: `tmp/macshot-share/`, which
/// holds what was dragged out, shared or copied under the name the user chose,
/// and the audio of captions that a quit or a crash cut off.
///
/// Nothing says when the other app is done with a file: an open Mail draft still
/// reads its attachment from here, and a video can be pasted hours after it was
/// copied. So a file gets a day, and more while a `ScratchHold` keeps it.
struct ScratchDirectoryCleaner: LaunchCleaner {
    let name = "ScratchDirectoryCleaner"
    var temporaryFolder = FileManager.default.temporaryDirectory
    private let ttl: TimeInterval = 24 * 60 * 60

    func sweep() -> DirectorySweeper.Result {
        let shares = temporaryFolder.appendingPathComponent(TmpScratchDirectory.name)
        return [
            // Each share writes into its own subfolder (see TmpScratchDirectory);
            // loose files are from older builds.
            DirectorySweeper.sweep(directory: shares, olderThan: ttl, shouldDelete: { _ in true }),
            DirectorySweeper.sweepDirectories(in: shares, olderThan: ttl) { !ScratchHold.isHeld($0) },
            DirectorySweeper.sweepDirectories(in: temporaryFolder, olderThan: ttl) {
                $0.hasPrefix(VideoCaptionTranscriber.folderPrefix) && !ScratchHold.isHeld($0)
            },
        ].reduce(into: DirectorySweeper.Result()) { total, part in
            total.removed += part.removed
            total.bytesFreed += part.bytesFreed
        }
    }
}

/// Sweeps the legacy clipboard backing folder from builds that put file URLs on the pasteboard.
/// The 7-day TTL matches the old retention so clipboard history entries don't break on update.
private struct LegacyClipboardBackingDirectoryCleaner: LaunchCleaner {
    let name = "LegacyClipboardBackingDirectoryCleaner"

    func sweep() -> DirectorySweeper.Result {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return DirectorySweeper.Result()
        }
        let dir = appSupport
            .appendingPathComponent("com.sw33tlie.macshot", isDirectory: true)
            .appendingPathComponent("clipboard", isDirectory: true)
        let result = DirectorySweeper.sweep(
            directory: dir,
            olderThan: 7 * 24 * 60 * 60,
            shouldDelete: { _ in true }
        )
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: dir.path), remaining.isEmpty {
            try? FileManager.default.removeItem(at: dir)
        }
        return result
    }
}

/// Sweeps the legacy `/tmp/macshot-clipboard/` folder used by older builds.
/// Keep a 24h TTL so an update/restart does not immediately break a pasteboard
/// item copied right before the app was relaunched.
private struct LegacyClipboardTmpDirectoryCleaner: LaunchCleaner {
    let name = "LegacyClipboardTmpDirectoryCleaner"
    private let ttl: TimeInterval = 24 * 60 * 60

    func sweep() -> DirectorySweeper.Result {
        return DirectorySweeper.sweep(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("macshot-clipboard"),
            olderThan: ttl,
            shouldDelete: { _ in true }
        )
    }
}
