import Cocoa

/// Pixels the Move Area tool has moved, and what fills the place they left. Both are
/// pictures of their own: the image stays as it is, so moving them again and undoing
/// it cost nothing.
///
/// Areas are drawn before every censor, as a part of the picture, and what a redaction
/// hides never moves out from under it: pixels are taken as they look, with the covers
/// on them, and the original stays under the hole.
extension Annotation {

    /// Whether this is an area that was cut out. Until it moves for the first time it is
    /// only a frame around pixels in their own place, and changes nothing.
    var isMovedArea: Bool { tool == .moveArea && stampImage != nil }
    var isUncutArea: Bool { tool == .moveArea && stampImage == nil }

    /// Where the pixels were cut from. A copy of an area leaves no hole.
    var hole: NSRect? { isMovedArea ? moveSourceRect : nil }

    /// Whether the original under the hole can be seen nowhere else: a redaction covered
    /// it when it was taken, or some of the pixels are past the edge of the picture.
    var hidesOriginal: Bool {
        guard let hole else { return false }
        let box = boundingRect
        return isCutFromRedaction || box.width < hole.width - 1e-3 || box.height < hole.height - 1e-3
    }

    /// Where the pixels are drawn: `boundingRect`, but for a part of a pixel. Each one
    /// lands on one of the image's, so moved text stays as sharp as it was.
    var movedPixelsRect: NSRect {
        let box = boundingRect
        guard let pixel = movedPixelSize else { return box }
        let origin = moveSourceRect?.origin ?? .zero
        return NSRect(x: origin.x + ((box.minX - origin.x) / pixel.width).rounded() * pixel.width,
                      y: origin.y + ((box.minY - origin.y) / pixel.height).rounded() * pixel.height,
                      width: box.width, height: box.height)
    }

    /// One pixel of a moved area in points. The bitmap knows: once a 1x picture was drawn
    /// on a Retina display, its representation counts twice as many.
    var movedPixelSize: NSSize? {
        let box = boundingRect
        guard isMovedArea, box.width > 0, box.height > 0, let pixels = stampImage?.backingCGImage else { return nil }
        return NSSize(width: box.width / CGFloat(pixels.width), height: box.height / CGFloat(pixels.height))
    }

    /// Everything on the canvas a moved area changes.
    func changesPixels(in rect: NSRect) -> Bool {
        isMovedArea && (movedPixelsRect.intersects(rect) || hole?.intersects(rect) == true)
    }

    // MARK: - Cutting

    /// Cuts the framed pixels out of `image`, which fills `bounds`, as they look under
    /// `others`. Only those inside `limit` can move. Without any, or if they can't be
    /// drawn, this stays a frame.
    @MainActor
    func cut(from image: NSImage?, in bounds: NSRect, limit: NSRect, under others: [Annotation]) {
        // A rounding error must not take a pixel from outside.
        let area = boundingRect.intersection(limit).insetBy(dx: 1e-6, dy: 1e-6)
        guard isUncutArea, !area.isEmpty, let pixels = image?.backingCGImage,
              let part = AutoRedactor.Region(image: pixels, rect: bounds).cropped(to: area) else { return }
        let covers = others.filter {
            $0.tool == .translateOverlay || $0.changesPixels(in: part.rect)
                || $0.isRedaction && $0.hiddenArea.intersects(part.rect)
        }
        guard let moved = TransparentCover.clearing({
            AnnotationCompositor.paint(covers, over: part.image, in: part.rect)
        }) else { return }
        stampImage = moved
        startPoint = part.rect.origin
        endPoint = NSPoint(x: part.rect.maxX, y: part.rect.maxY)
        moveSourceRect = part.rect
        isCutFromRedaction = covers.contains(where: \.isRedaction)
    }

    /// Before moved pixels move again: what has been hiding some of them since, one of
    /// `covers`, is drawn into them. If that fails they are gone rather than shown.
    @MainActor
    func keepCovered(by covers: [Annotation]) {
        let place = movedPixelsRect
        let covers = covers.filter { $0.hiddenArea.intersects(place) }
        guard isMovedArea, !covers.isEmpty else { return }
        stampImage = stampImage?.backingCGImage.flatMap { pixels in
            TransparentCover.clearing { AnnotationCompositor.paint(covers.map { $0.holeCover ?? $0 }, over: pixels, in: place) }
        } ?? NSImage(size: place.size)
        if covers.contains(where: \.isRedaction) { isCutFromRedaction = true }
    }

