import CoreGraphics

/// Finds the pixel of a picture under a point of the canvas it is drawn on,
/// and back. The canvas's y grows upwards and names the pixel below it, as the
/// pointer's does: the top row is at `maxY`, which `CGRect.contains` leaves out.
nonisolated struct CapturePixelGrid: Equatable {

    /// Counted from the picture's top left corner.
    struct Pixel: Equatable {
        var x: Int
        var y: Int
    }

    /// Where the picture is drawn.
    let frame: CGRect
    let width: Int
    let height: Int

    init?(frame: CGRect, width: Int, height: Int) {
        guard frame.width > 0, frame.height > 0, width > 0, height > 0 else { return nil }
        self.frame = frame
        self.width = width
        self.height = height
    }

    private var horizontalScale: CGFloat { CGFloat(width) / frame.width }
    private var verticalScale: CGFloat { CGFloat(height) / frame.height }

    /// nil outside the picture.
    func pixel(at point: CGPoint) -> Pixel? {
        let x = ((point.x - frame.minX) * horizontalScale).rounded(.down)
        let y = ((frame.maxY - point.y) * verticalScale).rounded(.down)
        guard x >= 0, y >= 0, x < CGFloat(width), y < CGFloat(height) else { return nil }
        return Pixel(x: Int(x), y: Int(y))
    }

    /// The pixel's top left corner on the canvas.
    func point(of pixel: Pixel) -> CGPoint {
        CGPoint(x: frame.minX + CGFloat(pixel.x) / horizontalScale,
                y: frame.maxY - CGFloat(pixel.y) / verticalScale)
    }

    /// A rectangle of the canvas in pixels, y down.
    func pixels(of rect: CGRect) -> CGRect {
        CGRect(x: (rect.minX - frame.minX) * horizontalScale, y: (frame.maxY - rect.maxY) * verticalScale,
               width: rect.width * horizontalScale, height: rect.height * verticalScale)
    }

    /// `pixel` moved by whole pixels, no farther than the picture's edges.
    func pixel(_ pixel: Pixel, movedRight dx: Int, down dy: Int) -> Pixel {
        Pixel(x: min(max(pixel.x + dx, 0), width - 1), y: min(max(pixel.y + dy, 0), height - 1))
    }
}
