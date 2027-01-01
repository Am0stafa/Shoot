import CoreGraphics
import Foundation

/// Which way the content of a scroll capture moves.
nonisolated enum ScrollAxis: Equatable {
    /// The page scrolls down; the image grows taller.
    case vertical
    /// The page scrolls right; the image grows wider.
    case horizontal
}

/// Stitches a scroll capture along whichever axis the content actually scrolls.
///
/// `ScrollFrameMatcher` and `ScrollStitcher` reason in rows: content moving
/// up, navbars at the top, sidebars beside the content, banners pinned at the
/// bottom. Measured that way a sideways scroll is "no movement", so a
/// horizontal capture never grew past its first frame. A horizontal scroll is
/// the same problem with x and y swapped, so this feeds transposed frames to a
/// second `ScrollStitcher` and transposes its result back. Its sticky-content
/// handling carries over: a frozen first column stays once at the left (like a
/// header), toolbars above or below the scrolling area are treated like
/// sidebars, and a panel pinned at the right edge appears once at the end.
///
/// Until the axis is known each frame goes to both stitchers. Measured on the
/// wrong axis a scroll explains nothing better than "no shift", so the first
/// stitcher to append decides and the other one is dropped. If both append on
/// the same frame, the caller's preferred axis (from the scroll events) wins,
/// otherwise vertical, the common case.
///
/// Free of capture and timing so it can be driven by synthetic frames in tests.
nonisolated final class ScrollCaptureStitcher {

    /// The axis the capture grows along; nil until the first strip is appended.
    private(set) var axis: ScrollAxis?

    /// Stitches frames as captured. Dropped once the capture is horizontal.
    private var vertical: ScrollStitcher?
    /// Stitches transposed frames. Dropped once the capture is vertical, and
    /// absent when the first frame couldn't be transposed.
    private var horizontal: ScrollStitcher?

    /// The first frame as captured, shown until a strip is appended.
    private let firstFrame: CGImage

    /// Creates a stitcher that starts from `firstFrame` with no axis decided.
    /// - Parameters:
    ///   - firstFrame: the settled frame captured when the session began, in
    ///     screen orientation (top-left origin).
    ///   - handlesPinnedContent: passed to both inner stitchers; false stitches
    ///     every frame as captured, without sidebar filling or held-back banners.
    ///   - maximumLength: pixels along the scroll axis at which the caller ends the capture.
    init(firstFrame: CGImage, handlesPinnedContent: Bool = true, maximumLength: Int? = nil) {
        self.firstFrame = firstFrame
        vertical = ScrollStitcher(firstFrame: firstFrame, handlesPinnedContent: handlesPinnedContent, maximumLength: maximumLength)
        horizontal = Self.transposed(firstFrame).map {
            ScrollStitcher(firstFrame: $0, handlesPinnedContent: handlesPinnedContent, maximumLength: maximumLength)
        }
    }

    // Reading the HUD dimensions must never allocate a full-size transpose.
    var pixelSize: CGSize {
        if let horizontal, axis == .horizontal {
            return CGSize(width: horizontal.length, height: horizontal.breadth)
        }
        return CGSize(width: firstFrame.width, height: vertical?.length ?? firstFrame.height)
    }

    /// How many times taller than wide the live preview can be. Of a longer
    /// capture it shows the end, where the page is.
    var tallestPreview: CGFloat = 5
    /// Pixels across the preview: 200 points on a Retina display.
    static let previewWidth = 400

    /// A small picture for the live preview, drawn straight from the image so
    /// far: neither its size nor the memory it takes grows with the capture.
    var preview: CGImage? {
        var picture: CGImage?
        if axis == .horizontal, let horizontal {
            horizontal.withImage { picture = Self.transposed($0, previewLimit: 512) }
        } else if let vertical {
            let rows = Int((CGFloat(vertical.breadth) * max(1, tallestPreview)).rounded())
            vertical.withImage(lastRows: rows) { picture = Self.reduced($0, toWidth: Self.previewWidth) }
        }
        return picture ?? firstFrame
    }

    /// Length of the stitched image along the scroll axis, in pixels: its
    /// height for a vertical capture, its width for a horizontal one. Used for
    /// the maximum-length limit without transposing anything.
    var length: Int {
        switch axis {
        case .horizontal: return horizontal?.length ?? firstFrame.width
        case .vertical, nil: return vertical?.length ?? firstFrame.height
        }
    }

    /// Aligns `frame` with the previous one and appends what it reveals.
    ///
    /// Before the axis is decided the frame is matched on both axes; the first
    /// append locks the axis and releases the other stitcher's images.
    /// - Parameters:
    ///   - frame: the newly captured frame, same size as the first frame, in
    ///     screen orientation (top-left origin).
    ///   - pointer: where the mouse pointer is in `frame` (pixels, top-left
    ///     origin), if the frames include it; transposed for the horizontal side.
    ///   - preferredAxis: the axis the scroll events point to, if known. Only
    ///     breaks a tie when both axes append on the same frame.
    /// - Returns: what happened on the decided axis, or before the decision the
    ///   most informative of the two outcomes (pending, then no movement).
    @discardableResult
    func add(_ frame: CGImage, pointer: CGRect? = nil, preferredAxis: ScrollAxis? = nil) -> ScrollStitcher.Outcome {
        switch axis {
        case .vertical:
            return vertical?.add(frame, pointer: pointer) ?? .noMatch
        case .horizontal:
            return addHorizontally(frame, pointer: pointer) ?? .noMatch
        case nil:
            let down = vertical?.add(frame, pointer: pointer) ?? .noMatch
            let across = addHorizontally(frame, pointer: pointer) ?? .noMatch
            switch (down == .appended, across == .appended) {
            case (true, true):
                lock(preferredAxis ?? .vertical)
                return .appended
            case (true, false):
                lock(.vertical)
                return .appended
            case (false, true):
                lock(.horizontal)
                return .appended
            case (false, false):
                if down == .pending || across == .pending { return .pending }
                if down == .noMovement || across == .noMovement { return .noMovement }
                return .noMatch
            }
        }
    }

    // MARK: - What the capture needs to know

    /// The stitcher that has the say. Before the axis is known that is the one
    /// that has seen the page move.
    private var leading: ScrollStitcher? {
        switch axis {
        case .vertical: return vertical
        case .horizontal: return horizontal
        case nil: return vertical?.offset != 0 ? vertical : horizontal?.offset != 0 ? horizontal ?? vertical : vertical
        }
    }

    /// Strips appended after the first frame.
    var appendedStrips: Int { leading?.appendedStrips ?? 0 }
    /// Pixels the page has moved along the axis since the first frame.
    var offset: Int { leading?.offset ?? 0 }
    /// Whether `frame` shows another place of the page than the latest one; nil when that can't be
    /// told. Adds nothing. Until the axis is known only up and down count: what moves sideways by
    /// itself is a slide show.
    func isElsewhere(in frame: CGImage) -> Bool? {
        axis == .horizontal ? Self.transposed(frame).flatMap { horizontal?.isElsewhere(in: $0) } : vertical?.isElsewhere(in: frame)
    }
    /// Pixels of a frame along `direction` that scroll, without what stays put at its ends.
    func scrollingLength(along direction: ScrollAxis) -> Int {
        switch direction {
        case .vertical: return vertical?.scrollingRows ?? firstFrame.height
        case .horizontal: return horizontal?.scrollingRows ?? firstFrame.width
        }
    }
    /// The page went so far at once that the last frames show nothing of what was captured.
    var isLost: Bool { [vertical, horizontal].allSatisfy { $0?.isLost ?? true } }
    /// There is no room for another strip.
    var isFull: Bool { leading?.isFull ?? false }

    var canUndo: Bool { leading?.canUndo ?? false }
    /// The next strip starts a part of its own.
    func endPart() { [vertical, horizontal].forEach { $0?.endPart() } }
    /// Takes back what the last part added. The axis stays as it is.
    @discardableResult
    func undoPart() -> Bool { leading?.undoPart() ?? false }
    /// Takes back what a page showed beyond its end. Call it once the page is at rest.
    @discardableResult
    func dropOverscroll() -> Bool { leading?.dropOverscroll() ?? false }

    /// The finished image in screen orientation, with any held-back banner
    /// added once. A capture that never moved returns the first frame.
    /// - Returns: the final stitched image; for a horizontal capture, the inner
    ///   result transposed back (the first frame if that allocation fails).
    func finish() -> CGImage {
        switch axis {
        case .horizontal:
            guard let inner = horizontal?.finish() else { return firstFrame }
            return Self.transposed(inner) ?? firstFrame
        case .vertical, nil:
            return vertical?.finish() ?? firstFrame
        }
    }

    // MARK: - Private

    /// Feeds the transposed `frame` (and pointer) to the horizontal stitcher.
    /// - Returns: its outcome, or nil when there is no horizontal stitcher or
    ///   the frame couldn't be transposed (the caller treats that as no match).
    private func addHorizontally(_ frame: CGImage, pointer: CGRect?) -> ScrollStitcher.Outcome? {
        guard let horizontal, let flipped = Self.transposed(frame) else { return nil }
        return horizontal.add(flipped, pointer: pointer.map(Self.transposed))
    }

    /// Decides the axis and drops the other stitcher, freeing its images.
    /// - Parameter decided: the axis whose stitcher appended first.
    private func lock(_ decided: ScrollAxis) {
        axis = decided
        switch decided {
        case .vertical: horizontal = nil
        case .horizontal: vertical = nil
        }
    }

    // MARK: - Transposition

    /// `image` mirrored across its main diagonal: the pixel at column x, row y
    /// (top-left origin) moves to column y, row x, so the result is
    /// `image.height` wide and `image.width` tall. Content scrolling left then
    /// moves up, and new columns at the right edge become rows at the bottom.
    /// Transposing twice gives back the original pixels exactly.
    /// Pure pixel work with no actor state, so it is `nonisolated`: callable
    /// from any context, including as a function value.
    /// - Parameter image: any 8-bit RGB image; drawn without interpolation.
    /// - Returns: the transposed image in the stitcher's BGRA layout, keeping
    ///   the source colour space when possible; nil if no context can be made.
    nonisolated static func transposed(_ image: CGImage) -> CGImage? {
        transposed(image, previewLimit: nil)
    }

    private nonisolated static func transposed(_ image: CGImage, previewLimit: Int?) -> CGImage? {
        let scale = previewLimit.map { min(1, CGFloat($0) / CGFloat(max(image.height, image.width))) } ?? 1
        let width = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: space, bitmapInfo: bitmapInfo)
        }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = image.colorSpace.flatMap(context) ?? context(srgb) else { return nil }
        context.interpolationQuality = scale == 1 ? .none : .low
        context.scaleBy(x: CGFloat(width) / CGFloat(image.height), y: CGFloat(height) / CGFloat(image.width))
        // In CG's bottom-left space, source point (u, v) goes to
        // (sourceHeight - v, sourceWidth - u): the top-left-origin transpose.
        context.concatenate(CGAffineTransform(a: 0, b: -1, c: -1, d: 0,
                                              tx: CGFloat(image.height), ty: CGFloat(image.width)))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// A copy of `image` that is `width` pixels wide, or as wide as `image` when that is less.
    private nonisolated static func reduced(_ image: CGImage, toWidth width: Int) -> CGImage? {
        let width = min(width, image.width)
        let height = max(1, Int((CGFloat(image.height) * CGFloat(width) / CGFloat(image.width)).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// `rect` (top-left origin) with x and y swapped, matching `transposed(_:)`.
    /// `nonisolated` so it can be passed to `Optional.map` as a function value.
    /// - Parameter rect: a rectangle in a frame's pixel coordinates.
    /// - Returns: the same area in the transposed frame's coordinates.
    nonisolated static func transposed(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width)
    }
}
