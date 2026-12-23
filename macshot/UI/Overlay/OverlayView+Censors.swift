import Cocoa

/// Keeps every censor on the canvas opaque.
///
/// Except in Solid mode, a censor is a picture made from the image: from the
/// pixels it covers (Pixelate, Blur) or those around it (Erase, Scramble).
/// Moving, resizing, copying or switching the mode of one needs a new picture,
/// and until there is one it draws only a faint tint so the user can see what
/// they are aiming at.
extension OverlayView {

    /// The image a censor or loupe on this canvas is made from, and moved pixels are cut from.
    var effectSource: NSImage? { captureSourceImage ?? screenshotImage }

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

    /// Makes every cover again from the image as it is now. A crop must not leave
    /// one that shows what it cut away, and one from before a flip or an inversion
    /// doesn't fit the picture any more.
    func remakeCovers() {
        for annotation in annotations where annotation.isCensor || annotation.hole != nil {
            annotation.bakedBlurNSImage = nil
        }
        sealCensors()
    }

    /// Gives every censor, and every hole that moved pixels left, the cover it has among
    /// the others. Every output calls this before it renders, whatever left a censor
    /// unfinished, and so does the canvas, so that it looks the same.
    func sealCensors() {
        guard annotations.contains(where: { $0.isCensor || $0.hole != nil }) else { return }
        // What isn't selected is no part of the picture. The editor's image all is.
        let selected = isEditorMode ? .zero : pixelSnappedSelectionRect
        guard annotations.sealCensors(from: effectSource, bounds: captureDrawRect,
                                      visible: selected.isEmpty ? nil : selected) else { return }
        cachedCompositedImage = nil  // drawn with the covers from before, like the layer it drops too
    }

    /// Where large letters can still be made out under Pixelate, Blur and the like on `picture`,
    /// which an output made of this canvas: parts of its width and height from the bottom left.
    func faintCovers(on picture: NSImage) -> [CGRect] {
        guard picture.size.width > 0, picture.size.height > 0 else { return [] }
        let region = capturedRegionRect
        let origin = beautifyEnabled ? BeautifyRenderer.contentRect(forImageSize: region.size, config: beautifyConfig).origin : .zero
        let toPicture = CGAffineTransform(scaleX: 1 / picture.size.width, y: 1 / picture.size.height)
            .translatedBy(x: origin.x - region.minX, y: origin.y - region.minY)
        return annotations.faintCovers.map { $0.applying(toPicture) }
    }
}
