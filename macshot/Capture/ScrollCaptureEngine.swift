import CoreGraphics
import Foundation

/// Works on a scroll capture's frames away from the main thread, one after the
/// other, so the page, the HUD and the keys keep up while it does.
actor ScrollCaptureEngine {

    /// Where the capture stands after a frame.
    nonisolated struct Progress: Equatable, Sendable {
        var outcome = ScrollStitcher.Outcome.noMovement
        /// Known once the page has moved.
        var axis: ScrollAxis?
        /// Pixels the page has moved along the axis since the first frame.
        var offset = 0
        /// Pixels of a frame that scroll sideways and down, without what stays put.
        var scrollingSize = CGSize.zero
        /// The image if it were finished now.
        var pixelSize = CGSize.zero
        var length = 0
        /// The last frames show nothing of what was captured.
        var isLost = false
        /// There is no room for another strip.
        var isFull = false
        var canUndo = false
        /// There is more than the first frame.
        var hasStrips = false

        func scrollingLength(along axis: ScrollAxis) -> Int {
            Int(axis == .horizontal ? scrollingSize.width : scrollingSize.height)
        }
    }

    private var stitcher: ScrollCaptureStitcher?
    /// The latest frame. A page at rest shows the same again and again.
    private var latest: (frame: CGImage, pointer: CGRect?, outcome: ScrollStitcher.Outcome)?
    /// What `hasMoved` has looked at last, and whether that could be placed.
    private var looked: (frame: CGImage, isPlaced: Bool)?

    /// - Parameters:
    ///   - findsPinnedContent: "Detect fixed/sticky headers" in Settings.
    ///   - maximumLength: Max height in Settings, in pixels; 0 is unlimited.
    func begin(with firstFrame: CGImage, findsPinnedContent: Bool, maximumLength: Int) -> Progress {
        stitcher = ScrollCaptureStitcher(firstFrame: firstFrame, handlesPinnedContent: findsPinnedContent, maximumLength: maximumLength)
        return progress(.noMovement)
    }

    func add(_ frame: CGImage, pointer: CGRect?, preferredAxis: ScrollAxis?) -> Progress {
        guard let stitcher else { return Progress(outcome: .noMatch) }
        // Nothing new to find in it, unless it couldn't be placed: the longer that
        // lasts, the further the page is expected to have gone.
        if let latest, latest.outcome != .noMatch, latest.pointer == pointer, isSame(latest.frame, frame) {
            return progress(latest.outcome == .appended ? .noMovement : latest.outcome)
        }
        let outcome = stitcher.add(frame, pointer: pointer, preferredAxis: preferredAxis)
        latest = (frame, pointer, outcome)
        return progress(outcome)
    }

    /// Whether the page is somewhere else than in the latest frame that was added. Adds nothing.
    /// What can't be placed has moved if it rests: something that plays never looks the same twice.
    func hasMoved(in frame: CGImage) -> Bool {
        if let latest, isSame(latest.frame, frame) { return false }
        if let looked, isSame(looked.frame, frame) { return !looked.isPlaced }
        let isElsewhere = stitcher?.isElsewhere(in: frame)
        looked = (frame, isElsewhere != nil)
        return isElsewhere ?? false
    }

    /// The next strip starts a part of its own.
    func endPart() { stitcher?.endPart() }

    func undoPart() -> Progress {
        stitcher?.undoPart()
        latest = nil
        return progress(.noMovement)
    }

    /// Takes back what the page showed beyond its end. For a page at rest that wasn't scrolled back.
    func dropOverscroll() -> Progress? {
        guard stitcher?.dropOverscroll() == true else { return nil }
        latest = nil
        return progress(.noMovement)
    }

    /// - Parameter tallest: how many times taller than wide it can be.
    func preview(tallest: CGFloat) -> CGImage? {
        stitcher?.tallestPreview = tallest
        return stitcher?.preview
    }

    func finish() -> CGImage? {
        latest = nil
        return stitcher?.finish()
    }

    /// Whether two frames look exactly the same.
    func isSame(_ a: CGImage, _ b: CGImage) -> Bool { ScrollFrameAnalyzer.isSame(a, b) }

    private func progress(_ outcome: ScrollStitcher.Outcome) -> Progress {
        guard let stitcher else { return Progress(outcome: .noMatch) }
        return Progress(outcome: outcome, axis: stitcher.axis, offset: stitcher.offset,
                        scrollingSize: CGSize(width: stitcher.scrollingLength(along: .horizontal), height: stitcher.scrollingLength(along: .vertical)),
                        pixelSize: stitcher.pixelSize, length: stitcher.length,
                        isLost: stitcher.isLost, isFull: stitcher.isFull, canUndo: stitcher.canUndo,
                        hasStrips: stitcher.appendedStrips > 0)
    }
}
