import Cocoa

/// What a `.macshot` project keeps under its redactions. A project holds the
/// original image and every annotation as an object on top of it, so whoever
/// gets the file can take a redaction off again.
@MainActor
enum ProjectRedactions {

    enum Choice {
        case flatten, keepEditable
    }

    /// Nil when the user cancels the save.
    static func ask(in window: NSWindow?, completion: @escaping (Choice?) -> Void) {
        let alert = NSAlert()
        alert.messageText = L("This project keeps the original pixels under redactions.")
        alert.informativeText = L("Anyone who opens the file can move or delete a redaction and see what is under it. Flattened redactions become part of the image and stay.")
        alert.addButton(withTitle: L("Flatten Redactions"))
        alert.addButton(withTitle: L("Keep Editable"))
        alert.addButton(withTitle: L("Cancel"))
        let answer: (NSApplication.ModalResponse) -> Void = { response in
            switch response {
            case .alertFirstButtonReturn: completion(.flatten)
            case .alertSecondButtonReturn: completion(.keepEditable)
            default: completion(nil)
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: answer)
        } else {
            answer(alert.runModal())
        }
    }

    /// The image with everything on it that hides something, and the annotations
    /// that can stay objects. Together they look as before, except that a loupe now
    /// magnifies everything that was drawn into the image. Nil when it can't be drawn.
    static func flatten(_ annotations: [Annotation], into image: NSImage) -> (image: NSImage, annotations: [Annotation])? {
        annotations.sealCensors(from: image, bounds: NSRect(origin: .zero, size: image.size))
        // Nothing but translated text lies under the censors.
        guard var flat = AnnotationCompositor.render(annotations.underDim, over: image) else { return nil }
        var rest = annotations.overDim
        // A filled shape also hides what was drawn before it: a label would be
        // in the file for anyone to read.
        if var last = rest.lastIndex(where: \.isRedaction) {
            // The highlights share one dim, which lies under all of these.
            if let highlight = rest.lastIndex(where: { $0.tool == .highlight }) { last = max(last, highlight) }
            // A loupe among them is drawn for good, so it must not show what they cover.
            guard let covered = AnnotationCompositor.render(rest.filter(\.isRedaction), over: flat),
                  let drawn = AnnotationCompositor.render(magnifying(covered, rest[...last]), over: flat) else { return nil }
            flat = drawn
            rest.removeSubrange(...last)
        }
        return (flat, magnifying(flat, rest[...]))
    }

    /// Loupes keep a copy of the pixels they were made from, so they are made again from `image`.
    private static func magnifying(_ image: NSImage, _ annotations: ArraySlice<Annotation>) -> [Annotation] {
        annotations.map { $0.tool == .loupe ? AnnotationCompositor.remade([$0], from: image)[0] : $0 }
    }
}
