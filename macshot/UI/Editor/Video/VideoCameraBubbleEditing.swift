import CoreGraphics

/// Moving and resizing the camera bubble by hand. Rects are canvas pixels
/// from the top left. Pure, so the rules can be tested without a window.
nonisolated enum VideoCameraBubbleEditing {
    enum Corner: CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight

        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }

        func point(of rect: CGRect) -> CGPoint {
            CGPoint(x: isLeft ? rect.minX : rect.maxX, y: isTop ? rect.minY : rect.maxY)
        }
        var opposite: Corner {
            switch self {
            case .topLeft: return .bottomRight
            case .topRight: return .bottomLeft
            case .bottomLeft: return .topRight
            case .bottomRight: return .topLeft
            }
        }
    }

    /// Lines the bubble has caught on, drawn across the canvas.
    struct Guides: Equatable, Sendable {
        var x: CGFloat?
        var y: CGFloat?
    }

    /// What the nine positions of the Camera panel keep from the edges.
    static func margin(_ canvas: CGSize) -> CGFloat { min(canvas.width, canvas.height) * 0.035 }

    /// The bubble with its top left at `origin`: kept on the canvas, and
    /// caught by the edges, the margin and the centre when closer than
    /// `distance`.
    static func moved(_ rect: CGRect, to origin: CGPoint, canvas: CGSize, catching distance: CGFloat) -> (rect: CGRect, guides: Guides) {
        let margin = margin(canvas)
        let x = caught(origin.x, length: rect.width, total: canvas.width, margin: margin, distance: distance)
        let y = caught(origin.y, length: rect.height, total: canvas.height, margin: margin, distance: distance)
        return (CGRect(x: x.value, y: y.value, width: rect.width, height: rect.height), Guides(x: x.line, y: y.line))
    }

    private static func caught(_ value: CGFloat, length: CGFloat, total: CGFloat, margin: CGFloat,
                               distance: CGFloat) -> (value: CGFloat, line: CGFloat?) {
        // Negative when the bubble is wider than a tall canvas.
        let free = total - length
        let range = min(0, free)...max(0, free)
        let kept = min(max(value, range.lowerBound), range.upperBound)
        let stops: [(value: CGFloat, line: CGFloat)] = [(free / 2, total / 2), (margin, margin), (free - margin, total - margin),
                                                        (0, 0), (free, total)]
        let nearest = stops.filter { range.contains($0.value) && abs($0.value - kept) <= distance }
            .min { abs($0.value - kept) < abs($1.value - kept) }
        return nearest.map { ($0.value, $0.line) } ?? (kept, nil)
    }

    /// Drags a corner to `point`: the opposite corner stays, the proportions
    /// too, and the dragged sides catch on the edges and the margin.
    static func resized(_ rect: CGRect, corner: Corner, to point: CGPoint, heights: ClosedRange<CGFloat>, canvas: CGSize,
                        catching distance: CGFloat) -> (rect: CGRect, guides: Guides) {
        guard rect.width > 0, rect.height > 0 else { return (rect, Guides()) }
        let anchor = corner.opposite.point(of: rect)
        let aspect = rect.width / rect.height
        let signX: CGFloat = corner.isLeft ? -1 : 1, signY: CGFloat = corner.isTop ? -1 : 1
        // The dragged point's share of the diagonal.
        let along = ((point.x - anchor.x) * signX * aspect + (point.y - anchor.y) * signY) / (aspect * aspect + 1)
        // Up to the edges of the canvas, from where the opposite corner is.
        let roomX = corner.isLeft ? anchor.x : canvas.width - anchor.x, roomY = corner.isTop ? anchor.y : canvas.height - anchor.y
        let largest = max(heights.lowerBound, min(heights.upperBound, min(roomX / aspect, roomY)))
        var height = min(max(along, heights.lowerBound), largest)
        var guides = Guides()
        let margin = margin(canvas)
        let lines: [(height: CGFloat, guides: Guides)] = [margin, 0].flatMap { inset -> [(CGFloat, Guides)] in
            [((roomX - inset) / aspect, Guides(x: corner.isLeft ? inset : canvas.width - inset)),
             (roomY - inset, Guides(y: corner.isTop ? inset : canvas.height - inset))]
        }
        if let nearest = lines.filter({ (heights.lowerBound...largest + 0.001).contains($0.height) && abs($0.height - height) <= distance })
            .min(by: { abs($0.height - height) < abs($1.height - height) }) {
            height = min(nearest.height, largest)
            guides = nearest.guides
        }
        let size = CGSize(width: height * aspect, height: height)
        return (CGRect(x: corner.isLeft ? anchor.x - size.width : anchor.x, y: corner.isTop ? anchor.y - size.height : anchor.y,
                       width: size.width, height: size.height), guides)
    }

    /// Stores where the bubble was put: as one of the nine positions when it
    /// sits on one, which then keeps its margin in every aspect ratio.
    static func place(_ rect: CGRect, canvas: CGSize, in style: inout VideoCameraStyle) {
        style.followsRecording = false
        let margin = margin(canvas)
        let freeX = canvas.width - rect.width, freeY = canvas.height - rect.height
        for position in VideoOverlayPosition.allCases {
            let a = position.anchor
            if abs(margin + (freeX - 2 * margin) * a.x - rect.minX) < 0.5, abs(margin + (freeY - 2 * margin) * a.y - rect.minY) < 0.5 {
                style.position = position
                style.spot = nil
                return
            }
        }
        func share(_ value: CGFloat, of free: CGFloat) -> CGFloat { abs(free) < 0.5 ? 0.5 : min(max(value / free, 0), 1) }
        style.spot = CGPoint(x: share(rect.minX, of: freeX), y: share(rect.minY, of: freeY))
    }

    /// Back to where a new bubble is, or to where this one was while
    /// recording.
    static func reset(_ style: inout VideoCameraStyle, hasRecordedMoves: Bool) {
        let fresh = VideoCameraStyle()
        style.spot = nil
        style.position = fresh.position
        style.size = fresh.size
        style.followsRecording = hasRecordedMoves
    }

    /// Moves the picture inside the bubble along with the pointer.
    /// - Parameter picture: The whole picture as it lies behind the bubble.
    static func panned(_ focus: CGPoint, by delta: CGSize, picture: CGSize, bubble: CGSize, mirrored: Bool) -> CGPoint {
        let slackX = picture.width - bubble.width, slackY = picture.height - bubble.height
        var result = focus
        if slackX > 0.5 { result.x = min(max(focus.x - (mirrored ? -1 : 1) * delta.width / slackX, 0), 1) }
        if slackY > 0.5 { result.y = min(max(focus.y - delta.height / slackY, 0), 1) }
        return result
    }
}
