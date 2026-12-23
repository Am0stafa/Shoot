import Cocoa

// Resizing the picture in the editor: it gets another number of pixels, and everything
// drawn on it goes along.

extension Annotation {

    /// Whether `draw` draws it in its original size and enlarges or shrinks it as a whole,
    /// with its outline and whatever else has a size of its own. Covers and measure lines
    /// scale those themselves: a cover fills whole pixels, a measure line shows its real length.
    var isDrawnResized: Bool {
        guard drawScale != 1 else { return false }
        switch tool {
        case .pixelate, .blur, .loupe, .measure, .stamp, .moveArea: return false
        default: return true
        }
    }

    /// Follows a picture that becomes `x` times as wide and `y` times as high. Its pixels
    /// stay `pixel` large, in points. The two differ only because the sides are rounded to
    /// whole pixels, so what has no direction, a stroke or a font, takes the middle.
    @MainActor
    func resize(x: CGFloat, y: CGFloat, pixel: NSSize) {
        if isMovedArea { return resizeMovedPixels(x: x, y: y, pixel: pixel) }
        scaleGeometry(x: x, y: y)
        let factor = (x * y).squareRoot()
        // As far as an annotation can be saved.
        drawScale = min(1000, max(0.001, drawScale * factor))
        strokeWidth = min(1024, strokeWidth)
        rectCornerRadius = min(1024, rectCornerRadius)
        fontSize = min(4096, max(1, fontSize))
        attributedText = attributedText.map { Self.scaled($0, by: factor) }
        measureCalibration?.pointsPerUnit *= Double(factor)
        outlineGlowImage = nil
    }

    private func scaleGeometry(x: CGFloat, y: CGFloat) {
        func scaled(_ point: NSPoint) -> NSPoint { NSPoint(x: point.x * x, y: point.y * y) }
        func scaled(_ rect: NSRect) -> NSRect {
            NSRect(x: rect.minX * x, y: rect.minY * y, width: rect.width * x, height: rect.height * y)
        }
        startPoint = scaled(startPoint)
        endPoint = scaled(endPoint)
        points = points?.map(scaled)
        anchorPoints = anchorPoints?.map(scaled)
        controlPoint = controlPoint.map(scaled)
        textDrawRect = scaled(textDrawRect)
        loupeSourceRect = loupeSourceRect.map(scaled)
        moveSourceRect = moveSourceRect.map(scaled)
        let factor = (x * y).squareRoot()
        strokeWidth *= factor
        rectCornerRadius *= factor
        fontSize *= factor
    }

    /// Moved pixels lie on whole pixels of the picture. Resized they do so again.
    @MainActor
    private func resizeMovedPixels(x: CGFloat, y: CGFloat, pixel: NSSize) {
        func scaled(_ rect: NSRect) -> NSRect {
            NSRect(x: (rect.minX / pixel.width * x).rounded() * pixel.width,
                   y: (rect.minY / pixel.height * y).rounded() * pixel.height,
                   width: max(1, (rect.width / pixel.width * x).rounded()) * pixel.width,
                   height: max(1, (rect.height / pixel.height * y).rounded()) * pixel.height)
        }
        let hidOriginal = hidesOriginal
        let place = scaled(movedPixelsRect)
        let pixels = stampImage?.backingCGImage.flatMap {
            PictureResampler.resample($0, to: PictureSize(width: Int((place.width / pixel.width).rounded()),
                                                          height: Int((place.height / pixel.height).rounded())))?.makeImage()
        }
        // If that fails they are gone rather than left in their old size.
        stampImage = pixels.map { NSImage(cgImage: $0, size: place.size) } ?? NSImage(size: place.size)
        startPoint = place.origin
        endPoint = NSPoint(x: place.maxX, y: place.maxY)
        moveSourceRect = moveSourceRect.map(scaled)
        // Rounded, an area that lost some of its pixels can be as large as its hole again.
        if hidOriginal { isCutFromRedaction = true }
        outlineGlowImage = nil
    }

    /// This in the size it was drawn in, before the picture was resized.
    func inOriginalSize() -> Annotation {
        let original = clone()
        original.scaleGeometry(x: 1 / drawScale, y: 1 / drawScale)
        original.drawScale = 1
        return original
    }

}

extension OverlayView {

    /// The picture's size in pixels.
    var pictureSize: PictureSize? {
        screenshotImage?.backingCGImage.map { PictureSize(width: $0.width, height: $0.height) }
    }

