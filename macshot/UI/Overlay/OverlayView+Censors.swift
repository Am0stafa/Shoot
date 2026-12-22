import Cocoa

/// Keeps every censor on the canvas opaque.
///
/// Except in Solid mode, a censor is a picture made from the pixels it covers.
/// Moving, resizing, copying or switching the mode of one needs a new picture,
/// and until there is one it draws only a faint tint so the user can see what
/// they are aiming at.
extension OverlayView {

    /// The image a censor or loupe on this canvas is made from.
    private var effectSource: NSImage? { captureSourceImage ?? screenshotImage }

    /// Makes a censor's cover, or a loupe's magnified picture, again for the
    /// place, size and mode it has now. Copies, and censors that started out
    /// solid, have no image of their own to work from, so they get the
    /// canvas's.
    func rebakeEffect(of annotation: Annotation) {
        guard annotation.isCensor || annotation.tool == .loupe else { return }
        if let image = effectSource {
            annotation.sourceImage = image
            annotation.sourceImageBounds = captureDrawRect
        }
        annotation.bakedBlurNSImage = nil
        if annotation.tool == .loupe { annotation.bakeLoupe() } else { annotation.bakePixelate() }
    }

    /// Finishes every censor that has no cover yet. Every output calls this
    /// before it renders, whatever left the censor unfinished.
    func sealCensors() {
        for annotation in annotations {
            annotation.sealCensor(from: effectSource, bounds: captureDrawRect)
        }
    }
}
