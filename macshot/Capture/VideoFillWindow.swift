import CoreGraphics
import Foundation

/// The part of a recording that shows while it fills a canvas of another
/// shape than its own: the largest window of the canvas's shape that fits into
/// the user's crop. The window keeps its size; only its place changes, along
/// the side where the crop has something left over.
nonisolated struct VideoFillWindow: Equatable, Sendable {
    /// Upright source size in pixels.
    let contentSize: CGSize
    /// The user's crop, normalized: the window never leaves it.
    let travel: CGRect
    /// The canvas a scale of 1 renders, before rounding: exactly the shape
    /// that was asked for.
    let canvas: CGSize
    /// The window in source pixels: the size a scale of 1 really outputs, so
    /// that the original size shows the recording's own pixels.
    let size: CGSize
    /// Where the window's left and top edge can be, in whole source pixels
    /// where the crop allows it: a window at rest is as sharp as the recording.
    let xs: ClosedRange<Double>
    let ys: ClosedRange<Double>

    /// Nil when the style doesn't fill the canvas, or when there is nothing to
    /// fill because the recording has the canvas's shape already.
    init?(contentSize: CGSize, crop rawCrop: CGRect, frame: VideoFrameStyle) {
        guard frame.fillsCanvas, contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width >= 2, contentSize.height >= 2 else { return nil }
        let travel = VideoProjectLimits.normalizedRect(rawCrop)
        let whole = CGSize(width: contentSize.width * travel.width, height: contentSize.height * travel.height)
        guard let ratio = frame.canvasRatio(otherThan: whole) else { return nil }
        canvas = whole.width / whole.height > ratio
            ? CGSize(width: whole.height * ratio, height: whole.height)
            : CGSize(width: whole.width, height: whole.width / ratio)
        let output = VideoSceneGeometry.outputSize(of: canvas, scale: 1)
        size = CGSize(width: min(output.width, whole.width), height: min(output.height, whole.height))
        self.contentSize = contentSize
        self.travel = travel
        xs = Self.limits(from: travel.minX * contentSize.width, length: whole.width, window: size.width)
        ys = Self.limits(from: travel.minY * contentSize.height, length: whole.height, window: size.height)
    }

    private static func limits(from start: CGFloat, length: CGFloat, window: CGFloat) -> ClosedRange<Double> {
        // A crop is stored normalized, so its edges are whole pixels only
        // nearly.
        let tolerance = 0.001
        let first = (Double(start) - tolerance).rounded(.up)
        let last = (Double(start + length - window) + tolerance).rounded(.down)
        // Less than this is only rounding, and a window that shifts by a pixel
        // looks like a mistake.
        if last - first >= 4 { return first...last }
        let middle = Double(start + (length - window) / 2), pixel = middle.rounded()
        let place = pixel >= first && pixel <= last ? pixel : middle
        return place...place
    }

    var movesHorizontally: Bool { xs.lowerBound < xs.upperBound }
    var movesVertically: Bool { ys.lowerBound < ys.upperBound }

    /// How many times as large as the window the user's crop is.
    var magnification: CGFloat {
        let shown = size.width * size.height
        return shown > 0 ? max(1, contentSize.width * travel.width * contentSize.height * travel.height / shown) : 1
    }

    /// The window's top left corner in source pixels for a place along its
    /// ways: 0 is the left or top end, 1 the right or bottom one.
    func origin(at position: CGPoint) -> CGPoint {
        func place(_ share: CGFloat, _ range: ClosedRange<Double>) -> Double {
            guard range.lowerBound < range.upperBound else { return range.lowerBound }
            let way = range.upperBound - range.lowerBound
            return (range.lowerBound + way * VideoProjectLimits.clamp(Double(share), 0...1, 0.5)).rounded()
        }
        return CGPoint(x: place(position.x, xs), y: place(position.y, ys))
    }

    /// The top left corner of the window that has `middle` in its middle, as far as
    /// its ways go. In source pixels.
    /// - Parameter atRest: Whether it stays there: then its edges are between whole
    ///   pixels, for a picture as sharp as the recording.
    func origin(around middle: CGPoint, atRest: Bool = false) -> CGPoint {
        func place(_ start: CGFloat, _ range: ClosedRange<Double>) -> CGFloat {
            min(max(atRest ? start.rounded() : start, CGFloat(range.lowerBound)), CGFloat(range.upperBound))
        }
        return CGPoint(x: place(middle.x - size.width / 2, xs), y: place(middle.y - size.height / 2, ys))
    }

    /// The place along its ways of a window with its top left corner at
    /// `origin`. A side that can't move keeps its `old` place.
    func position(of origin: CGPoint, keeping old: CGPoint) -> CGPoint {
        func share(_ value: CGFloat, _ range: ClosedRange<Double>, _ old: CGFloat) -> CGFloat {
            guard range.lowerBound < range.upperBound else { return old }
            return CGFloat(min(1, max(0, (Double(value) - range.lowerBound) / (range.upperBound - range.lowerBound))))
        }
        return CGPoint(x: share(origin.x, xs, old.x), y: share(origin.y, ys, old.y))
    }

    /// The window as a normalized crop, never past the user's.
    func crop(at origin: CGPoint) -> CGRect {
        let x = min(max(Double(origin.x), xs.lowerBound), xs.upperBound)
        let y = min(max(Double(origin.y), ys.lowerBound), ys.upperBound)
        return CGRect(x: CGFloat(x) / contentSize.width, y: CGFloat(y) / contentSize.height,
                      width: size.width / contentSize.width, height: size.height / contentSize.height)
    }

    /// What shows while the window is in the middle of its ways.
    var resting: CGRect { crop(at: origin(at: CGPoint(x: 0.5, y: 0.5))) }

    /// The scene with the window in the middle of its ways. Texts and pictures
    /// are placed by it, so where they are in the picture depends neither on
    /// the time nor on where the window was put.
    func layout(scale: CGFloat, maxDimension: CGFloat) -> VideoSceneLayout? {
        guard scale.isFinite, scale > 0 else { return nil }
        let output = VideoSceneGeometry.outputSize(of: canvas, scale: scale, maxDimension: maxDimension)
        return VideoSceneLayout(contentSize: contentSize, crop: resting, canvasSize: output,
                                videoRect: CGRect(origin: .zero, size: output), cornerRadius: 0, drawsBackground: false,
                                fillsEdges: true, fill: self)
    }
}