    /// Gives the picture another size, in one undo step. A pixel stays as large as it is, in
    /// points, so the resolution of a saved file stays too. Editor only, like turning the
    /// picture. False if there isn't enough memory for it.
    @discardableResult
    func resizePicture(to size: PictureSize) -> Bool {
        guard isEditorMode else { return false }
        commitTextFieldIfNeeded()
        commitOptionChange()
        guard let original = screenshotImage, let pixels = original.backingCGImage, let old = pictureSize,
              old != size else { return false }
        sealCensors()
        let pixel = NSSize(width: original.size.width / CGFloat(old.width),
                           height: original.size.height / CGFloat(old.height))
        let x = CGFloat(size.width) / CGFloat(old.width), y = CGFloat(size.height) / CGFloat(old.height)
        let canvas = NSRect(x: 0, y: 0, width: CGFloat(size.width) * pixel.width,
                            height: CGFloat(size.height) * pixel.height)
        // Mixed with nothing, the pixels beside a see-through area would become see-through too.
        // Erase stands in for it.
        let opaque = annotations.map { annotation in
            guard annotation.isTransparentCover else { return annotation }
            let cover = annotation.clone()
            cover.censorMode = .erase
            cover.bakedBlurNSImage = nil
            return cover
        }
        opaque.sealCensors(from: original, bounds: selectionRect)
        let covers = opaque.filter { $0.isRedaction || $0.hole != nil }.map { cover in
            let resized = cover.clone()
            resized.resize(x: x, y: y, pixel: pixel)
            return (before: cover.holeCover ?? cover, after: resized.holeCover ?? resized)
        }
        guard let picture = Self.resized(pixels, in: selectionRect, to: size, in: canvas,
                                         under: covers.map(\.before), and: covers.map(\.after)) else {
            showOverlayError(L("There isn't enough memory for an image of this size."))
            return false
        }

        undoStack.append(.imageTransform(previousImage: original.copy() as! NSImage, previousSnappedWindowImage: nil,
                                         annotationSnapshots: annotations.map { ($0, $0.clone()) },
                                         previousMeasureCalibration: .some(measureCalibration)))
        redoStack.removeAll()
        for annotation in annotations { annotation.resize(x: x, y: y, pixel: pixel) }
        measureCalibration?.pointsPerUnit *= Double((x * y).squareRoot())
        let oldSize = selectionRect.size
        setPicture(NSImage(cgImage: picture, size: canvas.size))
        rebindEffectSourcesToCanvas()
        remakeCovers()
        layoutEditorDocument(forImageSize: canvas.size)
        keepImageInView(afterChangeFrom: oldSize)
        cachedCompositedImage = nil
        refreshAnnotationOptions()
        needsDisplay = true
        return true
    }

    /// Resampling mixes a pixel with those around it, so what a cover hides would come out
    /// into the open beside it. The picture is resampled with its `covers` on. Only pixels
    /// that `resizedCovers` hide completely are the original's own, for when a cover is
    /// taken away again.
    private static func resized(_ pixels: CGImage, in bounds: NSRect, to size: PictureSize, in canvas: NSRect,
                                under covers: [Annotation], and resizedCovers: [Annotation]) -> CGImage? {
        guard !covers.isEmpty else { return PictureResampler.resample(pixels, to: size)?.makeImage() }
        guard let covered = AnnotationCompositor.paint(covers, over: pixels, in: bounds)?.backingCGImage,
              let result = PictureResampler.resample(covered, to: size),
              let own = PictureResampler.resample(pixels, to: size) else { return nil }
        let whole = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let scaleX = CGFloat(size.width) / canvas.width, scaleY = CGFloat(size.height) / canvas.height
        for cover in resizedCovers {
            let area = cover.hiddenArea
            let part = CGRect(x: area.minX * scaleX, y: area.minY * scaleY, width: area.width * scaleX,
                              height: area.height * scaleY).insetBy(dx: -1, dy: -1).integral.intersection(whole)
            guard !part.isEmpty else { continue }
            guard let mask = PictureResampler.bitmap(PictureSize(width: Int(part.width), height: Int(part.height)),
                                                     like: pixels) else { return nil }
            mask.translateBy(x: -part.minX, y: -part.minY)
            mask.scaleBy(x: scaleX, y: scaleY)
            NSGraphicsContext.saveGraphicsState()
            cover.draw(in: NSGraphicsContext(cgContext: mask, flipped: false))
            NSGraphicsContext.restoreGraphicsState()
            guard copy(own, into: result, at: part, where: mask) else { return nil }
        }
        return result.makeImage()
    }

    /// Copies the pixels at `place` that `mask`, a picture of that place, covers completely.
    private static func copy(_ source: CGContext, into target: CGContext, at place: CGRect, where mask: CGContext) -> Bool {
        guard let from = source.data, let to = target.data, let covered = mask.data else { return false }
        // The first row in memory is the top one.
        let top = target.height - Int(place.maxY), left = Int(place.minX)
        for row in 0..<mask.height {
            let from = (from + (top + row) * source.bytesPerRow).assumingMemoryBound(to: UInt32.self) + left
            let to = (to + (top + row) * target.bytesPerRow).assumingMemoryBound(to: UInt32.self) + left
            let covered = (covered + row * mask.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for column in 0..<mask.width where covered[column * 4 + 3] == 255 { to[column] = from[column] }
        }
        return true
    }
}
