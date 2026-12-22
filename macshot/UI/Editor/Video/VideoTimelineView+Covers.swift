import AppKit

/// Covers on the timeline. A search can add dozens that are there at the same
/// time: those share one bar, or the lane would be taller than the window.
extension VideoTimelineView {

    static func coverItems(_ covers: [VideoCensorSegment], selected: VideoSelection?) -> [Item] {
        var items: [Item] = [], groups: [(id: UUID, covers: [VideoCensorSegment])] = []
        for cover in covers {
            // The selected one has a bar to itself, so that its edges can be dragged.
            guard let group = cover.group, selected != .censor(cover.id) else {
                items.append(item(for: cover))
                continue
            }
            if let index = groups.firstIndex(where: { $0.id == group }) { groups[index].covers.append(cover) } else { groups.append((group, [cover])) }
        }
        for group in groups {
            var together: [VideoCensorSegment] = [], end = -Double.infinity
            func close() {
                if together.count == 1 { items.append(item(for: together[0])) } else if !together.isEmpty { items.append(bar(for: together)) }
                together = []
            }
            for cover in group.covers.sorted(by: { $0.startTime < $1.startTime }) {
                if cover.startTime >= end { close() }
                together.append(cover)
                end = max(end, cover.endTime)
            }
            close()
        }
        return items
    }

    private static func item(for cover: VideoCensorSegment) -> Item {
        let unsure = cover.unsure
        return Item(selection: .censor(cover.id), lane: .overlays, row: 0, start: cover.startTime, end: cover.endTime, title: cover.title,
                    subtitle: cover.path != nil && cover.finding == nil ? L("Follow") : nil, color: VideoEditorStyle.censor,
                    symbol: unsure.isEmpty ? "eye.slash" : "exclamationmark.triangle.fill", unsure: unsure, staysInPlace: cover.path != nil)
    }

    private static func bar(for covers: [VideoCensorSegment]) -> Item {
        let unsure = covers.flatMap(\.unsure)
        return Item(selection: .censor(covers[0].id), lane: .overlays, row: 0, start: covers[0].startTime, end: covers.map(\.endTime).max() ?? covers[0].endTime,
                    title: String(format: L("%d covers"), covers.count), color: VideoEditorStyle.censor,
                    symbol: unsure.isEmpty ? "eye.slash" : "exclamationmark.triangle.fill", folded: covers.map(\.id), unsure: unsure, staysInPlace: true)
    }

    /// Selects the cover a click at `time` means. On a bar that several share,
    /// one click after the other goes through them from top to bottom.
    func selectCover(in item: Item, at time: Double) {
        guard !item.folded.isEmpty else { return document.select(item.selection) }
        let group = document.project.censors.first { $0.id == item.folded[0] }?.group
        let there = document.project.censors.filter { $0.group == group && $0.startTime <= time && time <= $0.endTime }
            .sorted { a, b in
                let first = a.spot(at: time), second = b.spot(at: time)
                return abs(first.midY - second.midY) > 0.005 ? first.midY < second.midY : first.minX < second.minX
            }
        guard !there.isEmpty else { return document.select(item.selection) }
        let current = there.firstIndex { document.selection == .censor($0.id) }
        document.select(.censor(there[current.map { ($0 + 1) % there.count } ?? there.firstIndex { !$0.unsure.isEmpty } ?? 0].id))
    }

    /// Marks the stretches the user should look at.
    func drawUnsure(_ item: Item, in rect: NSRect) {
        guard !item.unsure.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        for range in item.unsure {
            let left = max(rect.minX, x(for: range.lowerBound)), right = min(rect.maxX, x(for: range.upperBound))
            guard right > rect.minX, left < rect.maxX else { continue }
            // Long recordings make a short stretch thinner than a line.
            let part = NSRect(x: min(left, rect.maxX - 3), y: rect.minY, width: max(3, right - left), height: rect.height)
            VideoEditorStyle.marker.withAlphaComponent(0.45).setFill()
            NSBezierPath(rect: part).fill()
            Self.hatch(part, color: NSColor(white: 0, alpha: 0.35))
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

extension VideoCensorSegment {
    /// What it hides, when a search has found it, else how.
    var title: String {
        if let kind = finding.flatMap(SensitiveTextDetector.Kind.init) { return kind.title }
        switch style {
        case .blur: return L("Blur")
        case .pixelate: return L("Pixelate")
        case .solid: return L("Solid")
        }
    }
}
