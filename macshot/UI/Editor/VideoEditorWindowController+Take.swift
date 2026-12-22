import AppKit

/// An editor whose video is a take of the recording library.
extension VideoEditorWindowController {

    /// What files made from this video are called until the user says
    /// otherwise, without an extension: the name the user gave the take, else
    /// the name of the video.
    var suggestedName: String {
        RecordingSessionStore.suggestedFileName(forMovie: editorDocument.source.originalURL)
    }

    /// The take in `folder` has another name: the editor it is open in shows it.
    static func takeWasRenamed(in folder: URL) {
        for editor in editors(ofTakeIn: folder) {
            // An editor that is still preparing reads the name when it shows.
            guard let window = editor.window, let source = editor.editorDocument?.source else { continue }
            window.title = RecordingSessionStore.displayName(forMovie: source.originalURL)
            editor.topBar.titleLabel.stringValue = window.title
        }
    }
}
