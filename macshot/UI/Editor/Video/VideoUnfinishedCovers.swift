import Foundation

/// Covers that are still being worked out: a box that is being followed
/// through the recording, or a search for private text. A file made meanwhile
/// would show what they are there to hide, so it waits for them.
@MainActor
final class VideoUnfinishedCovers {

    /// Puts what was found into an edit, of which a file shows this part of the
    /// recording. Throws when the user has to look at it before anything goes out.
    typealias Change = @MainActor (_ project: VideoProject, _ shown: ClosedRange<Double>) throws -> Void

    /// Something that is worked out in the background, until somebody says how
    /// it ended. The editor keeps it, and so does every file that waits for it.
    /// Once none of them is left, nobody needs it and it stops.
    @MainActor
    final class Work {
        /// What a file says while it waits for this.
        let status: String
        /// It changes nothing, and only says whether somebody has to look first.
        fileprivate let isQuestion: Bool
        fileprivate let concerns: @MainActor (VideoProject) throws -> Bool
        fileprivate private(set) var progress = 0.0
        fileprivate private(set) var result: Result<Change, Error>?
        private nonisolated let halt: @Sendable () -> Void

        fileprivate init(status: String, isQuestion: Bool, halt: @escaping @Sendable () -> Void, concerns: @escaping @MainActor (VideoProject) throws -> Bool) {
            self.status = status
            self.isQuestion = isQuestion
            self.halt = halt
            self.concerns = concerns
        }

        deinit { halt() }

        func report(_ share: Double) { progress = max(progress, min(1, share)) }

        /// - Parameter result: What was found, or why nothing was.
        func end(_ result: Result<Change, Error>) {
            if self.result == nil { self.result = result }
        }

        /// Ends it before it is done. A file that waits for it doesn't go out as
        /// if nothing had happened.
        /// - Parameter reason: What the user reads about such a file.
        func stop(because reason: String) {
            end(.failure(VideoExportFailure(reason)))
            halt()
        }
    }

    private struct Entry { weak var work: Work? }
    private var entries: [Entry] = []

    /// - Parameters:
    ///   - isQuestion: What is found changes no edit, and only says whether somebody has to look first.
    ///   - halt: Stops the work, on any thread.
    ///   - concerns: Whether a file made from an edit would miss something.
    ///     Throws when it is clear by now that the work will be of no use for it.
    func begin(status: String, isQuestion: Bool = false, halt: @escaping @Sendable () -> Void,
               concerns: @escaping @MainActor (VideoProject) throws -> Bool) -> Work {
        let work = Work(status: status, isQuestion: isQuestion, halt: halt, concerns: concerns)
        entries = entries.filter { $0.work.map { $0.result == nil } == true } + [Entry(work: work)]
        return work
    }

    fileprivate func missing(in project: VideoProject) throws -> [Work] {
        try entries.compactMap(\.work).filter { try $0.result == nil && $0.concerns(project) }
    }

    /// Whether a file made from `project` now would show what is to be hidden.
    func areMissing(in project: VideoProject) -> Bool { (try? missing(in: project).isEmpty) != true }

    /// The questions nobody can answer yet. A command that opens a panel takes them along: they may be
    /// answered behind it, where nobody sees that, and the file would go out as if all was well.
    var questions: [Work] { entries.compactMap(\.work).filter { $0.isQuestion && $0.result == nil } }

    /// Throws when one of `questions` has been answered since with something the user has to look at
    /// first. For the others the file itself waits.
    static func check(_ questions: [Work], for project: VideoProject, showing shown: ClosedRange<Double>) throws {
        for question in questions { try question.result?.get()(project, shown) }
    }
}

extension VideoProject {
    /// The part of the recording between the trimmed ends.
    var kept: ClosedRange<Double> { trimStart...max(trimStart, trimEnd) }
}

/// Something to be made from the edit as it is when it is asked for, as soon
/// as its covers are finished.
@MainActor
struct VideoAfterCovers<Product> {
    private let project: VideoProject
    private let shown: ClosedRange<Double>
    private let works: [VideoUnfinishedCovers.Work]
    private let build: @MainActor (VideoProject) throws -> Product
    /// There from the start when nothing has to be waited for.
    let ready: Product?

    /// - Parameters:
    ///   - hasPicture: Covers hide nothing that can only be heard.
    ///   - shown: The part of the recording it is made from; nil for what the edit keeps.
    ///   - build: Can be called long after this. Whatever else it takes from the
    ///     editor must have been read before.
    init(_ document: VideoEditorDocument, hasPicture: Bool = true, showing shown: ClosedRange<Double>? = nil,
         build: @escaping @MainActor (VideoProject) throws -> Product) throws {
        guard let project = document.project.copy() else { throw VideoEditorExporter.ExportError.invalidSetup }
        self.project = project
        self.shown = shown ?? project.kept
        self.build = build
        works = hasPicture ? try document.unfinishedCovers.missing(in: project) : []
        ready = works.isEmpty ? try build(project) : nil
    }

    /// What it waits for, in words for the user; nil when that is nothing.
    var status: String? { works.first?.status }

    /// For whoever can't wait.
    func now() throws -> Product {
        guard let ready else { throw VideoEditorExporter.ExportError.invalidSetup }
        return ready
    }

    func make(progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> Product {
        if let ready { return ready }
        for (index, work) in works.enumerated() {
            while work.result == nil {
                progress(min(0.99, (Double(index) + work.progress) / Double(works.count)))
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try Task.checkCancellation()
            try work.result?.get()(project, shown)
        }
        return try build(project)
    }
}
