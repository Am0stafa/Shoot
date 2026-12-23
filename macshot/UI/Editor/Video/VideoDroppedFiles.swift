import AppKit
import UniformTypeIdentifiers

/// Files dragged onto the editor, or picked together, sorted by what they
/// can become. Each kind is in name order, as Finder lists it: files dragged
/// together arrive in no order anyone can see.
struct VideoDroppedFiles: Equatable {
    /// Movies and pictures.
    var media: [URL] = []
    var sounds: [URL] = []

    var isEmpty: Bool { media.isEmpty && sounds.isEmpty }

    init(_ urls: [URL]) {
        for url in Self.inNameOrder(urls) {
            guard let type = UTType(filenameExtension: url.pathExtension) else { continue }
            if type.conforms(to: .movie) || type.conforms(to: .image) { media.append(url) }
            else if type.conforms(to: .audio) { sounds.append(url) }
        }
    }

    init(_ pasteboard: NSPasteboard) {
        self.init(pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
    }

    /// "Clip 2" comes before "Clip 10".
    static func inNameOrder(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
