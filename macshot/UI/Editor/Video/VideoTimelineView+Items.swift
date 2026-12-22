import AppKit

/// What the timeline works out once when its items or its zoom change, and
/// only looks up afterwards: an hour-long take has hundreds of items, and the
/// pointer asks what is under it with every move.
final class VideoTimelineLookup {
    /// Made when it is first asked for; nil once the items have moved.
    fileprivate var index: VideoTimelineIndex?
    fileprivate var flags: [UUID: VideoMarkerFlags.Flag] = [:]
    fileprivate var nameWidths: [String: CGFloat] = [:]
}

// MARK: - Finding items

extension VideoTimelineView {

    /// Items got another place: after an edit, or at another zoom.
    func itemsMoved() {
        lookup.index = nil
        placeFlags()
        toolTipsChanged()
    }

    /// The items that touch a part of the timeline, in drawing order.
    func itemIndices(from left: CGFloat, to right: CGFloat) -> [Int] {
        guard right >= left else { return [] }
        let index = lookup.index ?? VideoTimelineIndex(items.map { item in
            let rect = itemRect(item)
            return (Double(rect.minX), Double(rect.maxX))
        })
        lookup.index = index
        return index.touching(Double(left)...Double(right))
    }

    /// The same around the pointer, the selected one first: its handles win
    /// over its neighbours.
    func itemIndices(near x: CGFloat) -> [Int] {
        let found = itemIndices(from: x - 8, to: x + 8), selection = document.selection
        return found.filter { items[$0].selection == selection } + found.filter { items[$0].selection != selection }
    }
}

// MARK: - Markers

extension VideoTimelineView {
    /// Flags stand below the ruler's times, so that both can be read.
    static let flagTop: CGFloat = 14, flagHeight: CGFloat = 14
    private static let flagFont = VideoEditorStyle.font(9.5, .semibold)

    private func placeFlags() {
        var widths: [String: CGFloat] = [:]
        var markers: [(id: UUID, x: CGFloat, name: CGFloat)] = []
        for item in items {
            guard case .marker(let id) = item.selection else { continue }
            let width = item.title.isEmpty ? 0 : lookup.nameWidths[item.title]
                ?? ceil((item.title as NSString).size(withAttributes: [.font: Self.flagFont]).width) + 10
            widths[item.title] = width
            markers.append((id, x(for: item.start), width))
        }
        markers.sort { $0.x < $1.x }
        lookup.nameWidths = widths
        let flags = VideoMarkerFlags.layout(markers.map { ($0.x, $0.name) }, end: x(for: document.duration) + Self.trailingInset - 2)
        lookup.flags = Dictionary(zip(markers.map(\.id), flags), uniquingKeysWith: { $1 })
    }

    func flagRect(of id: UUID, at time: Double) -> NSRect {
        let flag = lookup.flags[id] ?? VideoMarkerFlags.Flag(x: x(for: time) - VideoMarkerFlags.pole, width: VideoMarkerFlags.bare, showsName: false)
        return NSRect(x: flag.x, y: Self.flagTop, width: flag.width, height: Self.flagHeight)
    }

    /// A flag on the ruler, its pole at the marked moment.
    func drawMarker(_ item: Item, rect: NSRect, selected: Bool) {
        let color = selected ? NSColor.white : item.color
        color.withAlphaComponent(selected ? 0.9 : 0.75).setFill()
        NSRect(x: x(for: item.start) - VideoMarkerFlags.pole, y: rect.minY, width: 1.5, height: laneRect(.clip).minY - rect.minY)
            .fill(using: .sourceOver)
        color.withAlphaComponent(selected ? 1 : 0.9).setFill()
        NSBezierPath(roundedRect: rect, xRadius: min(3, rect.width / 2), yRadius: 3).fill()
        guard lookup.flags[item.selection.id]?.showsName == true else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (item.title as NSString).draw(in: NSRect(x: rect.minX + 5, y: rect.minY + 1, width: rect.width - 8, height: rect.height - 1), withAttributes: [
            .font: Self.flagFont, .foregroundColor: NSColor.black, .paragraphStyle: paragraph,
        ])
    }
}

// MARK: - Labels

extension VideoTimelineView {
    /// An item's words and symbol, measured.
    private struct Words {
        let symbol: NSImage?
        let title: NSAttributedString
        let subtitle: NSAttributedString?
        let titleSize: NSSize
        let label: VideoTimelineLabel

        /// Everything there is to say is there to read.
        var isComplete: Bool { (label.title ?? 0) >= titleSize.width && (subtitle == nil || label.showsSubtitle) }
    }

