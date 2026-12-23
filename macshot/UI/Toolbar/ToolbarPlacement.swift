import Foundation
import CoreGraphics

/// Where a toolbar strip can go. Pure: the strips sit in the overlay of a
/// display, or in the area of an editor window below its top bar.
nonisolated enum ToolbarPlacement {
    /// Free space between a strip and the edges of its area, or the notch.
    static let margin: CGFloat = 4
    /// Free space between the tool strip and its options row.
    static let optionsGap: CGFloat = 2

    /// The tool strip with its options row, or the action strip alone.
    struct Group: Equatable {
        var bar: NSRect
        /// `.zero` when there is no options row.
        var options: NSRect = .zero
        var optionsAbove = false
    }

    /// The place closest to where the user holds a strip. The whole strip
    /// stays inside `bounds` and clear of `obstructions` (the notch). The
    /// options row keeps its usual side of the strip, or takes the other one
    /// where it would not fit, so a strip can go right to the edge.
    ///
    /// - Parameter topLeft: The corner of the strip that has the grip.
    static func group(barAt topLeft: NSPoint, barSize: NSSize, optionsSize: NSSize = .zero,
                      optionsAbove: Bool = false, bounds: NSRect, obstructions: [NSRect] = []) -> Group {
        let safe = bounds.insetBy(dx: margin, dy: margin)
        let blocked = obstructions.map { $0.insetBy(dx: -margin, dy: -margin) }
        // In a window smaller than the strip, the end with the grip stays inside.
        var bar = NSRect(x: max(safe.minX, min(topLeft.x, safe.maxX - barSize.width)),
                         y: min(safe.maxY - barSize.height, max(topLeft.y - barSize.height, safe.minY)),
                         width: barSize.width, height: barSize.height)
        for area in blocked where bar.intersects(area) {
            bar.origin.y = area.minY - bar.height
        }
        guard optionsSize.width > 0, optionsSize.height > 0 else {
            return Group(bar: bar, optionsAbove: optionsAbove)
        }
        func options(above: Bool) -> NSRect {
            optionsFrame(size: optionsSize, bar: bar, above: above, bounds: bounds)
        }
        func fits(_ row: NSRect) -> Bool {
            row.minY >= safe.minY && row.maxY <= safe.maxY && !blocked.contains { $0.intersects(row) }
        }
        let usesOtherSide = !fits(options(above: optionsAbove)) && fits(options(above: !optionsAbove))
        let above = usesOtherSide ? !optionsAbove : optionsAbove
        return Group(bar: bar, options: options(above: above), optionsAbove: above)
    }

    /// The options row, centered on the tool strip as far as the edges allow.
    static func optionsFrame(size: NSSize, bar: NSRect, above: Bool, bounds: NSRect) -> NSRect {
        NSRect(x: max(bounds.minX + margin, min(bar.midX - size.width / 2, bounds.maxX - margin - size.width)),
               y: above ? bar.maxY + optionsGap : bar.minY - optionsGap - size.height,
               width: size.width, height: size.height)
    }

    /// Where a strip belongs after its editor window changed size. In the
    /// outer thirds of the window it keeps its distance to that edge, between
    /// them its distance to the middle.
    static func topLeft(_ topLeft: NSPoint, barSize: NSSize, afterResizing old: NSSize, to new: NSSize) -> NSPoint {
        func shift(_ middle: CGFloat, _ old: CGFloat, _ new: CGFloat) -> CGFloat {
            guard old > 0, middle > old / 3 else { return 0 }
            return middle < old * 2 / 3 ? (new - old) / 2 : new - old
        }
        return NSPoint(x: topLeft.x + shift(topLeft.x + barSize.width / 2, old.width, new.width),
                       y: topLeft.y + shift(topLeft.y - barSize.height / 2, old.height, new.height))
    }

    /// Where the tooltip of `item` in a strip goes: above the tool strip, to
    /// the left of the action strip, or on the other side where there is no
    /// room. `strip` includes the options row if the tooltip can't cover it.
    static func tooltipFrame(size: NSSize, item: NSRect, strip: NSRect, isVertical: Bool,
                             bounds: NSRect, obstructions: [NSRect] = []) -> NSRect {
        let safe = bounds.insetBy(dx: 2, dy: 2)
        let sides = isVertical
            ? [strip.minX - 2 - size.width, strip.maxX + 2].map { NSPoint(x: $0, y: item.midY - size.height / 2) }
            : [strip.maxY + 4, strip.minY - 4 - size.height].map { NSPoint(x: item.midX - size.width / 2, y: $0) }
        let frames = sides.map { side in
            NSRect(x: max(safe.minX, min(side.x, safe.maxX - size.width)),
                   y: max(safe.minY, min(side.y, safe.maxY - size.height)),
                   width: size.width, height: size.height)
        }
        return frames.first { frame in
            !frame.intersects(strip) && !obstructions.contains { $0.intersects(frame) }
        } ?? frames[0]
    }
}
