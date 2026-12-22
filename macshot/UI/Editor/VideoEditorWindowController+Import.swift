import AppKit
import UniformTypeIdentifiers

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
    static let pictureContentTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .webP]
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

    /// Copies `url` into the project folder and reads what it is, both off
    /// the main thread: a ProRes clip can be very large. The status line says
    /// so for as long as it takes, and reports a failure or why `refusal`
    /// turned the file down; then no copy stays behind, and `finish` isn't
    /// called. One import runs at a time.
    func importMedia(from url: URL, prefix: String, fallbackExtension: String, status: String,
                     refusal: @escaping (VideoMediaInfo) -> String? = { _ in nil },
                     finish: @escaping (ImportedMedia) -> Void) {
        guard !isImportingMedia, canImportMedia(),
              let destination = editorDocument.mediaImportDestination(prefix: prefix, extension: url.pathExtension,
                                                                      fallback: fallbackExtension) else { return }
        isImportingMedia = true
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
                self.isImportingMedia = false
                let reason = refusal(info)
                self.showStatus(reason ?? "", isError: reason != nil)
                if reason == nil { finish(ImportedMedia(fileName: destination.lastPathComponent, displayName: displayName, info: info)) }
                else { try? FileManager.default.removeItem(at: destination) }
                return
            }
            try? FileManager.default.removeItem(at: destination)
            guard let self else { return }
            self.isImportingMedia = false
            switch result {
            case .failure(let error) where error is CancellationError: self.showStatus("")
            case .failure(let error as CocoaError) where error.code == .fileReadCorruptFile:
                self.showStatus(L("That file couldn't be read as a video, picture or sound."), isError: true)
            default: self.showStatus(L("Couldn't copy that file into the project."), isError: true)
            }
        })
    }

    /// Turns down a file without a picture.
    static func pictureRefusal(_ info: VideoMediaInfo) -> String? {
        info.kind == .audio ? L("That file has no picture. Add it as a sound instead.") : nil
    }
}