    private func words(on item: Item, width: CGFloat, selected: Bool) -> Words {
        let color = selected ? NSColor.white : NSColor.white.withAlphaComponent(0.9)
        let symbol = item.symbol.flatMap { VideoEditorStyle.symbol($0, size: 10, weight: .semibold) }?.tinted(color)
        let title = NSAttributedString(string: item.title, attributes: [.font: VideoEditorStyle.font(11, .semibold), .foregroundColor: color])
        let subtitle = item.subtitle.map {
            NSAttributedString(string: "  " + $0, attributes: [.font: VideoEditorStyle.font(10, .medium), .foregroundColor: color.withAlphaComponent(0.7)])
        }
        let size = title.size()
        // Handles take their part of a selected item.
        let label = VideoTimelineLabel.fit(in: width, symbol: symbol?.size.width, title: ceil(size.width),
                                           subtitle: subtitle.map { ceil($0.size().width) }, margin: selected && !item.isPoint ? 7 : 3)
        return Words(symbol: symbol, title: title, subtitle: subtitle, titleSize: NSSize(width: ceil(size.width), height: size.height), label: label)
    }

    /// The part of an item its label uses: it stays in view when the item
    /// begins left of the visible part.
    private func labelRect(in rect: NSRect) -> NSRect {
        let left = max(rect.minX, min(visibleRect.minX, rect.maxX - 60))
        return NSRect(x: left, y: rect.minY, width: rect.maxX - left, height: rect.height)
    }

    /// Whatever of an item's symbol, title and subtitle fits, and the handles
    /// of the selected one.
    func drawLabel(of item: Item, in rect: NSRect, selected: Bool) {
        if selected, !item.isPoint, rect.width >= 12 {
            for edgeX in [rect.minX + 3, rect.maxX - 5] {
                NSColor.white.setFill()
                NSBezierPath(roundedRect: NSRect(x: edgeX, y: rect.midY - 6, width: 2, height: 12), xRadius: 1, yRadius: 1).fill()
            }
        }
        // Nothing fits, and measuring hundreds of them takes a moment.
        guard rect.width >= 14 else { return }
        let area = labelRect(in: rect), words = words(on: item, width: area.width, selected: selected), label = words.label
        var x = area.minX + VideoTimelineLabel.leading
        if label.showsSymbol, let symbol = words.symbol {
            let size = symbol.size
            if label.title == nil { x = area.midX - size.width / 2 }
            symbol.draw(in: NSRect(x: x, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            x += size.width + VideoTimelineLabel.symbolGap
        }
        guard let width = label.title else { return }
        let text = NSMutableAttributedString(attributedString: words.title)
        var room = width
        if label.showsSubtitle, let subtitle = words.subtitle {
            text.append(subtitle)
            room += ceil(subtitle.size().width)
        }
        let height = text.size().height
        text.draw(with: NSRect(x: x, y: rect.midY - height / 2, width: room, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    func isReadable(_ item: Item, in rect: NSRect) -> Bool {
        switch item.selection {
        case .marker(let id): return lookup.flags[id].map { $0.showsName && $0.width >= lookup.nameWidths[item.title] ?? 0 } ?? false
        case .insert: return rect.width < VideoInsertBlocks.widths.upperBound
        default: return rect.width >= 14 && words(on: item, width: labelRect(in: rect).width, selected: false).isComplete
        }
    }
}

// MARK: - Tooltips

extension VideoTimelineView: NSViewToolTipOwner {
    /// An item that has no room for its words says them when the pointer rests
    /// on it. The tooltips are placed once the timeline has come to rest: call
    /// this when what is on screen changed.
    func toolTipsChanged() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(placeToolTips), object: nil)
        guard superview != nil else { return }
        perform(#selector(placeToolTips), with: nil, afterDelay: 0.25)
    }

    func removeToolTips() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(placeToolTips), object: nil)
        removeAllToolTips()
    }

    @objc func placeToolTips() {
        removeAllToolTips()
        for index in itemIndices(from: visibleRect.minX, to: visibleRect.maxX) {
            let rect = itemRect(items[index])
            if !isReadable(items[index], in: rect) { addToolTip(rect, owner: self, userData: nil) }
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        itemIndices(near: point.x).first { itemRect(items[$0]).contains(point) }.map { toolTip(for: items[$0]) } ?? ""
    }

    func toolTip(for item: Item) -> String {
        let kind: String?
        switch item.selection {
        case .zoom: kind = L("Zoom")
        case .speed: kind = L("Speed")
        case .freeze: kind = L("Freeze Frame")
        case .marker: kind = item.title.isEmpty ? L("Timeline Marker") : nil
        case .cut, .text, .censor, .annotation, .overlay, .insert, .audio, .cameraLayout, .caption: kind = nil
        }
        let name = [kind, item.title.isEmpty ? nil : item.title].compactMap { $0 }.joined(separator: " ")
        return [name, item.subtitle].compactMap { $0 }.joined(separator: " · ")
    }
}