    /// After a drag that ended where it began: nothing was cut and nothing covered it, so
    /// this is again what `snapshot` was before the drag.
    func putBackIfUnmoved(since snapshot: Annotation) {
        guard isMovedArea else { return }
        let before = snapshot.isUncutArea ? moveSourceRect : snapshot.movedPixelsRect
        if before?.isClose(to: movedPixelsRect) == true { copyProperties(from: snapshot) }
    }

    // MARK: - Following the picture

    /// Mirrors a moved area with the picture in `canvas`: `startPoint` and `endPoint` were
    /// mirrored already, and the hole is filled again with the other covers.
    func mirrorMovedPixels(horizontally: Bool, in canvas: NSRect) {
        if let source = moveSourceRect {
            moveSourceRect = NSRect(x: horizontally ? canvas.minX + canvas.maxX - source.maxX : source.minX,
                                    y: horizontally ? source.minY : canvas.minY + canvas.maxY - source.maxY,
                                    width: source.width, height: source.height)
        }
        guard isMovedArea, let picture = stampImage, let pixels = picture.backingCGImage else { return }
        stampImage = Self.redrawn(pixels, size: picture.size) { context in
            context.translateBy(x: horizontally ? CGFloat(pixels.width) : 0, y: horizontally ? 0 : CGFloat(pixels.height))
            context.scaleBy(x: horizontally ? -1 : 1, y: horizontally ? 1 : -1)
        }
    }

    /// Leaves out what is past the edge of the picture, which fills `bounds`: pixels that
    /// can be seen nowhere, and a hole that is somewhere else. Nothing that keeps the
    /// picture may keep those.
    func trimMovedArea(to bounds: NSRect) {
        guard isMovedArea, bounds.width > 0, bounds.height > 0 else { return }
        // A rounding error must not keep a pixel from outside.
        let picture = bounds.insetBy(dx: 1e-6, dy: 1e-6)
        let place = movedPixelsRect
        if let hole, !hole.intersects(bounds.insetBy(dx: 1e-3, dy: 1e-3)) {
            moveSourceRect = nil
            isCutFromRedaction = false
            bakedBlurNSImage = nil
            coverSurroundings = CensorFill.Surroundings()
        }
        guard !bounds.insetBy(dx: -1e-3, dy: -1e-3).contains(place),
              let pixel = movedPixelSize, let pixels = stampImage?.backingCGImage else { return }
        let all = AutoRedactor.Region(image: pixels, rect: place)
        // When none is left an empty one stands for them: the hole is still there.
        let isGone = !place.intersects(bounds.insetBy(dx: 1e-3, dy: 1e-3))
        let one = NSRect(x: place.minX + pixel.width / 4, y: place.minY + pixel.height / 4,
                         width: pixel.width / 2, height: pixel.height / 2)
        guard let kept = all.cropped(to: isGone ? one : picture) else {
            stampImage = NSImage(size: place.size)
            return
        }
        stampImage = Self.redrawn(kept.image, size: kept.rect.size) { if isGone { $0.clip(to: .zero) } }
        startPoint = kept.rect.origin
        endPoint = NSPoint(x: kept.rect.maxX, y: kept.rect.maxY)
    }

