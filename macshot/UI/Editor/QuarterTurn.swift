import Cocoa

/// A turn of the editor's picture by 90°, with everything drawn on it.
///
/// Canvas coordinates start at the bottom left, so turning a W × H canvas
/// right sends (x, y) to (y, W − x) on an H × W canvas, and turning it left
/// sends it to (H − y, x).
enum QuarterTurn: CaseIterable {
    case left
    case right

    /// Whole-number coefficients, unlike `rotate(by: .pi / 2)`, whose cosine
    /// isn't quite 0: each pixel lands on exactly one other.
    func transform(from size: NSSize) -> CGAffineTransform {
        switch self {
        case .left: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
        case .right: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.width)
        }
    }

    /// An annotation's angle after the turn. Angles count counterclockwise,
    /// and a full turn is exactly 0 again: anything else draws as rotated.
    func angle(from angle: CGFloat) -> CGFloat {
        var turned = (angle + (self == .left ? .pi / 2 : -.pi / 2)).truncatingRemainder(dividingBy: 2 * .pi)
        if turned > .pi { turned -= 2 * .pi } else if turned <= -.pi { turned += 2 * .pi }
        return abs(turned) < 1e-9 ? 0 : turned
    }
}

// MARK: - The picture

extension NSImage {
    /// This picture turned by 90°. Its pixels move one to one, so a Retina
    /// capture keeps its scale and its colors.
    func turned(_ turn: QuarterTurn) -> NSImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let turnedSize = NSSize(width: size.height, height: size.width)
        guard let pixels = ownPixels else {
            // No pixels to keep: stay sharp at every size.
            return NSImage(size: turnedSize, flipped: false) { [self] _ in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.concatenate(turn.transform(from: size))
                draw(in: NSRect(origin: .zero, size: size))
                return true
            }
        }
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: nil, width: pixels.height, height: pixels.width, bitsPerComponent: 8, bytesPerRow: 0,
            space: pixels.rgbaContextColorSpace, bitmapInfo: bitmapInfo) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height)
        context.interpolationQuality = .none
        context.concatenate(turn.transform(from: bounds.size))
        context.draw(pixels, in: bounds)
        return context.makeImage().map { NSImage(cgImage: $0, size: turnedSize) }
    }
}

// MARK: - Annotations

extension Annotation {
    /// Follow the picture through a quarter turn; `canvas` is its size before.
    func turn(_ turn: QuarterTurn, on canvas: NSSize) {
        outlineGlowImage = nil
        let transform = turn.transform(from: canvas)

        if turnsByRotation {
            let center = NSPoint(x: boundingRect.midX, y: boundingRect.midY)
            let target = center.applying(transform)
            move(dx: target.x - center.x, dy: target.y - center.y)
            rotation = turn.angle(from: rotation)
            return
        }

        // A shape rotated by some angle keeps it: its box with the sides
        // swapped, at that angle, is the old shape a quarter turn further.
        startPoint = startPoint.applying(transform)
        endPoint = endPoint.applying(transform)
        controlPoint = controlPoint?.applying(transform)
        points = points?.map { $0.applying(transform) }
        anchorPoints = anchorPoints?.map { $0.applying(transform) }
        loupeSourceRect = loupeSourceRect?.applying(transform)
        moveSourceRect = moveSourceRect?.applying(transform)
        if tool == .number { numberRotation = turn.angle(from: numberRotation) }
        if let picture = stampImage { stampImage = picture.turned(turn) ?? picture }
        // A censor's pixels turn too. Baking it again would need a source,
        // which one from history or a project may not have, and it would drop
        // to its see-through preview.
        if let bake = bakedBlurNSImage { bakedBlurNSImage = bake.turned(turn) ?? bake }
        // What the cover leaves out is still beside it.
        coverSurroundings.hidden = coverSurroundings.hidden.map { $0.applying(transform) }
        coverSurroundings.visible = coverSurroundings.visible?.applying(transform)
    }

    /// Text and emoji are drawn upright in their box, whatever its shape: they
    /// keep the box and turn by `rotation`. A placed picture turns its pixels
    /// instead, so its box stays the area it covers.
    private var turnsByRotation: Bool {
        switch tool {
        case .text, .translateOverlay: return true
        case .stamp: return !isCaptureStamp && stampImage?.ownPixels == nil
        default: return false
        }
    }

    /// The annotation's box as it lies on the canvas.
    var boxOnCanvas: NSRect { onCanvas(boundingRect) }

    /// `box`, drawn around the annotation as if it wasn't rotated, as it lies
    /// on the canvas: around a label on its side, its width and height swap.
    func onCanvas(_ box: NSRect) -> NSRect {
        guard supportsRotation, abs(sin(rotation)) > abs(cos(rotation)) else { return box }
        return NSRect(x: box.midX - box.height / 2, y: box.midY - box.width / 2,
                      width: box.height, height: box.width)
    }
}

extension Array where Element == Annotation {
    /// Turns everything on a canvas. A cover knows the moved pixels beside it by their
    /// image, and that is another one after the turn.
    func turn(_ turn: QuarterTurn, on canvas: NSSize) {
        let areas = filter(\.isMovedArea)
        let before = areas.map { (pixels: $0.stampImage, fill: $0.bakedBlurNSImage) }
        forEach { $0.turn(turn, on: canvas) }
        guard !areas.isEmpty else { return }
        let transform = turn.transform(from: canvas)
        for annotation in self {
            annotation.coverSurroundings.moved = annotation.coverSurroundings.moved.map { moved in
                guard let index = before.firstIndex(where: { $0.pixels === moved.pixels }), let pixels = areas[index].stampImage
                else { return moved }
                return CensorFill.Moved(place: moved.place.applying(transform), pixels: pixels,
                                        hole: moved.hole?.applying(transform),
                                        fill: moved.fill === before[index].fill ? areas[index].bakedBlurNSImage : moved.fill)
            }
        }
    }
}

// MARK: - The view

extension OverlayView {
    /// Keep a picture that fits the window fitting once it is turned: its long
    /// side may not fit where its short side did. Zooms out only.
    func keepImageInView(afterTurnFrom oldSize: NSSize) {
        guard let scrollView = enclosingScrollView else { return }
        let window = scrollView.contentView.frame.size
        let toolbars = scrollView.contentInsets
        let free = NSSize(width: window.width - toolbars.left - toolbars.right,
                          height: window.height - toolbars.top - toolbars.bottom)
        let zoom = scrollView.magnification
        func fits(_ size: NSSize) -> Bool {
            size.width * zoom <= free.width && size.height * zoom <= free.height
        }
        let newSize = selectionRect.size
        guard fits(oldSize), !fits(newSize) else { return }
        let margins = 2 * Self.editorDocumentMargin
        scrollView.magnification = max(scrollView.minMagnification,
                                       min(free.width / (newSize.width + margins),
                                           free.height / (newSize.height + margins)))
        chromeParentView?.subviews.compactMap { $0 as? EditorTopBarView }.first?
            .updateZoom(scrollView.magnification)
    }
}
