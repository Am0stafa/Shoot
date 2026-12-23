import AppKit

/// Rasterizes one `VideoAnnotationSegment`'s screenshot-style drawing
/// (pencil, arrows, shapes, text, stamps, censors, …) for the animated video
/// renderer. Each user annotation becomes its own small, tightly-cropped
/// layer so it can pop/slide/draw-on independently and in the drawing's own
/// z-order; `pixelate`/`blur`/`highlight` (whose dimming needs the whole
/// frame — see `Annotation.drawHighlightDim`) are flattened into full-frame
/// "base" images instead, drawn first: censors are there from the drawing's
/// first frame to its last, a spotlight fades in and out.
///
/// Main-actor only: `Annotation.draw(in:)` is AppKit drawing (NSBezierPath,
/// NSGraphicsContext.current, NSImage), same constraint as
/// `VideoTextRasterizer.render`.
@MainActor
enum VideoAnnotationRasterizer {

    /// Snapshot of inputs that affect the rendered pixels. `annotationData`
    /// can carry baked pixelate/stamp/text images, so the cache key hashes
    /// it (count + hash) instead of holding/comparing a copy — like
    /// `VideoTextRasterizer.Spec`, two specs that compare equal are assumed
    /// to produce identical pixels.
    struct Spec: Hashable {
        let dataCount: Int
        let dataHash: Int
        let pixelWidth: Int
        let pixelHeight: Int
        /// What the rest of the video hides, where the drawing's loupes show it.
        let hidden: [HiddenPlace]
    }

    /// A place on the recording where something in the video hides what is there.
    struct HiddenPlace: Hashable {
        /// Normalized, from the top left.
        var rect: CGRect
        /// What is seen there instead. Nil for Pixelate and Blur, which show
        /// something of what they cover.
        var color: NSColor?
    }

    static func spec(for segment: VideoAnnotationSegment, pixelSize: CGSize, hidden: [HiddenPlace] = []) -> Spec {
        Spec(dataCount: segment.annotationData.count, dataHash: segment.annotationData.hashValue,
             pixelWidth: max(1, Int(pixelSize.width.rounded())), pixelHeight: max(1, Int(pixelSize.height.rounded())), hidden: hidden)
    }

    /// One rendered layer: a small cropped image, where it sits in the
    /// segment's content rect, and (for tools that trace on) the reveal
    /// geometry in the image's own pixel space.
    struct Layer {
        let image: CGImage
        /// Content-normalized rect (top-left) this crop covers.
        let contentRect: CGRect
        let reveal: EffectsCompositionInstruction.AnnotationLayerSnapshot.Reveal?
        /// Hides what is under it (`Annotation.isRedaction`).
        let isCover: Bool
    }

    /// A full-frame part of the drawing, under all of its `layers`.
    struct Base {
        let image: CGImage
        /// Censors. Apart from a spotlight, because that may fade.
        let isCover: Bool
    }

    struct RenderResult {
        /// Censors, the spotlights' dimming and old blurs, each only if the
        /// drawing has any, in the order they are drawn.
        let bases: [Base]
        /// Per-annotation layers, in drawing (z) order.
        let layers: [Layer]
        /// The parts of the recording that its loupes show, and what the drawing
        /// hides. Both as it was drawn, before the segment moves it.
        let magnified: [CGRect]
        let hides: [HiddenPlace]

        /// Center of the union of `layers`' tight content bounds — the
        /// pivot the stage rotates/scales the whole drawing about. `bases`
        /// (full-frame) are deliberately excluded: their rect is always the
        /// whole canvas, which would make the union (and so the pivot)
        /// degenerate to the canvas center regardless of what was drawn.
        /// `nil` when there are no per-annotation layers (a bare censor).
        var pivot: CGPoint? { Self.unionContentRect(of: layers).map { CGPoint(x: $0.midX, y: $0.midY) } }

