import AppKit

/// The sides of a pin that a drag pulls at. None of them: the drag moves it.
nonisolated struct PinEdges: OptionSet, Hashable {
    let rawValue: UInt

    // The values of NSCursor.FrameResizePosition.
    static let top = PinEdges(rawValue: 1 << 0)
    static let left = PinEdges(rawValue: 1 << 1)
    static let bottom = PinEdges(rawValue: 1 << 2)
    static let right = PinEdges(rawValue: 1 << 3)

    init(rawValue: UInt) { self.rawValue = rawValue }

    /// The sides that a press at `point` takes hold of, on a pin that fills
    /// `box`. A small pin keeps at least half of its width and height for
    /// moving it.
    init(at point: NSPoint, of box: NSRect) {
        self = []
        // Around a captured window with its own shadow there is a bit of room
        // outside the edge too, as on a real window.
        guard box.insetBy(dx: -4, dy: -4).contains(point) else { return }
        let fromSide = min(point.x - box.minX, box.maxX - point.x), side = box.width / 4
        let fromEnd = min(point.y - box.minY, box.maxY - point.y), end = box.height / 4
        let isOnSide = fromSide < min(8, side), isOnEnd = fromEnd < min(8, end)
        guard isOnSide || isOnEnd else { return }
        // The last bit of an edge belongs to the corner, which is hard to hit
        // otherwise.
        if fromSide < min(isOnEnd ? 16 : 8, side) { insert(point.x < box.midX ? .left : .right) }
        if fromEnd < min(isOnSide ? 16 : 8, end) { insert(point.y < box.midY ? .bottom : .top) }
    }
}

