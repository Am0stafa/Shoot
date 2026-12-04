import Foundation

/// macshot:// links let Raycast, Alfred, Shortcuts and scripts drive macshot.
/// Any app can open them, and so can any web page after one browser prompt,
/// and `capture-fullscreen` copies the whole screen without any interaction.
/// So they do nothing until the user turns them on in Settings › General.
enum URLSchemeAccess {
    static let enabledKey = "urlSchemeEnabled"

    /// Off when the setting was never stored.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? false
    }
}

/// The editor a file handed to macshot opens in.
enum OpenedFileKind: Equatable {
    case project, image, video

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "tiff", "tif", "bmp", "gif", "heic", "heif", "webp", "icns"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    /// A file from Finder's Open With, the Dock icon or `open -a`; nil for one
    /// macshot doesn't open. A GIF opens in the image editor, as it always
    /// has: "Open Video..." is the way to trim one.
    init?(fileURL: URL) {
        let fileExtension = fileURL.pathExtension.lowercased()
        if fileExtension == MacshotProjectFile.fileExtension {
            self = .project
        } else if Self.imageExtensions.contains(fileExtension) {
            self = .image
        } else if Self.videoExtensions.contains(fileExtension) {
            self = .video
        } else {
            return nil
        }
    }

    /// A file named by `macshot://open?file=`. Projects and videos open in
    /// their own editors; anything else is tried as an image, as before.
    init(linkedFileURL: URL) {
        self = OpenedFileKind(fileURL: linkedFileURL) ?? .image
    }
}