    /// `pixels` in a bitmap of their own, drawn one to one once `prepare` has changed the
    /// context. If that fails they are gone rather than left as they were.
    private static func redrawn(_ pixels: CGImage, size: NSSize, _ prepare: (CGContext) -> Void) -> NSImage {
        guard let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: pixels.rgbaContextColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return NSImage(size: size) }
        context.interpolationQuality = .none
        prepare(context)
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        return context.makeImage().map { NSImage(cgImage: $0, size: size) } ?? NSImage(size: size)
    }

    // MARK: - The hole

    /// An ordinary Erase censor in place of the hole.
    var holeCover: Annotation? {
        guard let hole else { return nil }
        let cover = Annotation(tool: .pixelate, startPoint: hole.origin, endPoint: NSPoint(x: hole.maxX, y: hole.maxY),
                               color: .gray, strokeWidth: 0)
        cover.censorMode = bakedBlurNSImage == nil ? .solid : .erase
        cover.bakedBlurNSImage = bakedBlurNSImage
        return cover
    }

    /// Fills the hole with the colors around it, like an Erase censor: `image` fills `bounds`.
    func fillHole(from image: NSImage?, in bounds: NSRect, _ surroundings: CensorFill.Surroundings) {
        guard let hole else { return }
        let fill = image?.backingCGImage.flatMap {
            CensorFill.erase(hole, of: $0, in: bounds, surroundings: surroundings)
        }
        bakedBlurNSImage = fill.map { NSImage(cgImage: $0, size: hole.size) }
            ?? NSImage(size: hole.size, flipped: false) { rect in
                NSColor.gray.setFill()
                rect.fill()
                return true
            }
        coverSurroundings = surroundings
    }

    // MARK: - Drawing

    func drawMoveArea(in context: NSGraphicsContext) {
        guard let pixels = stampImage else { return drawMoveAreaFrame() }
        let place = movedPixelsRect
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        // Shown pixel for pixel they are copied, at any other size smoothed like the image.
        let shown = context.cgContext.convertToDeviceSpace(place)
        let size = movedPixelSize.map { NSSize(width: place.width / $0.width, height: place.height / $0.height) }
        let isExact = size.map { abs(abs(shown.width) - $0.width) < 0.01 && abs(abs(shown.height) - $0.height) < 0.01 }
        context.imageInterpolation = isExact == true ? .none : .high

        // In its own place again it looks as if nothing had happened, also where the
        // image is see-through.
        if let hole, !isRedaction, hole.isClose(to: place) {
            pixels.draw(in: place, from: .zero, operation: .copy, fraction: 1)
            return
        }
        if let hole {
            context.saveGraphicsState()
            context.cgContext.setShouldAntialias(false)
            // The whole of every pixel it touches: what is left of one could be hidden.
            let fill = context.cgContext.wholePixels(touchedBy: hole)
            if let baked = bakedBlurNSImage {
                baked.draw(in: fill, from: .zero, operation: .copy, fraction: 1)
            } else {
                NSColor.gray.setFill()
                fill.fill()
            }
            context.restoreGraphicsState()
        }
        pixels.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1)
    }

    /// The frame while it is drawn. Selected, it has the selection's own.
    private func drawMoveAreaFrame() {
        let rect = boundingRect
        guard rect.width > 0, rect.height > 0 else { return }
        for (color, phase) in [(NSColor.black.withAlphaComponent(0.6), 0), (NSColor.white, 4)] as [(NSColor, CGFloat)] {
            let border = NSBezierPath(rect: rect)
            border.lineWidth = 1.5
            border.setLineDash([4, 4], count: 2, phase: phase)
            color.setStroke()
            border.stroke()
        }
    }
}

private extension CGRect {
    /// Equal but for rounding errors.
    func isClose(to other: CGRect) -> Bool {
        abs(minX - other.minX) < 1e-3 && abs(minY - other.minY) < 1e-3
            && abs(maxX - other.maxX) < 1e-3 && abs(maxY - other.maxY) < 1e-3
    }
}

extension CensorFill {

    /// A moved area near a cover: the pixels that came, and the hole they left. A cover
    /// is made from what the picture looks like with it, so it depends on both.
    nonisolated struct Moved: Equatable {
        let place: CGRect
        let pixels: NSImage
        let hole: CGRect?
        let fill: NSImage?

        static func == (one: Moved, other: Moved) -> Bool {
            one.place == other.place && one.pixels === other.pixels && one.hole == other.hole && one.fill === other.fill
        }
    }
}

extension Array where Element == Annotation {

    /// The moved areas among these that change the picture in `rect`, as a cover's key.
    func movedPixels(near rect: NSRect) -> [CensorFill.Moved] {
        compactMap { area in
            guard area.changesPixels(in: rect), let pixels = area.stampImage else { return nil }
            let hole = area.hole.flatMap { $0.intersects(rect) ? $0 : nil }
            return CensorFill.Moved(place: area.movedPixelsRect, pixels: pixels, hole: hole,
                                    fill: hole == nil ? nil : area.bakedBlurNSImage)
        }
    }
}