        /// Content-normalized union of `layers`' content rects. Exposed
        /// (rather than kept private) so the stage can compute the same
        /// pivot/bounding box without re-rasterizing.
        static func unionContentRect(of layers: [Layer]) -> CGRect? {
            layers.dropFirst().reduce(layers.first?.contentRect) { $0?.union($1.contentRect) }
        }
    }

    /// Rasterize every user-drawn annotation in `segment`, split into the
    /// full-frame base images plus one small layer per remaining annotation.
    /// Returns nil for a degenerate size or a drawing with nothing left to
    /// render.
    ///
    /// Per-tool support (screenshot editor tools that can appear in a video
    /// annotation segment):
    /// - pencil, line, arrow, rectangle, filledRectangle, ellipse, marker,
    ///   number, measure, highlight: draw from stored geometry only — render
    ///   correctly with no external state.
    /// - text, stamp: draw a pre-rendered `NSImage` snapshot captured at
    ///   commit time (`textImage`/`stampImage`) — round-trips through
    ///   `AnnotationSerializer` and renders correctly.
    /// - pixelate, blur: draw the baked censor result (`bakedBlurNSImage`),
    ///   which the editor bakes from the source frame on commit and
    ///   persists — renders correctly as long as the segment was committed
    ///   (matches `bakePixelate()`'s contract).
    /// - loupe: draws what its lens showed when the drawing was made, which
    ///   the segment stores (`VideoAnnotationSegment.data(for:)`). One from
    ///   before it did has a white lens until its drawing is edited. What the video
    ///   hides of it, now or later, is painted over.
    static func render(_ segment: VideoAnnotationSegment, _ spec: Spec) -> RenderResult? {
        guard spec.pixelWidth > 0, spec.pixelHeight > 0 else { return nil }

        // `.select`/`.translateOverlay` mark non-drawable/interaction-only
        // content. The screenshot editor already excludes them the same way
        // before persisting annotation data — see
        // `DetachedEditorWindowController.currentAnnotationData`. Filtering
        // here too is a cheap defensive match to that convention.
        let annotations = segment.annotations.filter(\.isMovable)
        guard !annotations.isEmpty else { return nil }
        let hides = annotations.filter(\.isRedaction).map {
            HiddenPlace(rect: segment.contentRect(forCanvas: $0.hiddenArea), color: $0.hidingColor)
        }
        let loupes = annotations.filter { $0.tool == .loupe && $0.bakedBlurNSImage != nil }
        for loupe in loupes { hide(spec.hidden + hides, in: loupe, of: segment) }

        let layerTools = annotations.filter { !($0.isCensor || $0.tool == .highlight) }

        let sx = CGFloat(spec.pixelWidth) / max(segment.canvasSize.width, 1)
        let sy = CGFloat(spec.pixelHeight) / max(segment.canvasSize.height, 1)
        let bounds = NSRect(origin: .zero, size: segment.canvasSize)

        // One reusable full-frame scratch context for finding each
        // annotation's alpha bounds, instead of allocating N of them.
        guard let scratch = makeContext(width: spec.pixelWidth, height: spec.pixelHeight, sx: sx, sy: sy) else { return nil }

        // Same layering as the screenshot editor's own flattening pass
        // (`OverlayView.compositedImage`): pixelate censors first, then one
        // union highlight dim with the highlight borders, then legacy blur
        // pixels.
        var bases: [Base] = []
        for tool in [AnnotationTool.pixelate, .highlight, .blur] {
            let parts = annotations.filter { $0.tool == tool }
            guard !parts.isEmpty else { continue }
            clear(scratch, width: spec.pixelWidth, height: spec.pixelHeight)
            withNSGraphicsContext(scratch) { nsCtx in
                Annotation.drawHighlightDim(for: parts, in: bounds)
                for a in parts { a.draw(in: nsCtx) }
            }
            if let image = scratch.makeImage() { bases.append(Base(image: image, isCover: tool != .highlight)) }
        }

        var layers: [Layer] = []
        for annotation in layerTools {
            clear(scratch, width: spec.pixelWidth, height: spec.pixelHeight)
            withNSGraphicsContext(scratch) { annotation.draw(in: $0) }
            guard let box = alphaBounds(scratch, width: spec.pixelWidth, height: spec.pixelHeight) else { continue }

            let minCol = max(0, box.minCol - 2), maxCol = min(spec.pixelWidth - 1, box.maxCol + 2)
            let minRow = max(0, box.minRow - 2), maxRow = min(spec.pixelHeight - 1, box.maxRow + 2)
            let cropW = maxCol - minCol + 1, cropH = maxRow - minRow + 1
            guard cropW > 0, cropH > 0 else { continue }
            // Bottom of the crop in the same (unflipped) user-space pixels
            // the full-frame context draws in — see the class doc for the
            // row/user-space relationship this depends on.
            let cropOriginXPx = CGFloat(minCol)
            let cropOriginYPx = CGFloat(spec.pixelHeight - maxRow - 1)

            guard let cropCtx = makeContext(width: cropW, height: cropH, sx: sx, sy: sy,
                                            extraTranslate: CGPoint(x: -cropOriginXPx, y: -cropOriginYPx)) else { continue }
            withNSGraphicsContext(cropCtx) { annotation.draw(in: $0) }
            guard let cg = cropCtx.makeImage() else { continue }

            let contentRect = segment.contentRect(forCanvas: NSRect(
                x: cropOriginXPx / sx, y: cropOriginYPx / sy, width: CGFloat(cropW) / sx, height: CGFloat(cropH) / sy))
            let reveal = annotation.revealGeometry.map { geometry -> EffectsCompositionInstruction.AnnotationLayerSnapshot.Reveal in
                switch geometry {
                case let .path(points, width):
                    let pixelPoints = points.map { CGPoint(x: $0.x * sx - cropOriginXPx, y: $0.y * sy - cropOriginYPx) }
                    return .path(points: pixelPoints, width: width * sx)
                case let .sweep(center, rotation):
                    return .sweep(center: CGPoint(x: center.x * sx - cropOriginXPx, y: center.y * sy - cropOriginYPx),
                                 rotation: rotation)
                }
            }
            layers.append(Layer(image: cg, contentRect: contentRect, reveal: reveal, isCover: annotation.isRedaction))
        }

        guard !bases.isEmpty || !layers.isEmpty else { return nil }
        let magnified = loupes.compactMap(\.loupeSampleRect).map { segment.contentRect(forCanvas: $0.insetBy(dx: -edge, dy: -edge)) }
        return RenderResult(bases: bases, layers: layers, magnified: magnified, hides: hides)
    }

