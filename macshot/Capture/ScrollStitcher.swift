import CoreGraphics
import Foundation

/// Builds the tall image of a scroll capture from successive frames.
///
/// Each frame is aligned with the last one stitched from (`ScrollFrameMatcher`)
/// and only the rows it shows for the first time are appended, taken from just
/// above anything pinned at the bottom. Where something at the lower edge has
/// changed since the last frame, such as a picture that has only now loaded, the
/// strip begins above it and replaces what was there. What doesn't scroll
/// appears once: a header in the first frame at the top, fixed sidebars in the
/// first frame only (filled with their background below it), and a pinned bottom
/// banner at the very end. A region that changes on its own (a playing video, an
/// animation) is pasted whole from one frame once fully visible, instead of
/// being assembled from strips taken at different moments. Scrolling back up
/// is tracked, so those rows aren't added twice when the page comes down
/// again.
///
/// Free of capture and timing so it can be driven by synthetic frames in tests.
/// Not thread-safe: use one instance from one place at a time.
nonisolated final class ScrollStitcher {

    enum Outcome: Equatable {
        /// New rows were added to the image.
        case appended
        /// The frame shows exactly what the reference showed.
        case noMovement
        /// Moved, but nothing new to add yet (too small, or scrolled back up).
        case pending
        /// The frame couldn't be aligned with the reference.
        case noMatch
    }

    /// The stitched image so far, without the held-back bottom banner.
    private let canvas: ScrollCanvas
    /// Rows of the image if it were finished now.
    var length: Int { canvas.rows + placedBottomRows }
    /// Pixels across the scroll direction.
    var breadth: Int { firstFrame.width }

    /// Lends the end of the image so far, up to `lastRows` of it, without
    /// copying it. The image is only good inside `body`.
    func withImage(lastRows: Int = .max, _ body: (CGImage) -> Void) {
        canvas.withImage(rows: max(0, canvas.rows - lastRows)..<canvas.rows, body)
    }

    /// Strips appended after the first frame.
    private(set) var appendedStrips = 0

    /// When false ("Detect sticky headers" off), every frame is stitched as
    /// captured: no sidebar filling and no held-back banner.
    private let handlesPinnedContent: Bool

    private var reference: CGImage
    private var referenceSamples: ScrollFrameMatcher.Samples?
    /// The latest frame appended, and how many of its rows lie below the image's
    /// bottom: what is held back until the end is drawn from those. Not the
    /// reference, which moves on without an append when the page is scrolled
    /// back up.
    private var placedFrame: CGImage
    private var placedBottomRows = 0

    // Fixed by the first downward match, so every strip lines up.
    private var geometryDecided = false
    private var bottom: ScrollPinnedBottom
    private var bottomRows: Int { bottom.rows }
    /// Rows of the first frame, without what is pinned at its bottom.
    private var firstFrameRows = 0
    /// Regions that change on their own (videos, animations), in image
    /// coordinates (top-left origin). Grown as more of a video is seen, and
    /// pasted whole from the latest frame that shows them completely.
    private var dynamicRegions: [CGRect] = []
    /// Per pixel column, a running vote between "a fixed sidebar" (positive)
    /// and "content that scrolls" (negative). One frame pair can misjudge a
    /// column (a gutter of line numbers that happened to look still, or a
    /// stretch of a file tree with no text in the rows that pair looked at);
    /// the history decides.
    private var sideScores: [Float] = []
    /// The first frame as captured, and the pixel columns where pastes landed
    /// in its rows. A region pasted there before its columns were known to be
    /// a sidebar (Wikipedia's contents collapsing a section while the header
    /// scrolls away) is put back as first seen once they are.
    private let firstFrame: CGImage
    private var pastedFirstFrameColumns: [Range<Int>] = []
    /// Where the mouse pointer was appended with a strip (image coordinates).
    /// The page scrolls out from under the pointer, so a later frame shows
    /// that content uncovered and it is copied over the pointer from there.
    private var pointerHoles: [CGRect] = []
    private var firstFramePointerChecked = false
    private var finishedImage: CGImage?

    /// Where the page was when the reference was taken: its rows above the reference.
    /// A row of the image is a row of the page.
    private var referenceOffset = 0
    /// Rows scrolled back up that must come down again before anything new.
    private var rowsToRevisit: Int { canvas.rows - (referenceOffset + firstFrame.height - bottomRows) }
    private var lastShift = 0
    /// Frames compared with the current reference so far: the expected shift
    /// grows with them while small moves accumulate or frames fail to match.
    private var framesSinceReference = 0
    /// Frames in a row that show nothing of the reference. It is kept however
    /// many there are: going on from another frame would glue two parts of the
    /// page together that don't belong next to each other. The capture goes on
    /// once the page is back where it was lost.
    private(set) var failures = 0
    static let failuresUntilLost = 8
    /// Nothing can be added until the page is back where the image ends: many
    /// frames in a row show nothing of it, or a part was taken back and the
    /// page is still too far beyond it.
    var isLost: Bool {
        failures >= Self.failuresUntilLost || (leftAt.map { $0 - referenceOffset > scrollingRows * 7 / 10 } ?? false)
    }

    /// The latest frame that moved too little for a strip of its own. If the
    /// page stops there, its rows are the last ones: they are added at the end.
    private var nearby: Placement?
    private struct Placement {
        let frame: CGImage
        let samples: ScrollFrameMatcher.Samples
        let pointer: CGRect?
        let match: ScrollFrameMatcher.Match
    }

    /// Pixels the page has moved since the first frame, as far as is known.
    var offset: Int { leftAt ?? referenceOffset + (nearby?.match.shift ?? 0) }
    /// The image has no room for another strip.
    private(set) var isFull = false
    /// Rows of a frame that scroll, without what stays put above and below them.
    private(set) var scrollingRows: Int

    /// - Parameter maximumLength: rows at which the caller ends the capture; nil
    ///   for as many as an image can hold. Room is kept for the strip that gets
    ///   there and for the bottom held back until the end.
    init(firstFrame: CGImage, handlesPinnedContent: Bool = true, maximumLength: Int? = nil, undoBytes: Int = 128 << 20) {
        let limit = ScrollCaptureLimit(setting: maximumLength ?? 0, breadth: firstFrame.width)
        canvas = ScrollCanvas(width: firstFrame.width, capacity: limit.length + 2 * firstFrame.height, colorSpace: firstFrame.colorSpace)
        canvas.append(firstFrame)
        self.firstFrame = firstFrame
        firstFrameRows = firstFrame.height
        reference = firstFrame
        placedFrame = firstFrame
        scrollingRows = firstFrame.height
        referenceSamples = ScrollFrameMatcher.samples(of: firstFrame)
        self.handlesPinnedContent = handlesPinnedContent
        bottom = ScrollPinnedBottom(height: firstFrame.height)
        self.undoBytes = undoBytes
    }

    /// Aligns `frame` with the reference and appends the rows it reveals.
    /// - Parameter pointer: where the mouse pointer is in `frame` (pixels,
    ///   top-left origin), if the frames include it. It stays put while the
    ///   page scrolls under it, so it looks like a small changing region; it
    ///   must not be pasted into the image as one.
    @discardableResult
    func add(_ frame: CGImage, pointer: CGRect? = nil) -> Outcome {
        guard finishedImage == nil else { return .pending }
        guard let referenceSamples, frame.width == reference.width, frame.height == reference.height,
              let samples = ScrollFrameMatcher.samples(of: frame) else { return missed() }
        framesSinceReference += 1
        let hint = lastShift > 0 ? lastShift * min(framesSinceReference, Self.failuresUntilLost) : lastShift
        guard let match = ScrollFrameMatcher.match(previous: referenceSamples, current: samples, hint: hint, pinnedBottom: bottomRows)
        else { return missed() }
        // It has to begin where the image still goes on, or rows would be missing.
        var held = bottom
        if !geometryDecided, handlesPinnedContent { held.follow(match, offset: referenceOffset) }
        guard referenceOffset + match.shift <= canvas.rows - (geometryDecided ? 0 : held.rows) else { return missed() }
        failures = 0
        // The page turns back. Its last rows were too few for a strip, and nobody waits for more.
        if geometryDecided, let nearby, nearby.match.shift > max(0, match.shift) {
            _ = place(nearby)
            return add(frame, pointer: pointer)
        }
        if let there = leftAt {
            let position = referenceOffset + match.shift
            if match.shift > 0, position <= there { leftAt = position; return .pending }
            leftAt = nil
        }
        if match.shift == 0 { nearby = nil; return .noMovement }
        // Whole pixels: what the pointer hides is copied back from here one to one.
        let placement = Placement(frame: frame, samples: samples, pointer: pointer?.integral, match: match)
        // Let small moves accumulate against the same reference: fewer seams,
        // and one exact large shift beats many small ones.
        guard abs(match.shift) >= max(6, frame.height / 24) else { nearby = placement; return .pending }
        return place(placement)
    }

    /// Whether the page is somewhere else in `frame` than it was last; nil when `frame` can't be
    /// placed. Adds nothing.
    func isElsewhere(in frame: CGImage) -> Bool? {
        guard finishedImage == nil, let referenceSamples, frame.width == reference.width, frame.height == reference.height,
              let samples = ScrollFrameMatcher.samples(of: frame),
              let match = ScrollFrameMatcher.match(previous: referenceSamples, current: samples, hint: 0, pinnedBottom: bottomRows)
        else { return nil }
        return abs(referenceOffset + match.shift - offset) > 1
    }

    /// Keeps the reference: a transient mismatch (an animation, a blank
    /// stretch) usually resolves on a later frame.
    private func missed() -> Outcome {
        failures += 1
        // Wherever the page comes back, it isn't where it was heading.
        if isLost { lastShift = 0 }
        return .noMatch
    }

    /// Makes an aligned frame the reference and appends the rows it reveals.
    private func place(_ placement: Placement) -> Outcome {
        let frame = placement.frame, match = placement.match, pointer = placement.pointer
        let start = referenceOffset, isRevisiting = rowsToRevisit > 0
        var seen = bottom
        if handlesPinnedContent { seen.follow(match, offset: start) }
        // The rows of the page this frame shows, above what is pinned.
        let top = start + match.shift, end = top + frame.height - seen.rows
        // The first frame's own banner is replaced by the final frame's at the end.
        let imageEnd = geometryDecided ? canvas.rows : min(canvas.rows, frame.height - seen.rows)
        // The strip goes on where the image ends, or further up where that isn't final yet:
        // where something has only now turned out to be pinned, or changed since.
        var from = imageEnd
        if match.shift > 0, handlesPinnedContent, !isRevisiting {
            let visible = max(frame.height / 8, match.followingRows.lowerBound)
            let changed = referenceSamples.flatMap { Self.changedRow(from: $0, to: placement.samples, match: match, below: visible) }
                ?? Self.changedRow(in: match, height: frame.height, from: visible) ?? .max
            let row = min(frame.height - seen.rows - match.shift, changed)
            from = min(from, top + max(visible, row))
        }
        let isNew = match.shift > 0 && from < end
        if isNew {
            // With what is held back until the end, or nothing changes.
            guard end + frame.height <= canvas.capacity else {
                isFull = true
                return .pending
            }
            beginPartIfNeeded()
        }
        bottom = seen
        nearby = nil
        lastShift = match.shift / max(1, framesSinceReference)
        if match.shift > 0, lastShift == 0 { lastShift = 1 }
        let previousFrame = reference
        reference = frame
        referenceSamples = placement.samples
        referenceOffset = top
        framesSinceReference = 0
        if match.shift > 0 {
            if !geometryDecided {
                geometryDecided = true
                canvas.truncate(to: imageEnd)
                placedBottomRows = bottomRows
            }
            firstFrameRows = min(firstFrameRows, frame.height - bottomRows)
            scrollingRows = max(1, frame.height - bottomRows - match.followingRows.lowerBound)
        }
        let stripRows = (from - top)..<max(from - top, end - top)
        guard isNew, let strip = frame.cropping(to: CGRect(x: 0, y: stripRows.lowerBound, width: frame.width, height: stripRows.count))
        else { return .pending }
        let fill = handlesPinnedContent ? sideFill(for: match, width: frame.width, frameHeight: frame.height)
            : (judged: [], carried: [])
        let pixels = fill.judged.isEmpty && fill.carried.isEmpty ? nil
            : ScrollFrameAnalyzer.frame(for: frame).flatMap { current in
                ScrollFrameAnalyzer.frame(for: previousFrame).map { (current, $0) }
            }
        let sides = handlesPinnedContent ? (fill.judged
            // Under a tall pinned panel sides are misjudged more easily; there,
            // fill only what stayed put. A side moving at its own rate (x.com's
            // right column catching up) must still be filled, as it is
            // elsewhere.
            .flatMap { columns in
                bottomRows * 2 > frame.height && !match.divergentSides.contains(where: { $0.overlaps(columns) })
                    ? Self.staticColumns(columns, rows: stripRows, frame: frame, previous: previousFrame) : [columns]
            }
            // A long-standing sidebar this pair missed is filled only if the
            // strip stayed put across it; content scrolling into those
            // columns (a footer once the sidebar ends, GitHub's file tree
            // growing) moved, and a partial fill would cut through its text.
            + fill.carried.filter { columns in
                // Under a tall panel, only a whole sidebar (Stack Overflow's
                // right column sticking at its end), never a sliver such as
                // a code box's edge, whose border column is still too.
                guard bottomRows * 2 <= frame.height || columns.count * 8 >= frame.width else { return false }
                let still = Self.staticColumns(columns, rows: stripRows, frame: frame, previous: previousFrame)
                return still.reduce(0) { $0 + $1.count } * 10 >= columns.count * 9
            })
            .compactMap { columns in
                pixels.map { Self.withoutScrolledContent(columns, beside: match.bandPixels, frame: $0.0, previous: $0.1,
                                                         shift: match.shift, rows: match.followingRows) } ?? columns
            }
            .compactMap { columns in
                Self.backgroundColor(of: frame, columns: columns, rows: 0..<(frame.height - bottomRows)).map { (columns, $0) }
            } : []
        // Pasting needs to know exactly where the frame's rows are in the image, so
        // skip it while revisiting.
        let frameBottom = frame.height - bottomRows, frameTop = top
        var pastes: [CGRect] = [], patches: [CGRect] = []
        if !isRevisiting {
            // A change inside a sidebar that has stayed put (Wikipedia's
            // contents moving its highlight) is not a video in the page: a
            // region there would be pasted into the content further down.
            func mostlySticky(_ rect: CGRect) -> Bool {
                let low = max(0, Int(rect.minX)), high = min(sideScores.count, Int(rect.maxX.rounded(.up)))
                guard high > low else { return false }
                return sideScores[low..<high].filter { $0 > 0.2 }.count * 2 >= high - low
            }
            for rect in match.dynamicRects where rect.maxY <= CGFloat(frameBottom)
                && !mostlySticky(rect)
                && !(pointer.map { rect.intersects($0) && rect.width * rect.height < 4 * $0.width * $0.height } ?? false) {
                trackRegion(rect.offsetBy(dx: 0, dy: CGFloat(frameTop)))
            }
            // Never in the top eighth of the frame either: a translucent navbar
            // over a dark page can match by chance, so it isn't always in the
            // detected edge band, and a paste there drops it mid-image.
            let topGuard = max(match.followingRows.lowerBound, frameBottom / 8)
            let following = Self.clampedRows(topGuard, min(match.followingRows.upperBound, frameBottom))
            pastes = dynamicRegions.compactMap { region in
                let inFrame = region.offsetBy(dx: 0, dy: CGFloat(-frameTop))
                guard following.contains(inFrame.minY), following.contains(inFrame.maxY),
                      // Never a region holding the pointer: it would be stamped
                      // into the image again at every paste.
                      !(pointer.map { inFrame.intersects($0) } ?? false),
                      // Never into columns this strip treats as a fixed sidebar.
                      !match.fixedSides.contains(where: { CGFloat($0.lowerBound) < inFrame.maxX && CGFloat($0.upperBound) > inFrame.minX }),
                      !sides.contains(where: { CGFloat($0.0.lowerBound) < inFrame.maxX && CGFloat($0.0.upperBound) > inFrame.minX }),
                      !mostlySticky(inFrame)
                else { return nil }
                return inFrame
            }
        }
        if !isRevisiting {
            // Only over content that scrolls: a patch copies the frame at the
            // content's new position, which for a sidebar is something else.
            func recordHole(_ hit: CGRect, imageTop: Int) {
                guard !hit.isNull, hit.height >= 1 else { return }
                let band = match.bandPixels
                let low = max(Int(hit.minX), band.lowerBound), high = min(Int(hit.maxX.rounded(.up)), band.upperBound)
                guard low < high else { return }
                var segments = [low..<high]
                for side in sides.map(\.0) + match.fixedSides {
                    segments = segments.flatMap { segment -> [Range<Int>] in
                        guard segment.overlaps(side) else { return [segment] }
                        return [segment.lowerBound..<max(segment.lowerBound, side.lowerBound),
                                min(segment.upperBound, side.upperBound)..<segment.upperBound].filter { !$0.isEmpty }
                    }
                }
                for segment in segments {
                    pointerHoles.append(CGRect(x: CGFloat(segment.lowerBound), y: hit.minY + CGFloat(imageTop),
                                               width: CGFloat(segment.count), height: hit.height))
                }
            }
            // The first frame shows the pointer too.
            if !firstFramePointerChecked {
                firstFramePointerChecked = true
                if let pointer {
                    recordHole(pointer.intersection(CGRect(x: 0, y: 0, width: frame.width, height: firstFrameRows)), imageTop: 0)
                }
            }
            let usable = Self.clampedRows(max(frameBottom / 8, match.followingRows.lowerBound),
                                          min(stripRows.lowerBound, match.followingRows.upperBound))
            pointerHoles.removeAll { hole in
                let inFrame = hole.offsetBy(dx: 0, dy: CGFloat(-frameTop))
                guard usable.contains(inFrame.minY), usable.contains(inFrame.maxY),
                      !(pointer.map { inFrame.intersects($0) } ?? false) else { return false }
                patches.append(inFrame)
                return true
            }
            // What this strip covers shows this frame's pointer, if any.
            pointerHoles.removeAll { $0.minY >= CGFloat(from) }
            if let pointer {
                recordHole(pointer.intersection(CGRect(x: 0, y: stripRows.lowerBound, width: frame.width, height: stripRows.count)),
                           imageTop: frameTop)
            }
        }
        canvas.truncate(to: from)
        append(strip, sides: sides, pastes: pastes, patches: patches, pointer: pointer, from: frame, frameBottom: frameBottom,
               followingRows: Self.clampedRange(max(frameBottom / 8, match.followingRows.lowerBound),
                                                min(frameBottom, match.followingRows.upperBound)))
        appendedStrips += 1
        placedFrame = frame
        placedBottomRows = bottomRows
        if from < firstFrameRows { pastedFirstFrameColumns.append(0..<frame.width) }
        for paste in pastes where CGFloat(frameTop) + paste.minY < CGFloat(firstFrameRows) {
            pastedFirstFrameColumns.append(Self.clampedRange(max(0, Int(paste.minX)), min(frame.width, Int(paste.maxX.rounded(.up)))))
        }
        if bottom.isSettled { restoreFirstFrameSidebars() }
        return .appended
    }

    /// The row of the newer frame from which on the page isn't what the older one showed at
    /// its lower edge: there was a bar over it, a picture has loaded, a video has played on.
    /// `.max` if it is, or if all of the change has reached `first`: a video that leaves that
    /// way was whole before. Nil if every row differs, as over a background that stays put.
    private static func changedRow(from previous: ScrollFrameMatcher.Samples, to current: ScrollFrameMatcher.Samples,
                                   match: ScrollFrameMatcher.Match, below first: Int) -> Int? {
        let groups = ScrollFrameMatcher.columnGroups(width: match.band.count).map { group in
            group.map { $0 + match.band.lowerBound }.filter { column in !match.fixedSides.contains { $0.contains(current.columns[column]) } }
        }.filter { !$0.isEmpty }
        func look(at row: Int) -> ScrollFrameMatcher.Stretch {
            var follows = false
            for columns in groups {
                var sum: Float = 0, low: Float = 255, high: Float = 0
                for column in columns {
                    let value = current.value(row, column)
                    sum += abs(value - previous.value(row + match.shift, column))
                    low = min(low, value)
                    high = max(high, value)
                }
                if sum > ScrollFrameMatcher.unchangedThreshold * Float(columns.count) { return .changed }
                if high - low >= 16 { follows = true }
            }
            return follows ? .followed : .unclear
        }
        // A video can have parts that don't move, so go on for a little. A bar with nothing in
        // it that is taller than the step lies over itself here, and that says nothing.
        let gap = max(48, current.height / 12)
        var start: Int?, changed: Int?, same = 0, follows = false, isCalm = false
        for row in (first..<max(first, current.height - match.shift)).reversed() {
            let stretch = look(at: row)
            guard stretch != .changed else { (changed, same, follows) = (row, 0, false); continue }
            same += 1
            if same == 4 {
                if let top = changed { (start, changed) = (top, nil) }
                isCalm = true
            }
            if stretch == .followed { follows = true }
            if follows, same > gap { return start ?? .max }
        }
        return start ?? (isCalm || changed == nil ? .max : nil)
    }

    /// The row of the newer frame where what changed at the lower edge begins: a bar over
    /// the page, a picture that has loaded, a part of a video. None of it is what the
    /// page shows now, so it is taken again from there on. Never above `first`: a video
    /// that has left that way was whole before, so go on below it.
    private static func changedRow(in match: ScrollFrameMatcher.Match, height: Int, from first: Int) -> Int? {
        guard let change = ScrollPinnedBottom.Change(in: match, height: height) else { return nil }
        // The last stretch that followed can have a little of it at its end.
        let rows = ScrollFrameMatcher.blockRows, row = height - match.shift - change.most - rows
        guard row < first else { return row }
        let visible = match.stretches.indices.dropFirst((first + rows - 1) / rows)
        guard let calm = visible.first(where: { match.stretches[$0] == .followed }) else { return first }
        return match.stretches[calm...].contains(.changed) ? calm * rows : nil
    }

    /// Puts the first frame back where a strip or a paste reached into it, in columns
    /// that have since proved to be a sidebar.
    /// - Parameter score: from which on they have (`sideScores`).
    private func restoreFirstFrameSidebars(score: Float = 0.7) {
        guard !pastedFirstFrameColumns.isEmpty, sideScores.count == breadth else { return }
        var runs: [Range<Int>] = [], remaining: [Range<Int>] = []
        for pasted in pastedFirstFrameColumns {
            // Whole sidebar runs are done. Columns not yet decided stay pending.
            var start = pasted.lowerBound
            for x in pasted where x + 1 == pasted.upperBound || (sideScores[x + 1] > score) != (sideScores[start] > score) {
                if sideScores[start] > score { runs.append(start..<(x + 1)) } else { remaining.append(start..<(x + 1)) }
                start = x + 1
            }
        }
        pastedFirstFrameColumns = remaining
        let rows = min(firstFrameRows, firstFrame.height, canvas.rows)
        for run in runs { putBackFirstFrame(columns: run, rows: 0..<rows) }
    }

    /// Rows of the first frame as they were, in columns where it shows something. A blank
    /// margin looks like a sidebar too, but there it may only show a bar over it.
    private func putBackFirstFrame(columns: Range<Int>, rows: Range<Int>) {
        let area = CGRect(x: columns.lowerBound, y: rows.lowerBound, width: columns.count, height: rows.count)
        guard let piece = firstFrame.cropping(to: area), let pixels = ScrollFrameAnalyzer.frame(for: firstFrame) else { return }
        let showsSomething = rows.contains { y in
            let values = stride(from: columns.lowerBound, to: columns.upperBound, by: 2).compactMap { pixels.luma(x: $0, y: y) }
            return (values.max() ?? 0) - (values.min() ?? 0) > 40
        }
        if showsSomething { canvas.draw(piece, at: area) }
    }

    /// `low..<high`, or an empty range at `low` when `high` is below it: under
    /// a tall held-back panel the frame's bottom can end above where the
    /// rows following the scroll begin (nature.com's consent banner).
    static func clampedRange(_ low: Int, _ high: Int) -> Range<Int> { low..<max(low, high) }

    /// `low...high` as frame rows, collapsed to `low` when `high` is below it.
    static func clampedRows(_ low: Int, _ high: Int) -> ClosedRange<CGFloat> { CGFloat(low)...CGFloat(max(low, high)) }

    // MARK: - Parts

    /// The image as it was before a part of it was added. The canvas keeps the
    /// pixels that part replaced.
    private struct Part {
        let length: Int, rows: Int, appendedStrips: Int, scrollingRows: Int
        let placedFrame: CGImage, placedBottomRows: Int
        let geometryDecided: Bool, bottom: ScrollPinnedBottom, firstFrameRows: Int
        let dynamicRegions: [CGRect], sideScores: [Float], pastedFirstFrameColumns: [Range<Int>]
        let pointerHoles: [CGRect], firstFramePointerChecked: Bool
    }
    /// What can be taken back, oldest first.
    private var parts: [Part] = []
    /// Whether the next strip still belongs to the last part.
    private var partIsOpen = false
    /// Where the page was when a part was taken back. What was removed stays
    /// out until the page scrolls on from there: standing still or going back
    /// up doesn't bring it back.
    private var leftAt: Int?
    /// Memory for taking parts back. The last one always can be, whatever it takes.
    private let undoBytes: Int

    /// Whether there is a part to take back.
    var canUndo: Bool { finishedImage == nil && parts.contains { $0.length < length } }

    /// The next strip starts a part of its own.
    func endPart() { partIsOpen = false }

    /// A long scroll without a pause is several parts.
    private func beginPartIfNeeded() {
        if partIsOpen, let part = parts.last, canvas.rows - part.rows < firstFrame.height / 2 { return }
        partIsOpen = true
        parts.append(Part(length: length, rows: canvas.rows, appendedStrips: appendedStrips, scrollingRows: scrollingRows,
                          placedFrame: placedFrame, placedBottomRows: placedBottomRows,
                          geometryDecided: geometryDecided, bottom: bottom,
                          firstFrameRows: firstFrameRows, dynamicRegions: dynamicRegions, sideScores: sideScores,
                          pastedFirstFrameColumns: pastedFirstFrameColumns, pointerHoles: pointerHoles,
                          firstFramePointerChecked: firstFramePointerChecked))
        canvas.beginStep()
        while parts.count > 1, parts.count * firstFrame.bytesPerRow * firstFrame.height + canvas.stepBytes > undoBytes {
            parts.removeFirst()
            canvas.forgetOldestStep()
        }
    }

    /// Takes back exactly what the last part added. The capture goes on from
    /// what the image then ends with.
    /// - Returns: whether there was anything to take back.
    @discardableResult
    func undoPart() -> Bool {
        guard canUndo else { return false }
        let there = offset, before = length
        // A part that was all beyond the end of the page has nothing left to take back.
        while length >= before, let part = parts.popLast() {
            canvas.undoStep()
            appendedStrips = part.appendedStrips
            scrollingRows = part.scrollingRows
            placedFrame = part.placedFrame
            placedBottomRows = part.placedBottomRows
            geometryDecided = part.geometryDecided
            bottom = part.bottom
            firstFrameRows = part.firstFrameRows
            dynamicRegions = part.dynamicRegions
            sideScores = part.sideScores
            pastedFirstFrameColumns = part.pastedFirstFrameColumns
            pointerHoles = part.pointerHoles
            firstFramePointerChecked = part.firstFramePointerChecked
        }
        partIsOpen = false
        // Go on from the frame the image ends with, wherever the page was then.
        reference = placedFrame
        referenceSamples = ScrollFrameMatcher.samples(of: placedFrame)
        referenceOffset = canvas.rows + placedBottomRows - firstFrame.height
        framesSinceReference = 0
        lastShift = 0
        failures = 0
        nearby = nil
        isFull = false
        leftAt = there
        return true
    }

    /// Takes back what a page showed while it was pulled past its end (rubber
    /// banding). Call it once the page has come to rest, and only if it wasn't
    /// scrolled up: when it then shows less than the image has, the rest came
    /// from beyond the page.
    /// - Returns: whether rows were removed.
    @discardableResult
    func dropOverscroll() -> Bool {
        let extra = rowsToRevisit - (nearby?.match.shift ?? 0)
        // A page can be pulled a good part of its window, never further; and
        // the first frame stays as it was seen.
        guard finishedImage == nil, geometryDecided, extra > 0, extra <= reference.height / 2,
              canvas.rows - extra >= firstFrameRows else { return false }
        canvas.truncate(to: canvas.rows - extra)
        if let nearby {
            reference = nearby.frame
            referenceSamples = nearby.samples
            referenceOffset += nearby.match.shift
            framesSinceReference = 0
        }
        // The image now ends with what this frame shows.
        placedFrame = reference
        placedBottomRows = bottomRows
        nearby = nil
        return true
    }

    /// The finished image: adds the last rows, too few for a strip until now,
    /// and the held-back bottom banner, once. The capture is over afterwards;
    /// its pixels belong to the image.
    func finish() -> CGImage {
        if let finishedImage { return finishedImage }
        if let nearby, nearby.match.shift > 0 { _ = place(nearby) }
        // After a step or two there is no more to learn about them.
        if !bottom.isSettled { restoreFirstFrameSidebars(score: 0.2) }
        if placedBottomRows > 0,
           let strip = placedFrame.cropping(to: CGRect(x: 0, y: placedFrame.height - placedBottomRows,
                                                       width: placedFrame.width, height: placedBottomRows)) {
            canvas.append(strip)
        }
        let image = canvas.handOver() ?? firstFrame
        finishedImage = image
        return image
    }

    /// Columns to plain-fill in this strip: those this pair judges fixed,
    /// unless their recent history says they scroll (a gutter of line numbers
    /// that looked still for one pair). Every pair votes on every column, so
    /// an early misjudgement (a consent panel before it was recognised as
    /// pinned) fades instead of filling that strip for the rest of the capture.
    /// Columns the vote is unsure of are returned as `carried`, for the caller
    /// to fill only if the strip stayed put across them: one judged fixed for
    /// several pairs in a row and missed by this one (Wikipedia's sticky
    /// contents moves its highlight to the section scrolling in, and that
    /// pair sees it as scrolling content), or one that just turned fixed.
    private func sideFill(for match: ScrollFrameMatcher.Match, width: Int,
                          frameHeight: Int) -> (judged: [Range<Int>], carried: [Range<Int>]) {
        if sideScores.count != width { sideScores = Array(repeating: 0, count: width) }
        var fixedNow = [Bool](repeating: false, count: width)
        for range in match.fixedSides {
            for x in max(0, range.lowerBound)..<min(width, range.upperBound) { fixedNow[x] = true }
        }
        // A side that moved but not with the scroll is filled whatever its
        // history: stitched, its rows repeat (Stack Overflow's right column
        // and x.com's coming to a stop at their ends).
        var diverging = [Bool](repeating: false, count: width)
        for range in match.divergentSides {
            for x in max(0, range.lowerBound)..<min(width, range.upperBound) { diverging[x] = true }
        }
        // Under a tall pinned panel, sidebars are judged on only the top part
        // of the frame, too little to tell a sidebar from content (Stack
        // Overflow: the left edge of a code block). Then a column must be
        // judged fixed twice in a row before it is filled.
        let strict = bottomRows * 2 > frameHeight
        var fill = [Bool](repeating: false, count: width), carry = [Bool](repeating: false, count: width)
        for x in 0..<width {
            let previous = sideScores[x]
            sideScores[x] = 0.5 * previous + (fixedNow[x] ? 0.5 : -0.5)
            fill[x] = fixedNow[x] && (diverging[x] || (strict ? previous > 0.2 : previous > -0.6))
            // Long a sidebar but missed by this pair, or judged fixed now
            // against a history of scrolling (x.com's right column the moment
            // it sticks, its footer at the bottom of the frame): filled only
            // where the strip proves it stayed put.
            carry[x] = fixedNow[x] ? !fill[x] : (!strict && previous > 0.7)
        }
        func runs(_ flags: [Bool]) -> [Range<Int>] {
            var ranges: [Range<Int>] = []
            var start: Int?
            for x in 0...width {
                if x < width, flags[x] {
                    if start == nil { start = x }
                } else if let first = start {
                    ranges.append(first..<x)
                    start = nil
                }
            }
            return ranges
        }
        return (runs(fill), runs(carry))
    }

    /// Adds a dynamic region, merging it with any it overlaps or nearly touches.
    private func trackRegion(_ rect: CGRect) {
        var merged = rect
        var others: [CGRect] = []
        for region in dynamicRegions {
            if region.insetBy(dx: -16, dy: -16).intersects(merged) { merged = merged.union(region) } else { others.append(region) }
        }
        dynamicRegions = others + [merged]
    }

    /// The parts of `columns` that stayed put over `rows` between `previous`
    /// and `frame`. Newly revealed rows can't be compared with where the scroll
    /// came from (they weren't on screen), but in place a real sidebar is
    /// unchanged, while content that scrolled in (the start of a code line
    /// next to a misjudged side) differs. Only those columns are filled.
    static func staticColumns(_ columns: Range<Int>, rows: Range<Int>, frame: CGImage, previous: CGImage) -> [Range<Int>] {
        guard frame.width == previous.width, frame.height == previous.height, !rows.isEmpty, !columns.isEmpty,
              let a = ScrollFrameAnalyzer.frame(for: frame), let b = ScrollFrameAnalyzer.frame(for: previous)
        else { return [columns] }
        func luma(_ f: ScrollFrameAnalyzer.Frame, _ x: Int, _ y: Int) -> Int? {
            guard let o = f.offset(x: x, y: y) else { return nil }
            return (Int(f.bytes[o + f.redOffset]) * 299 + Int(f.bytes[o + f.greenOffset]) * 587
                    + Int(f.bytes[o + f.blueOffset]) * 114) / 1000
        }
        let step = 2, rowStep = max(1, rows.count / 48)
        var still: [Bool] = []
        for x in Swift.stride(from: columns.lowerBound, to: columns.upperBound, by: step) {
            var changed = 0, samples = 0
            for y in Swift.stride(from: rows.lowerBound, to: rows.upperBound, by: rowStep) {
                guard let p = luma(a, x, y), let q = luma(b, x, y) else { continue }
                samples += 1
                if abs(p - q) > 8 { changed += 1 }
            }
            still.append(samples == 0 || changed * 20 <= samples)   // at most 5% of samples differ
        }
        var ranges: [Range<Int>] = []
        var start: Int?
        for (index, isStill) in (still + [false]).enumerated() {
            let x = columns.lowerBound + index * step
            if isStill, start == nil { start = x }
            if !isStill, let first = start {
                ranges.append(first..<min(columns.upperBound, x))
                start = nil
            }
        }
        return ranges.filter { $0.count >= 2 }
    }

    /// `columns` without the pixel columns at its end facing `band` (the
    /// columns that scroll) that hold page content: detail that followed the
    /// scroll from `previous` to `frame` over `rows` (frame rows that follow
    /// it). A side is measured on sampled columns, and one moving at its own
    /// rate on coarse groups of the columns with detail; those skip a blank
    /// gutter, so the side's group can take in the first columns of the
    /// content beside it. Filled, every line of the strip lost its first
    /// letters (Wikipedia's contents scrolling itself beside the article,
    /// with the selection cutting into the contents). Blank columns stay in
    /// the fill, and the walk in from that end stops at the side itself:
    /// detail that doesn't follow the scroll, whether it stayed put or moved
    /// at its own rate. Nil when nothing but content and blank columns remains.
    ///
    /// Columns are judged only on the rows where the content beside the side
    /// lines up with the scroll as a whole. The matcher's following rows can
    /// take in rows that came out from under a bar pinned to the bottom,
    /// which line up in no column; counted, they made the content look like
    /// a side, and the fill wiped up to 400 pixels of every line (a selection
    /// reaching past the screen's bottom edge, whose missing rows stay put
    /// like a bar).
    static func withoutScrolledContent(_ columns: Range<Int>, beside band: Range<Int>, frame: ScrollFrameAnalyzer.Frame,
                                       previous: ScrollFrameAnalyzer.Frame, shift: Int, rows: Range<Int>) -> Range<Int>? {
        let first = max(0, rows.lowerBound), last = min(rows.upperBound, frame.height - shift, previous.height - shift)
        guard shift > 0, last - first >= 8, frame.width == previous.width, !columns.isEmpty, !band.isEmpty
        else { return columns }
        var low = max(0, columns.lowerBound), high = min(frame.width, columns.upperBound)
        let middle = (band.lowerBound + band.upperBound) / 2
        // The content beside the side: the band's columns on that side of it.
        let beside = high <= middle ? high..<max(high, band.upperBound)
            : low >= middle ? band.lowerBound..<max(band.lowerBound, min(low, band.upperBound)) : 0..<0
        let probes = Array(stride(from: beside.lowerBound, to: beside.upperBound, by: max(1, beside.count / 96)))
        guard !probes.isEmpty else { return columns }
        let rows = (first..<last).filter { y in
            var missed = 0, compared = 0
            for x in probes {
                guard let value = frame.luma(x: x, y: y), let scrolled = previous.luma(x: x, y: y + shift) else { continue }
                if abs(value - scrolled) > 24 { missed += 1 }
                compared += 1
            }
            return compared > 0 && missed * 20 <= compared
        }
        guard rows.count >= 8 else { return columns }
        enum Kind { case blank, content, side }
        func kind(_ x: Int) -> Kind {
            // Rows that differ clearly, moved with the scroll and in place.
            var low = 255, high = 0, missedScrolled = 0, missedUnmoved = 0, compared = 0
            for y in rows {
                guard let value = frame.luma(x: x, y: y), let scrolled = previous.luma(x: x, y: y + shift),
                      let unmoved = previous.luma(x: x, y: y) else { continue }
                low = min(low, value); high = max(high, value)
                if abs(value - scrolled) > 24 { missedScrolled += 1 }
                if abs(value - unmoved) > 24 { missedUnmoved += 1 }
                compared += 1
            }
            guard high - low >= 24 else { return .blank }
            // Content lines up with the scroll all but exactly. A side moving
            // at its own rate lines up with neither (Reddit's right column
            // sliding up to stick, beside a banner that scrolled away).
            return missedScrolled * 100 <= compared && missedUnmoved >= max(3, missedScrolled * 8) ? .content : .side
        }
        // Only the end facing the content can reach into it. The far end
        // can't, and it may hold content that repeats at the very offset the
        // side moved by (evenly spaced rows), which would line up by chance.
        if high <= middle {
            var x = high - 1
            while x >= low {
                let found = kind(x)
                if found == .side { break }
                if found == .content { high = x }
                x -= 1
            }
        } else if low >= middle {
            var x = low
            while x < high {
                let found = kind(x)
                if found == .side { break }
                if found == .content { low = x + 1 }
                x += 1
            }
        }
        return high > low ? low..<high : nil
    }

    /// The most common colour in `columns` of `image`: a sidebar's background.
    /// Colours are bucketed to find the mode, then averaged within it so a
    /// plain white or black background is reproduced exactly.
    static func backgroundColor(of image: CGImage, columns: Range<Int>, rows: Range<Int>? = nil) -> CGColor? {
        guard let frame = ScrollFrameAnalyzer.frame(for: image), !columns.isEmpty else { return nil }
        let rows = rows.flatMap { $0.isEmpty ? nil : $0 } ?? 0..<image.height
        var buckets: [Int: (count: Int, red: Int, green: Int, blue: Int)] = [:]
        let columnStep = max(1, columns.count / 24), rowStep = max(1, rows.count / 64)
        for y in stride(from: rows.lowerBound, to: rows.upperBound, by: rowStep) {
            for x in stride(from: columns.lowerBound, to: min(columns.upperBound, image.width), by: columnStep) {
                guard let offset = frame.offset(x: x, y: y) else { continue }
                let red = Int(frame.bytes[offset + frame.redOffset])
                let green = Int(frame.bytes[offset + frame.greenOffset])
                let blue = Int(frame.bytes[offset + frame.blueOffset])
                let key = ((red >> 3) << 10) | ((green >> 3) << 5) | (blue >> 3)
                let sum = buckets[key] ?? (0, 0, 0, 0)
                buckets[key] = (sum.count + 1, sum.red + red, sum.green + green, sum.blue + blue)
            }
        }
        guard let mode = buckets.values.max(by: { $0.count < $1.count }) else { return nil }
        func channel(_ total: Int) -> CGFloat { CGFloat((Double(total) / Double(mode.count)).rounded()) / 255 }
        return CGColor(srgbRed: channel(mode.red), green: channel(mode.green), blue: channel(mode.blue), alpha: 1)
    }

    /// Appends `strip`, plain-filling fixed `sides` in it, then pastes the
    /// `pastes` rectangles of `frame` over the image where the frame row
    /// `frameBottom` lands at the new bottom. A paste is first grown until the
    /// rows and columns around it match the image (a real video sits in
    /// content that already lines up); anything that can't be closed off that
    /// way (content moving at another rate) isn't pasted.
    private func append(_ strip: CGImage, sides: [(columns: Range<Int>, color: CGColor)],
                        pastes: [CGRect], patches: [CGRect], pointer: CGRect?,
                        from frame: CGImage, frameBottom: Int, followingRows: Range<Int>) {
        guard canvas.append(strip) else { return }
        let width = breadth, totalHeight = canvas.rows
        for side in sides { canvas.fill(side.color, columns: side.columns, rows: (totalHeight - strip.height)..<totalHeight) }
        // Frame row r sits at image row (totalHeight - frameBottom + r).
        let frameTop = totalHeight - frameBottom
        if !pastes.isEmpty, frameTop >= 0, let pixels = ScrollFrameAnalyzer.frame(for: frame) {
            func luma(frameRow: Int, x: Int) -> Int? {
                guard let o = pixels.offset(x: x, y: frameRow) else { return nil }
                return (Int(pixels.bytes[o + pixels.redOffset]) * 299 + Int(pixels.bytes[o + pixels.greenOffset]) * 587
                        + Int(pixels.bytes[o + pixels.blueOffset]) * 114) / 1000
            }
            /// Mean difference between the frame and the image over a band of
            /// frame rows/columns, or nil if it falls outside both.
            func mismatch(rows: Range<Int>, columns: Range<Int>) -> Bool? {
                let rowStep = max(1, rows.count / 8), columnStep = max(1, columns.count / 64)
                var difference = 0, samples = 0
                for row in Swift.stride(from: rows.lowerBound, to: rows.upperBound, by: rowStep) {
                    guard row >= 0, row < frameBottom, frameTop + row < totalHeight else { continue }
                    for x in Swift.stride(from: columns.lowerBound, to: columns.upperBound, by: columnStep)
                        where x >= 0 && x < width {
                        guard let value = luma(frameRow: row, x: x) else { continue }
                        difference += abs(value - canvas.luma(row: frameTop + row, x: x))
                        samples += 1
                    }
                }
                guard samples >= 8 else { return nil }
                return difference > samples * 3
            }
            /// Whether a band of frame rows holds text or edges, not plain colour.
            func hasDetail(rows: Range<Int>, columns: Range<Int>) -> Bool {
                let columnStep = max(1, columns.count / 96)
                for row in rows where row >= 0 && row < frameBottom {
                    var low = 255, high = 0
                    for x in Swift.stride(from: columns.lowerBound, to: columns.upperBound, by: columnStep) {
                        guard let value = luma(frameRow: row, x: x) else { continue }
                        low = min(low, value); high = max(high, value)
                    }
                    if high - low > 40 { return true }
                }
                return false
            }
            /// Grows `rect` until the rows and columns just outside it match the
            /// image: a region seen only partly changing (a slow talking-head
            /// video) is widened to the whole video. Nil if that takes more than
            /// `limit` in any direction, or leaves the frame's following rows.
            func consistentRegion(_ rect: CGRect, following: Range<Int>) -> CGRect? {
                var top = Int(rect.minY), bottom = Int(rect.maxY), left = Int(rect.minX), right = Int(rect.maxX)
                // Up to half the frame each way: a portrait video can be most
                // of the frame tall, while only part of it changed.
                let limit = max(480, frameBottom / 2), step = 8, band = 6
                let start = (top, bottom, left, right)
                for _ in 0..<(limit / step) {
                    var grew = false
                    if mismatch(rows: (top - band)..<top, columns: left..<right) ?? false { top -= step; grew = true }
                    if mismatch(rows: bottom..<(bottom + band), columns: left..<right) ?? false { bottom += step; grew = true }
                    if mismatch(rows: top..<bottom, columns: (left - band)..<left) ?? false { left -= step; grew = true }
                    if mismatch(rows: top..<bottom, columns: right..<(right + band)) ?? false { right += step; grew = true }
                    if !grew { break }
                    guard top >= following.lowerBound, bottom <= following.upperBound, left >= 0, right <= width,
                          start.0 - top <= limit, bottom - start.1 <= limit,
                          start.2 - left <= limit, right - start.3 <= limit else { return nil }
                }
                // Still mismatched at the limit: not a self-contained region.
                if mismatch(rows: (top - band)..<top, columns: left..<right) ?? true { return nil }
                if mismatch(rows: bottom..<(bottom + band), columns: left..<right) ?? true { return nil }
                // Anchored to content: matching plain background above and below
                // proves nothing about where the region belongs.
                guard hasDetail(rows: (top - 2 * band)..<top, columns: left..<right)
                        || hasDetail(rows: bottom..<(bottom + 2 * band), columns: left..<right) else { return nil }
                return CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
            // Grown to the whole video, a region can reach the pointer; it is
            // pasted from a later frame instead, once the page has moved on.
            let grown = pastes.compactMap { consistentRegion($0, following: followingRows) }
            let accepted = grown.filter { rect in !(pointer.map { rect.intersects($0) } ?? false) }
            for rect in accepted {
                guard let piece = frame.cropping(to: rect) else { continue }
                canvas.draw(piece, at: rect.offsetBy(dx: 0, dy: CGFloat(frameTop)))
            }
        }
        // Exact copies of content the pointer covered when it was appended.
        if frameTop >= 0 {
            for rect in patches {
                guard let piece = frame.cropping(to: rect) else { continue }
                canvas.draw(piece, at: rect.offsetBy(dx: 0, dy: CGFloat(frameTop)))
            }
        }
    }
}
