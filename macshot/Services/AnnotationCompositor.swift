import Cocoa

/// The order in which the canvas and every output draw annotations: these two,
/// with the spotlight dim in between.
extension Array where Element == Annotation {
    /// Translated text stands in for the image's own and moved areas are parts of the
    /// image, so the censors go over both. Where one of them makes the picture see-through,
    /// nothing is left for the others to cover.
    var underDim: [Annotation] {
        filter { $0.tool == .translateOverlay || $0.isMovedArea }
            + filter { $0.tool == .pixelate && !$0.isTransparentCover } + filter(\.isTransparentCover)
    }
    var overDim: [Annotation] {
        filter { $0.tool != .translateOverlay && $0.tool != .moveArea && $0.tool != .pixelate }.map(asDrawn)
    }

    /// `annotation` as it looks among these. A loupe magnifies the original
    /// image, so a redaction or a moved area would come undone in its lens. Where one
    /// reaches the spot of a loupe, this is a copy that magnifies the changed pixels.
    func asDrawn(_ annotation: Annotation) -> Annotation {
        // The pixels next to the spot count too: they blend into its edge.
        guard let spot = annotation.loupeSampleRect?.insetBy(dx: -4, dy: -4) else { return annotation }
        let covers = filter { $0.isRedaction && $0.hiddenArea.intersects(spot) || $0.changesPixels(in: spot) }
        return covers.isEmpty ? annotation
            : AnnotationCompositor.loupe(annotation, magnifying: spot, under: covers)
    }

    /// Gives every censor its final cover. What another redaction hides must not
    /// get into it, and nothing from outside `visible`, the part of the canvas that
    /// is in the picture. So it is made again when either has changed nearby. This
    /// takes all annotations of a canvas: a part of them doesn't know what the rest
    /// hides. Returns whether a cover is new.
    ///
    /// Moved areas belong to the picture: covers are made from what it looks like with
    /// them. The holes they left are filled here too, by the same rules.
    @discardableResult
    func sealCensors(from image: NSImage?, bounds: NSRect, visible: NSRect? = nil) -> Bool {
        let covers = filter { $0.isRedaction || $0.hole != nil }
        guard covers.contains(where: { $0.isCensor || $0.hole != nil }) else { return false }
        // Erase and Scramble read three pixels around them, and edges are rounded to
        // whole ones. A pixel can be larger than a point.
        let columns = image?.backingCGImage?.width ?? 0
        let margin = 6 * Swift.max(1, columns > 0 ? bounds.width / CGFloat(columns) : 1)
        var isNew = false
        for group in covers.neighbors(within: margin) {
            // Only the covers along its edge depend on where the picture ends.
            let edge = visible.flatMap { $0.contains(group.reach) ? nil : $0 }
            let areas = filter { $0.changesPixels(in: group.reach) }
            for (index, area) in areas.enumerated() {
                guard let hole = area.hole, hole.intersects(group.reach) else { continue }
                // The ones after it lie on top of it: what they took away isn't there.
                let earlier = Array(areas[..<index]), later = areas[(index + 1)...]
                var surroundings = CensorFill.Surroundings(moved: earlier.movedPixels(near: group.reach))
                surroundings.hidden = group.members.filter { member in
                    !member.annotation.isMovedArea || later.contains { $0 === member.annotation }
                }.map(\.area)
                if let edge, edge.intersects(hole) { surroundings.visible = edge }
                guard surroundings != area.coverSurroundings || area.bakedBlurNSImage == nil else { continue }
                let picture = AnnotationCompositor.part(group.reach, of: image, in: bounds, with: earlier)
                area.fillHole(from: picture?.image, in: picture?.bounds ?? bounds, surroundings)
                isNew = true
            }
            let moved = areas.movedPixels(near: group.reach)
            lazy var picture = AnnotationCompositor.part(group.reach, of: image, in: bounds, with: areas)
            for (censor, area) in group.members where censor.isCensor {
                var surroundings = CensorFill.Surroundings()
                if censor.censorMode != .solid, censor.censorMode != .transparent {
                    // Pixelate and Blur show what they cover anyway, except where
                    // something else hides it completely.
                    let hidesCompletely = censor.hidesCompletely
                    surroundings.hidden = group.members.filter {
                        $0.annotation !== censor && !$0.annotation.isMovedArea
                            && (hidesCompletely || $0.annotation.hidesCompletely)
                    }.map(\.area)
                    // One that isn't in the picture at all looks as before on the canvas.
                    if let edge, edge.intersects(area) { surroundings.visible = edge }
                    surroundings.moved = moved
                }
                if surroundings != censor.coverSurroundings {
                    censor.coverSurroundings = surroundings
                    censor.bakedBlurNSImage = nil
                }
                guard censor.bakedBlurNSImage == nil else { continue }
                isNew = true
                guard !surroundings.moved.isEmpty else {
                    censor.sealCensor(from: image, bounds: bounds)
                    continue
                }
                // Never from the image alone: it has the original under every hole.
                censor.sourceImage = nil
                censor.sealCensor(from: picture?.image, bounds: picture?.bounds ?? bounds)
                censor.sourceImage = image
                censor.sourceImageBounds = bounds
                censor.coverSurroundings = surroundings
            }
        }
        return isNew
    }