/// Where a pin is on the screen, and how large. This is kept apart from the
/// window's frame, which is always in whole points: a zoom is made of many
/// small steps, and rounding every one of them would add up.
nonisolated struct PinGeometry: Equatable {
    /// How much of a pin always stays on a display, in points.
    static let reach: CGFloat = 40

    /// The picture, in points. At 100 % each has its own point on the screen.
    let imageSize: NSSize
    /// What the user sees as the pin, in the picture's points: all of it, or
    /// the window in it if it was captured with its own shadow.
    let content: NSRect
    let scales: ClosedRange<CGFloat>
    private(set) var scale: CGFloat
    private(set) var origin: NSPoint

    /// - Parameter frame: Where the picture is on the screen when it is pinned.
    init(imageSize: NSSize, content: NSRect? = nil, frame: NSRect) {
        self.imageSize = NSSize(width: max(1, imageSize.width), height: max(1, imageSize.height))
        self.content = content ?? NSRect(origin: .zero, size: self.imageSize)
        scale = frame.width > 0 ? frame.width / self.imageSize.width : 1
        origin = frame.origin

        // Small enough to get out of the way, large enough to be taken hold of.
        let smallest = max(0.1, Self.reach / max(self.content.width, self.content.height),
                           10 / min(self.content.width, self.content.height))
        // Memory grows with the square of the size, so a large picture isn't
        // enlarged much. Its own size it can always have, up to what a window
        // on a Retina display can hold (16,384 pixels a side).
        let longest = max(self.imageSize.width, self.imageSize.height)
        let largest = min(5, 8_000 / longest, max(1, 6_000 / longest))
        scales = min(smallest, 1, scale, largest)...max(largest, scale)
    }

    var size: NSSize { NSSize(width: imageSize.width * scale, height: imageSize.height * scale) }
    var frame: NSRect { NSRect(origin: origin, size: size) }

    /// The window that has the whole picture in it.
    var windowFrame: NSRect { frame.integral }

    /// `content`, on the screen.
    var contentFrame: NSRect {
        NSRect(x: origin.x + content.minX * scale, y: origin.y + content.minY * scale,
               width: content.width * scale, height: content.height * scale)
    }

    var percent: Int { Int((scale * 100).rounded()) }

    // MARK: - Changing it

    /// As large as asked for, or as the limits allow. What is at `anchor`, a
    /// point on the screen, stays there.
    func scaled(to target: CGFloat, around anchor: NSPoint) -> PinGeometry {
        var scaled = self
        scaled.scale = min(scales.upperBound, max(scales.lowerBound, target))
        let ratio = scaled.scale / scale
        scaled.origin = NSPoint(x: anchor.x + (origin.x - anchor.x) * ratio,
                                y: anchor.y + (origin.y - anchor.y) * ratio)
        // At its own size the picture is sharp only if its pixels are where
        // the screen's are.
        return scaled.scale == 1 ? scaled.moved(by: .zero) : scaled
    }

    /// 100 %, in the same place if that keeps it on the display.
    func atActualSize(on displays: [NSRect]) -> PinGeometry {
        let box = contentFrame
        return scaled(to: 1, around: NSPoint(x: box.midX, y: box.midY)).inside(displays)
    }

    /// Where and how large it was in an earlier run of macshot, within the
    /// limits. `self` is how it would open now.
    func restored(origin: NSPoint, scale: CGFloat) -> PinGeometry {
        let limit = SavedCaptureValidation.maximumCoordinate
        guard abs(origin.x) <= limit, abs(origin.y) <= limit, scale > 0 else { return self }
        var restored = scaled(to: scale, around: self.origin)
        restored.origin = origin
        return restored
    }

    func moved(by offset: NSPoint) -> PinGeometry {
        var moved = self
        moved.origin = NSPoint(x: (origin.x + offset.x).rounded(), y: (origin.y + offset.y).rounded())
        return moved
    }

    /// Pulled at `edges` by `offset`, with its shape kept. The opposite corner
    /// stays where it is. For a single edge that is the upper or the left one
    /// at the other side.
    func resized(_ edges: PinEdges, by offset: NSPoint) -> PinGeometry {
        let box = contentFrame
        let dx = edges.contains(.right) ? offset.x : edges.contains(.left) ? -offset.x : 0
        let dy = edges.contains(.top) ? offset.y : edges.contains(.bottom) ? -offset.y : 0
        let isCorner = !edges.isDisjoint(with: [.left, .right]) && !edges.isDisjoint(with: [.top, .bottom])
        let growth = isCorner
            // As far as the pointer went along the diagonal.
            ? (dx * box.width + dy * box.height) / (box.width * box.width + box.height * box.height)
            : dx / box.width + dy / box.height
        var target = scale * (1 + growth)
        // What reads 100 % is 100 %: a pixel more or less would only blur it.
        if abs(target - 1) < 0.005 { target = 1 }
        return scaled(to: target, around: NSPoint(x: edges.contains(.left) ? box.maxX : box.minX,
                                                  y: edges.contains(.top) ? box.minY : box.maxY))
    }

    // MARK: - Staying on a display

    /// Moved as little as possible, so that enough of it to take hold of is on
    /// one of `displays`: what the menu bar and the Dock leave free of them.
    func withinReach(on displays: [NSRect]) -> PinGeometry {
        let box = contentFrame
        let width = min(Self.reach, box.width), height = min(Self.reach, box.height)
        let offsets = displays.map { display in
            NSPoint(x: max(display.minX + width - box.maxX, min(0, display.maxX - width - box.minX)),
                    y: max(display.minY + height - box.maxY, min(0, display.maxY - height - box.minY)))
        }
        guard let offset = offsets.min(by: { hypot($0.x, $0.y) < hypot($1.x, $1.y) }), offset != .zero else { return self }
        var moved = self
        // Away from zero is further onto the display.
        moved.origin.x += offset.x.rounded(.awayFromZero)
        moved.origin.y += offset.y.rounded(.awayFromZero)
        return moved
    }

    /// Moved until all of it is on the display it is on, or nearest to. A pin
    /// larger than the display covers it. For a change that nobody makes with
    /// the pointer: a display that is gone, 100 %, the next launch.
    func inside(_ displays: [NSRect]) -> PinGeometry {
        guard let display = display(among: displays) else { return self }
        let box = contentFrame
        func offset(_ low: CGFloat, _ high: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
            let toStart = from - low, toEnd = to - high
            return max(min(toStart, toEnd), min(0, max(toStart, toEnd)))
        }
        return moved(by: NSPoint(x: offset(box.minX, box.maxX, display.minX, display.maxX),
                                 y: offset(box.minY, box.maxY, display.minY, display.maxY)))
    }

    /// The part of the pin that can be seen, on the display that shows most of
    /// it. Its controls go here, so they can be reached wherever the pin is.
    func visiblePart(on displays: [NSRect]) -> NSRect {
        let box = contentFrame
        let part = display(among: displays)?.intersection(box) ?? box
        return part.isEmpty ? box : part
    }

    /// The display that shows most of the pin, or is nearest to it.
    func display(among displays: [NSRect]) -> NSRect? {
        let box = contentFrame
        func area(_ display: NSRect) -> CGFloat {
            let shared = display.intersection(box)
            return shared.width * shared.height
        }
        func distance(_ display: NSRect) -> CGFloat {
            hypot(max(display.minX - box.midX, 0, box.midX - display.maxX),
                  max(display.minY - box.midY, 0, box.midY - display.maxY))
        }
        return displays.max { (area($0), -distance($0)) < (area($1), -distance($1)) }
    }
}
