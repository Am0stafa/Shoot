import AppKit
import UniformTypeIdentifiers

/// Lets one import run at a time and starts the next when it is done, so
/// nothing that was picked or dropped meanwhile gets lost.
@MainActor
final class VideoImportQueue {
    /// A file is being copied into the project and read.
    var isBusy = false { didSet { runNext() } }
    private var waiting: [() -> Void] = []

    /// Runs `work` once everything asked for before it is done. Work that
    /// starts an import sets `isBusy` before it returns.
    /// - Parameter first: Before what waits already, for a step that belongs
    ///   to the import running now.
    func add(first: Bool = false, _ work: @escaping () -> Void) {
        waiting.insert(work, at: first ? 0 : waiting.count)
        runNext()
    }

    /// Never at once: whoever ended an import still has to use what it brought.
    private func runNext() {
        guard !isBusy, !waiting.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isBusy, !self.waiting.isEmpty else { return }
            self.waiting.removeFirst()()
            self.runNext()
        }
    }
}

/// Bringing files into a project: overlays, inserted clips and pictures,
/// music. The project owns a copy, so moving or deleting the original never
/// breaks the edit.
extension VideoEditorWindowController {

    struct ImportedMedia {
        /// Name inside the project folder.
        let fileName: String
        /// Name of the file the user picked.
        let displayName: String
        let info: VideoMediaInfo
    }

    static let movieContentTypes: [UTType] = [.movie, .mpeg4Movie, .quickTimeMovie]
    /// AVIF is one of the formats macshot itself saves.
    static let pictureContentTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .webP] + [UTType("public.avif")].compactMap { $0 }
    static let soundContentTypes: [UTType] = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]

    /// Whether the project has a folder of its own; says so when it doesn't.
    func canImportMedia() -> Bool {
        if editorDocument.projectDirectory != nil { return true }
        showStatus(L("This project doesn't have a folder to import files into."), isError: true)
        return false
    }

    /// Lets the user pick one file of the given types.
    func pickMedia(_ types: [UTType], then use: @escaping (URL) -> Void) {
        guard canImportMedia(), let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            use(url)
        }
    }

    /// Lets the user pick any number of files of the given types.
    func pickFiles(_ types: [UTType], then use: @escaping ([URL]) -> Void) {
        guard canImportMedia(), let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            use(panel.urls)
        }
    }

    /// Imports files one after another and hands over all that could be read,
    /// in the same order. Those that couldn't are named once at the end:
    /// the next file's status would replace each message at once.
    func importFiles(_ urls: [URL], prefix: String, fallbackExtension: String, status: String,
                     refusal: @escaping @MainActor (VideoMediaInfo) -> String? = { _ in nil },
                     finish: @escaping ([ImportedMedia]) -> Void) {
        guard !urls.isEmpty else { return }
        var imported: [Int: ImportedMedia] = [:]
        for (index, url) in urls.enumerated() {
            let status = urls.count == 1 ? status : String(format: L("Importing %d of %d..."), index + 1, urls.count)
            imports.add { [weak self] in
                self?.importMedia(from: url, prefix: prefix, fallbackExtension: fallbackExtension, status: status,
                                  refusal: refusal) { imported[index] = $0 }
            }
        }
        imports.add { [weak self] in
            self?.editorDocument.meanwhile { finish(urls.indices.compactMap { imported[$0] }) }
            let failed = urls.indices.filter { imported[$0] == nil }.map { urls[$0].lastPathComponent }
            guard urls.count > 1, !failed.isEmpty else { return }
            self?.showStatus(String(format: L("Couldn't add %@"), failed.joined(separator: ", ")), isError: true)
        }
    }

    /// Copies `url` into the project folder and reads what it is, both off
    /// the main thread: a ProRes clip can be very large. The status line says
    /// so for as long as it takes, and reports a failure or why `refusal`
    /// turned the file down; then no copy stays behind, and `finish` isn't
    /// called. One import runs at a time; another one waits for it.
    func importMedia(from url: URL, prefix: String, fallbackExtension: String, status: String,
                     refusal: @escaping @MainActor (VideoMediaInfo) -> String? = { _ in nil },
                     finish: @escaping (ImportedMedia) -> Void) {
        guard canImportMedia(),
              let destination = editorDocument.mediaImportDestination(prefix: prefix, extension: url.pathExtension,
                                                                      fallback: fallbackExtension) else { return }
        guard !imports.isBusy else {
            return imports.add { [weak self] in
                self?.importMedia(from: url, prefix: prefix, fallbackExtension: fallbackExtension, status: status,
                                  refusal: refusal, finish: finish)
            }
        }
        imports.isBusy = true
        let displayName = url.lastPathComponent
        showStatus(status, persist: true)
        var info: VideoMediaInfo?
        MediaExportCoordinator.shared.start(title: displayName, status: status, operation: { cancellation, _ in
            try Task.checkCancellation()
            try await MediaExportIO.perform {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url, to: destination)
            }
            try cancellation.check()
            info = try await VideoMediaInfo.read(destination)
        }, completion: { [weak self] result in
            if case .success = result, let info, let self {
                self.imports.isBusy = false
                let reason = refusal(info)
                self.showStatus(reason ?? "", isError: reason != nil)
                guard reason == nil else { try? FileManager.default.removeItem(at: destination); return }
                self.editorDocument.meanwhile {
                    finish(ImportedMedia(fileName: destination.lastPathComponent, displayName: displayName, info: info))
                }
                return
            }
            try? FileManager.default.removeItem(at: destination)
            guard let self else { return }
            self.imports.isBusy = false
            switch result {
            case .failure(let error) where error is CancellationError: self.showStatus("")
            case .failure(let error as CocoaError) where error.code == .fileReadCorruptFile:
                self.showStatus(L("That file couldn't be read as a video, picture or sound."), isError: true)
            default: self.showStatus(L("Couldn't copy that file into the project."), isError: true)
            }
        })
    }

    /// Selects what an import brought, unless the user is in the middle of
    /// something: it is on the timeline then.
    func selectImported(_ selection: VideoSelection) {
        if !inspector.isInUse { editorDocument.select(selection) }
    }

    /// Deletes the copies of files that the edit of a closed editor doesn't use, if
    /// the edit was saved while it was open. They stay while anything may still read
    /// one, such as an export, or another movie of the take is open, and go another time.
    static func removeUnusedImports(of document: VideoEditorDocument) {
        guard document.wasSaved, let folder = document.projectDirectory, !MediaExportCoordinator.shared.hasActiveJobs,
              editors(ofTakeIn: folder).isEmpty else { return }
        VideoProjectFolder.removeUnusedCopies(in: folder)
    }

    /// Turns down a file without a picture.
    static func pictureRefusal(_ info: VideoMediaInfo) -> String? {
        info.kind == .audio ? L("That file has no picture. Add it as a sound instead.") : nil
    }
}
