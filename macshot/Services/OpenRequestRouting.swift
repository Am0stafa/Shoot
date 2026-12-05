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

    /// Every extension of the types Info.plist claims (InfoPlistTests checks):
    /// Finder offers macshot for a .jpe or .qt file as readily as for a .jpg
    /// or .mov, and an extension missing here made such a file do nothing.
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "jpe", "tiff", "tif", "bmp", "dib", "gif",
                                                "heic", "heif", "hif", "webp", "icns"]
    static let videoExtensions: Set<String> = ["mp4", "mpg4", "mov", "qt", "m4v"]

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

/// What macshot does with a URL it is asked to open: a file from Finder's Open
/// With, the Dock or `open -a`, or a macshot:// link. Every URL is routed here
/// first, so no path can act on a link without passing the switch.
enum OpenRoute: Equatable {
    /// A macshot:// link while links are off.
    case ignoredLink
    /// A macshot:// action such as `capture` or `history`, by its name.
    case linkAction(String)
    /// A file to open in the editor for its kind: from Finder, or named by
    /// `macshot://open?file=`.
    case file(OpenedFileKind, URL)
    /// Nothing to do: a file type macshot doesn't open, or a link without an
    /// action or a file.
    case unsupported

    static let linkScheme = "macshot"

    init(url: URL, linksEnabled: Bool = URLSchemeAccess.isEnabled) {
        // URL schemes are case-insensitive, so MACSHOT:// is a link too and
        // meets the same switch.
        guard url.scheme?.lowercased() == Self.linkScheme else {
            if let kind = OpenedFileKind(fileURL: url) {
                self = .file(kind, url)
            } else {
                self = .unsupported
            }
            return
        }
        guard linksEnabled else {
            self = .ignoredLink
            return
        }
        guard let action = url.host, !action.isEmpty else {
            self = .unsupported
            return
        }
        guard action == "open" else {
            self = .linkAction(action)
            return
        }
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "file" })?.value, !path.isEmpty else {
            self = .unsupported
            return
        }
        let fileURL = URL(fileURLWithPath: path)
        self = .file(OpenedFileKind(linkedFileURL: fileURL), fileURL)
    }
}