nonisolated extension VideoFrameStyle {
    /// The canvas's shape when a recording of `size` has another one: only
    /// then there is a choice between fitting and filling.
    func canvasRatio(otherThan size: CGSize) -> CGFloat? {
        guard let ratio = aspect.ratio, size.width > 0, size.height > 0,
              abs(size.width / size.height / ratio - 1) > 0.01 else { return nil }
        return ratio
    }

    /// The background without a frame around the recording: one that fills the
    /// canvas has no edge to draw it at.
    var unframed: VideoFrameStyle {
        var style = self
        style.padding = 0
        style.paddingSides = nil
        style.cornerRadius = 0
        style.shadow = 0
        style.border = false
        return style
    }
}

nonisolated extension VideoSceneLayout {
    /// The same scene with the window's top left corner at `origin`, in source
    /// pixels. A recording that doesn't fill the canvas has no window to move.
    func showing(from origin: CGPoint) -> VideoSceneLayout {
        guard let fill else { return self }
        return VideoSceneLayout(contentSize: contentSize, crop: fill.crop(at: origin), canvasSize: canvasSize, videoRect: videoRect,
                                cornerRadius: cornerRadius, drawsBackground: drawsBackground, fillsEdges: fillsEdges, sides: sides,
                                fill: fill)
    }

    /// The part of the recording that may ever show, normalized.
    var reach: CGRect { fill?.travel ?? crop }

    /// Where that part is on the canvas, with what lies outside of it.
    var reachRect: CGRect { fill == nil ? videoRect : canvasRect(forContent: reach) }

    /// Where something that belongs to a place on the recording, but not to what is
    /// there, goes. In a window that moves, it would leave the picture: there it is
    /// as far along the canvas as it is along the user's crop.
    func pointInPicture(forContent p: CGPoint) -> CGPoint {
        guard let travel = fill?.travel else { return canvasPoint(forContent: p) }
        return CGPoint(x: videoRect.minX + (p.x - travel.minX) / travel.width * videoRect.width,
                       y: videoRect.minY + (p.y - travel.minY) / travel.height * videoRect.height)
    }

    /// What a text's size is measured by, in canvas pixels. On a background it is
    /// the recording's height; on a canvas that the recording fills, its short side,
    /// like the captions.
    var textReference: CGFloat {
        fill == nil ? videoRect.height / max(crop.height, 0.01) : min(videoRect.width, videoRect.height)
    }

    /// Whether there is background beside a recording that fills its canvas: in a
    /// file of another shape.
    var hasSurround: Bool { fill != nil && drawsBackground }

    /// The recording's place as a canvas of its own, without the background a
    /// file of another shape has around it.
    var withoutSurround: VideoSceneLayout {
        VideoSceneLayout(contentSize: contentSize, crop: crop, canvasSize: videoRect.size,
                         videoRect: CGRect(origin: .zero, size: videoRect.size), cornerRadius: cornerRadius,
                         drawsBackground: false, fillsEdges: fillsEdges, sides: sides, fill: fill)
    }
}

extension VideoZoomSegment {
    /// How close a zoom gets on a canvas, when its level isn't one that was set
    /// by hand. The window of a filled one is a close-up already, so a zoom only
    /// adds its share to it, and the pointer's surroundings stay in the picture.
    static func level(_ level: CGFloat, in window: VideoFillWindow?) -> CGFloat {
        window.map { 1 + (level - 1) / $0.magnification } ?? level
    }

    func shownLevel(in window: VideoFillWindow?) -> CGFloat {
        isAutomatic ? Self.level(zoomLevel, in: window) : zoomLevel
    }

    /// What is asked for by hand shows as it is.
    func set(level: CGFloat, in window: VideoFillWindow?) {
        zoomLevel = level
        if window != nil { isAutomatic = false }
    }

    /// Gets this close and stays automatic, unless that asks for more than a
    /// level can say.
    func show(level: CGFloat, in window: VideoFillWindow?) {
        guard isAutomatic, let window else { return zoomLevel = level }
        let own = 1 + (level - 1) * window.magnification
        if own <= Self.maxZoom { zoomLevel = own } else { set(level: level, in: window) }
    }

    /// Makes it one that was set by hand and stays as close as it is.
    func takeOver(in window: VideoFillWindow?) {
        if window != nil { zoomLevel = max(Self.minZoom, shownLevel(in: window)) }
        isAutomatic = false
    }
}
