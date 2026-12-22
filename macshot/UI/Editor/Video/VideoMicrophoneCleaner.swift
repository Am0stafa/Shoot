import AppKit
import AVFoundation

/// A project's cleaned-up microphone: made when the project asks for it, kept
/// beside the project, and found again the next time it is opened. Until it
/// is there, and if it can't be made, the recording plays as it is.
@MainActor
final class VideoMicrophoneCleaner {
    enum State: Equatable {
        case idle
        /// How far along it is, 0 to 1; nil while it looks for an earlier file.
        case running(Double?)
        case ready
        case failed
    }

    private(set) var state = State.idle {
        didSet { if state != oldValue { onChange?() } }
    }
    /// What plays in place of the recorded microphone, once it is ready.
    private(set) var media: VideoSoundLibrary.Media?
    /// Tells the editor's window about each new state.
    var onChange: (() -> Void)?
    /// What takes out the noise behind the voice (tests swap it).
    var isolation = MicrophoneCleanup.systemIsolation

    private unowned let document: VideoEditorDocument
    private unowned let library: VideoSoundLibrary
    private var task: Task<Void, Never>?
    /// Exports that wait for it. Their edit wants it, whatever the project
    /// says by now.
    private var waiting = 0

    init(document: VideoEditorDocument, library: VideoSoundLibrary) {
        self.document = document
        self.library = library
    }

    deinit { task?.cancel() }

    static var failureMessage: String { L("The audio couldn't be cleaned up. The original sound plays instead.") }

    /// Whether there is nothing more to wait for.
    var isSettled: Bool { state == .ready || state == .failed }

    /// Follows the project: makes the file when it is wanted, and stops when
    /// it no longer is. Turning it off and on again tries again after a
    /// failure.
    func update() {
        let isWanted = document.project.audio.cleansMicrophone && document.audioTrackCount > 0
        if isWanted {
            if state == .idle { start() }
        } else if waiting == 0 {
            task?.cancel()
            task = nil
            state = .idle
        }
    }

    /// Waits until it is ready or has failed.
    func wait(progress: @MainActor (Double) -> Void) async throws {
        waiting += 1
        defer {
            waiting -= 1
            update()
        }
        if state == .idle { start() }
        while case .running(let fraction) = state {
            progress(fraction ?? 0)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func start() {
        if media != nil { state = .ready; return }
        guard let directory = document.projectDirectory else { return fail() }
        state = .running(nil)
        let source = document.source.mediaURL, isolation = isolation
        // Keeps a temporary working copy of the video while it is read.
        let lease = document.source.lease
        // Looks now and then instead of holding on to the library: it goes
        // with its document.
        let levels: @MainActor @Sendable () throws -> VideoSoundLibrary.Analysis?? = { [weak library] in
            guard let library else { throw CancellationError() }
            return library.microphoneAnalysis
        }
        task = Task { [weak self] in
            defer { withExtendedLifetime(lease) {} }
            do {
                let report: @Sendable (Double) -> Void = { fraction in
                    DispatchQueue.main.async {
                        guard let self, case .running = self.state else { return }
                        self.state = .running(fraction)
                    }
                }
                var url = try await Self.make(from: source, in: directory, levels: levels, isolation: isolation, progress: report)
                if VideoSoundLibrary.Media(url: url) == nil {
                    // An earlier one that was damaged since.
                    try? FileManager.default.removeItem(at: url)
                    url = try await Self.make(from: source, in: directory, levels: levels, isolation: isolation, progress: report)
                }
                try Task.checkCancellation()
                guard let media = VideoSoundLibrary.Media(url: url) else { throw MediaExportPump.ExportError.emptyTrack }
                self?.finished(media)
            } catch {
                // Whoever cancelled it has already moved on.
                guard !Task.isCancelled else { return }
                self?.fail()
            }
        }
    }

    private func finished(_ media: VideoSoundLibrary.Media) {
        self.media = media
        task = nil
        state = .ready
        NotificationCenter.default.post(name: VideoSoundLibrary.didChange, object: library)
    }

    private func fail() {
        task = nil
        state = .failed
        // The window says so while there is one; an export that waits outlives it.
        if onChange == nil { (NSApp?.delegate as? AppDelegate)?.showFailureToast(Self.failureMessage) }
    }

    /// The cleaned-up file of a recording; makes it unless it is there.
    nonisolated private static func make(from source: URL, in directory: URL,
                                         levels: @escaping @MainActor @Sendable () throws -> VideoSoundLibrary.Analysis??,
                                         isolation: @escaping MicrophoneCleanup.Isolation,
                                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let url = directory.appendingPathComponent(try await MediaExportIO.perform { try MicrophoneCleanup.fileName(for: source) })
        if FileManager.default.fileExists(atPath: url.path) { return url }
        progress(0)
        var known = try await levels()
        while known == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            known = try await levels()
        }
        guard let analysis = known ?? nil else { throw MediaExportPump.ExportError.readerFailed }
        // Under its name only once it is complete.
        let unfinished = directory.appendingPathComponent("\(MicrophoneCleanup.namePrefix)\(UUID().uuidString).unfinished.m4a")
        defer { try? FileManager.default.removeItem(at: unfinished) }
        try await MediaExportIO.perform { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try await MicrophoneCleanup.write(source, levels: analysis.levels, speech: analysis.speech, to: unfinished,
                                          isolation: isolation, progress: progress)
        try await MediaExportIO.perform {
            // Another window with the same recording may have been faster.
            if !FileManager.default.fileExists(atPath: url.path) { try FileManager.default.moveItem(at: unfinished, to: url) }
            removeOutdated(in: directory, except: url.lastPathComponent)
        }
        return url
    }

    /// Files of a recording that was replaced, or made by an older version,
    /// and what a crash left behind.
    nonisolated private static func removeOutdated(in directory: URL, except current: String) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(MicrophoneCleanup.namePrefix) && name.hasSuffix(".m4a") && name != current {
            let url = directory.appendingPathComponent(name)
            // One that is being written right now belongs to another window.
            let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if !name.contains(".unfinished.") || changed < Date(timeIntervalSinceNow: -86_400) { try? FileManager.default.removeItem(at: url) }
        }
    }
}
