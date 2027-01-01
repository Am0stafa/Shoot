import Cocoa

/// The censor that leaves nothing: its area is see-through in the finished picture, whatever
/// other censors lie there too.
///
/// A canvas can't show that, so it draws gray and white squares. Whoever renders an output says
/// so with `clearing`, and the pixels are emptied. An output that forgets to has squares in it,
/// never the original.
enum TransparentCover {

    private enum Backdrop {
        case squares
        case nothing
        case picture((CGContext) -> Void)
    }

    /// What shows in the area. Drawing happens on the main thread.
    private static var backdrop = Backdrop.squares

    static var isClearing: Bool {
        if case .nothing = backdrop { return true }
        return false
    }

    /// Runs `render`, which draws an output.
    static func clearing<T>(_ render: () throws -> T) rethrows -> T { try with(.nothing, render) }

    /// Runs `render`, a preview in which `draw` shows what will lie under the picture.
    static func showing<T>(_ draw: @escaping (CGContext) -> Void, _ render: () throws -> T) rethrows -> T {
        try with(.picture(draw), render)
    }

    private static func with<T>(_ backdrop: Backdrop, _ render: () throws -> T) rethrows -> T {
        let previous = self.backdrop
        self.backdrop = backdrop
        defer { self.backdrop = previous }
        return try render()
    }

    /// Puts the backdrop in place of everything drawn in `area` so far.
    static func fill(_ area: CGRect, of context: CGContext) {
        guard !isClearing else {
            context.saveGState()
            context.setBlendMode(.clear)
            context.fill(area)
            context.restoreGState()
            return
        }
        // Always, whatever comes on top may be see-through itself.
        drawSquares(in: area, of: context)
        guard case .picture(let draw) = backdrop else { return }
        context.saveGState()
        context.clip(to: area)
        draw(context)
        context.restoreGState()
    }

    /// What a version of macshot shows that doesn't know this censor: it draws the cover that is
    /// saved with it.
    static func storedCover(size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            if let context = NSGraphicsContext.current?.cgContext { drawSquares(in: rect, of: context) }
            return true
        }
    }

    /// Gray and white, as they stand for "nothing" in other apps too. Opaque in every pixel of
    /// `area`. They stay where they are when it moves.
    static func drawSquares(in area: CGRect, of context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setBlendMode(.copy)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(area)
        guard let squares else { return }
        context.clip(to: area)
        context.setBlendMode(.normal)
        context.interpolationQuality = .none
        context.draw(squares, in: CGRect(x: 0, y: 0, width: 16, height: 16), byTiling: true)
    }

    /// Two by two squares. Where one is missing the white shows.
    private static let squares: CGImage? = {
        guard let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(gray: 0.8, alpha: 1)
        context.fill([CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 1, y: 1, width: 1, height: 1)])
        return context.makeImage()
    }()
}

extension Annotation {
    var isTransparentCover: Bool { tool == .pixelate && censorMode == .transparent }
}