    /// `image`, which fills `bounds`, with the moved areas among these where they are now.
    /// Whoever reads the picture reads this one: text is where it was moved to, not where
    /// it was. Nothing moved gives `image` itself, and nil means it can't be drawn.
    @MainActor
    func movedAreas(on image: NSImage, in bounds: NSRect) -> NSImage? {
        let areas = filter(\.isMovedArea)
        guard !areas.isEmpty else { return image }
        return image.backingCGImage.flatMap { AnnotationCompositor.paint(areas, over: $0, in: bounds) }
    }

    /// Redactions and holes with others close by, and those with more in turn: one
    /// with others on every side takes its colors from beyond them.
    private func neighbors(within margin: CGFloat) -> [(reach: NSRect, members: [(annotation: Annotation, area: NSRect)])] {
        var groups: [(reach: NSRect, members: [(annotation: Annotation, area: NSRect)])] = []
        for annotation in self {
            let area = annotation.hiddenArea
            var group = (reach: area.insetBy(dx: -margin, dy: -margin), members: [(annotation: annotation, area: area)])
            while let index = groups.firstIndex(where: { $0.reach.intersects(group.reach) }) {
                let other = groups.remove(at: index)
                group = (group.reach.union(other.reach), other.members + group.members)
            }
            groups.append(group)
        }
        return groups
    }
}

/// Draws annotations onto an image's own pixels, the way the canvas shows
/// them, for outputs the canvas doesn't render itself: a selection stitched
/// from several displays, a project saved with its redactions baked in, and
/// pixels that move.
@MainActor
enum AnnotationCompositor {

    /// `image` with `annotations` drawn on it, at the image's own pixel size.
    /// The annotations are in the image's coordinates: points, from its
    /// bottom-left corner. Censors without a finished cover are finished first.
    static func render(_ annotations: [Annotation], over image: NSImage) -> NSImage? {
        guard !annotations.isEmpty else { return image }
        guard let pixels = image.backingCGImage else { return nil }
        let bounds = NSRect(origin: .zero, size: image.size)
        if annotations.contains(where: { $0.isCensor && $0.bakedBlurNSImage == nil }) {
            guard let picture = annotations.movedAreas(on: image, in: bounds) else { return nil }
            for annotation in annotations { annotation.sealCensor(from: picture, bounds: bounds) }
        }
        return TransparentCover.clearing { paint(annotations, over: pixels, in: bounds) }
    }

    /// `pixels`, which fill `bounds` of the canvas, with `annotations` drawn on them.
    static func paint(_ annotations: [Annotation], over pixels: CGImage, in bounds: NSRect) -> NSImage? {
        guard bounds.width > 0, bounds.height > 0,
              let context = CGContext(data: nil, width: pixels.width, height: pixels.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: pixels.rgbaContextColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // The image's pixels are copied as they are.
        context.interpolationQuality = .none
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        context.scaleBy(x: CGFloat(pixels.width) / bounds.width, y: CGFloat(pixels.height) / bounds.height)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)

        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        draw(annotations, dimBounds: bounds, in: graphics)
        NSGraphicsContext.restoreGraphicsState()

        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage: result, size: bounds.size)
    }

    private static func draw(_ annotations: [Annotation], dimBounds: NSRect, in context: NSGraphicsContext) {
        for annotation in annotations.underDim { annotation.draw(in: context) }
        Annotation.drawHighlightDim(for: annotations, in: dimBounds)
        for annotation in annotations.overDim { annotation.draw(in: context) }
    }

    /// The part of `image` around `rect` with `areas` moved on it. Without any it is the
    /// whole image: there is nothing to draw.
    static func part(_ rect: NSRect, of image: NSImage?, in bounds: NSRect,
                     with areas: [Annotation]) -> (image: NSImage, bounds: NSRect)? {
        guard let image, !areas.isEmpty else { return image.map { ($0, bounds) } }
        guard let pixels = image.backingCGImage,
              let part = AutoRedactor.Region(image: pixels, rect: bounds).cropped(to: rect),
              let picture = paint(areas, over: part.image, in: part.rect) else { return nil }
        return (picture, part.rect)
    }

    /// A copy of `loupe` that shows `spot`, the part of the canvas it magnifies,
    /// with `covers` on it. If that can't be drawn the lens stays empty.
    static func loupe(_ loupe: Annotation, magnifying spot: NSRect, under covers: [Annotation]) -> Annotation {
        let copy = loupe.clone()
        copy.bakedBlurNSImage = nil
        guard let pixels = loupe.sourceImage?.backingCGImage,
              let part = AutoRedactor.Region(image: pixels, rect: loupe.sourceImageBounds).cropped(to: spot),
              let picture = TransparentCover.clearing({ paint(covers, over: part.image, in: part.rect) }) else { return copy }
        copy.sourceImage = picture
        copy.sourceImageBounds = part.rect
        copy.bakeLoupe()
        return copy
    }

    /// Copies whose censors and loupes are made from `image` instead of the
    /// image they were drawn on. A censor's cover is only as large as the
    /// pixels it was made from, so one that reaches over the edge of its
    /// display needs the stitched image to cover the rest.
    static func remade(_ annotations: [Annotation], from image: NSImage) -> [Annotation] {
        let bounds = NSRect(origin: .zero, size: image.size)
        let copies = annotations.map { annotation in
            let copy = annotation.clone()
            if copy.tool == .moveArea { copy.bakedBlurNSImage = nil }  // the hole's, made below
            guard copy.isCensor || copy.tool == .loupe else { return copy }
            copy.sourceImage = image
            copy.sourceImageBounds = bounds
            copy.bakedBlurNSImage = nil
            copy.bakeLoupe()
            return copy
        }
        copies.sealCensors(from: image, bounds: bounds)
        return copies
    }
}