    // MARK: - Loupes

    /// Canvas points around what is hidden. A lens is drawn smoothly, so the pixels
    /// next to it have some of it in them.
    private static let edge: CGFloat = 3

    /// Paints over the places in the picture that a loupe has of the recording. One
    /// that can't be painted is dropped, which leaves the lens empty.
    private static func hide(_ places: [HiddenPlace], in loupe: Annotation, of segment: VideoAnnotationSegment) {
        guard let picture = loupe.bakedBlurNSImage, let spot = loupe.loupeSampleRect, !places.isEmpty else { return }
        guard let pixels = picture.backingCGImage, let context = bitmap(like: pixels, width: pixels.width, height: pixels.height) else {
            loupe.bakedBlurNSImage = nil
            return
        }
        let whole = CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height)
        context.interpolationQuality = .none
        context.draw(pixels, in: whole)
        // The lens shows the spot. Places count from the top left, pixels from the bottom.
        let canvas = segment.canvasSize, scale = whole.width / spot.width
        let toPixels = CGAffineTransform(a: canvas.width * scale, b: 0, c: 0, d: -canvas.height * scale,
                                         tx: -spot.minX * scale, ty: (canvas.height - spot.minY) * scale)
        // The blurred ones first: a cover on top of them, or under them, hides those too.
        for place in places.filter({ $0.color == nil }) + places.filter({ $0.color != nil }) {
            let part = place.rect.applying(toPixels).insetBy(dx: -edge * scale, dy: -edge * scale).integral.intersection(whole)
            guard !part.isEmpty else { continue }
            if place.color == nil, let color = average(of: pixels, in: part) {
                context.draw(color, in: part)
            } else {
                context.setFillColor((place.color ?? .black).cgColor)
                context.fill(part)
            }
        }
        loupe.bakedBlurNSImage = context.makeImage().map { NSImage(cgImage: $0, size: picture.size) }
    }

    /// One pixel with the color that a part of `image` has as a whole.
    private static func average(of image: CGImage, in part: CGRect) -> CGImage? {
        let rows = CGRect(x: part.minX, y: CGFloat(image.height) - part.maxY, width: part.width, height: part.height)
        guard let piece = image.cropping(to: rows), let context = bitmap(like: image, width: 1, height: 1) else { return nil }
        context.interpolationQuality = .high
        context.draw(piece, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()
    }

    private static func bitmap(like image: CGImage, width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: image.rgbaContextColorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // MARK: - Context helpers

    private static func makeContext(width: Int, height: Int, sx: CGFloat, sy: CGFloat,
                                    extraTranslate: CGPoint = .zero) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
        clear(ctx, width: width, height: height)
        // Annotations are stored in `canvasSize` points, AppKit bottom-left
        // origin. Scale into pixel space, then shift so `extraTranslate`'s
        // canvas-pixel origin lands at this context's (0, 0) — used to
        // render a small crop of the full-frame drawing.
        let transform = CGAffineTransform(scaleX: sx, y: sy)
            .concatenating(CGAffineTransform(translationX: extraTranslate.x, y: extraTranslate.y))
        ctx.concatenate(transform)
        return ctx
    }

    /// Zeroes the backing pixel buffer directly (fully transparent), so
    /// reusing one context for many annotations doesn't need to fight the
    /// crop-translate CTM already concatenated into it.
    private static func clear(_ ctx: CGContext, width: Int, height: Int) {
        guard let data = ctx.data else { return }
        memset(data, 0, ctx.bytesPerRow * height)
    }

    /// Drives AppKit drawing into `ctx`, exactly like `VideoTextRasterizer`
    /// — `Annotation.draw(in:)` sets `NSGraphicsContext.current` itself, so
    /// save/restore around it.
    private static func withNSGraphicsContext(_ ctx: CGContext, _ body: (NSGraphicsContext) -> Void) {
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        body(nsCtx)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Tight pixel bounding box (buffer row/column space, row 0 = top) of
    /// every non-transparent pixel in `ctx`, or nil if it's entirely empty.
    private static func alphaBounds(_ ctx: CGContext, width: Int, height: Int) -> (minCol: Int, maxCol: Int, minRow: Int, maxRow: Int)? {
        guard let data = ctx.data else { return nil }
        let bytesPerRow = ctx.bytesPerRow
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var minCol = Int.max, maxCol = -1, minRow = Int.max, maxRow = -1
        for row in 0..<height {
            let rowBase = row * bytesPerRow
            for col in 0..<width {
                // premultipliedFirst + byteOrder32Little stores bytes as
                // B, G, R, A — alpha is the 4th byte of each pixel.
                if bytes[rowBase + col * 4 + 3] != 0 {
                    if col < minCol { minCol = col }
                    if col > maxCol { maxCol = col }
                    if row < minRow { minRow = row }
                    if row > maxRow { maxRow = row }
                }
            }
        }
        guard maxCol >= 0 else { return nil }
        return (minCol, maxCol, minRow, maxRow)
    }
}

private extension Annotation {
    /// See `VideoAnnotationRasterizer.HiddenPlace`.
    var hidingColor: NSColor? {
        guard hidesCompletely else { return nil }
        // What Erase and Scramble make fits their own place only.
        return isCensor && censorMode != .solid ? .black : color.withAlphaComponent(1)
    }
}
