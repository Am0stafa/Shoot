import AppKit

/// Where the blocks of the inserts stand in the edits lane. An insert uses no
/// recording time, so a bar as long as it plays would cover the recording
/// that follows: its block has a size of its own and only starts at its moment.
enum VideoInsertBlocks {
    struct Block: Equatable {
        var x: CGFloat
        var width: CGFloat
        var row: Int
    }

    static let widths: ClosedRange<CGFloat> = 56...150
    static let gap: CGFloat = 2

    /// Blocks of one moment stand side by side in playing order, the first at
    /// the moment itself. A row that would pass the end of the timeline moves
    /// left until it fits, one too long for the timeline continues on another
    /// row, and each goes to the first row where it covers nothing.
    /// - Parameter moments: By time: the place of each and the widths of its blocks.
    /// - Parameter taken: What the first row shows already: cuts, speed, freezes.
    static func layout(_ moments: [(x: CGFloat, widths: [CGFloat])], taken: [ClosedRange<CGFloat>],
                       in span: ClosedRange<CGFloat>) -> [[Block]] {
        var rows = [taken]
        return moments.map { moment in
            var blocks: [Block] = []
            var first = 0
            var rest = moment.widths[...]
            while !rest.isEmpty {
                var line: [CGFloat] = [], length: CGFloat = 0
                while let width = rest.first, line.isEmpty || length + gap + width <= span.upperBound - span.lowerBound {
                    length += line.isEmpty ? width : gap + width
                    line.append(width)
                    rest.removeFirst()
                }
                var x = max(span.lowerBound, min(moment.x, span.upperBound - length))
                let covers = x...(x + length)
                var row = first
                while row < rows.count, rows[row].contains(where: { $0.lowerBound < covers.upperBound && covers.lowerBound < $0.upperBound }) {
                    row += 1
                }
                if row == rows.count { rows.append([]) }
                rows[row].append(covers)
                for width in line {
                    blocks.append(Block(x: x, width: width, row: row))
                    x += width + gap
                }
                // The next line of the same moment reads on below this one.
                first = row + 1
            }
            return blocks
        }
    }
}

/// What the timeline remembers about its inserts between two draws.
final class VideoTimelineInserts {
    var blocks: [UUID: VideoInsertBlocks.Block] = [:]
    /// Inserts that sat on the trim edge being dragged when the drag began.
    var carried: [UUID] = []
    /// The playhead inside an insert, where the timeline's own stands still.
    let position = CALayer()
    /// Files being dragged over the timeline, and what shows where they land.
    var dropped = VideoDroppedFiles([])
    let dropLine = CALayer(), dropLane = CALayer()

    init() {
        position.backgroundColor = NSColor.white.cgColor
        position.cornerRadius = 1.5
        position.zPosition = 9
        dropLine.cornerRadius = 1.5
        dropLine.zPosition = 12
        dropLane.cornerRadius = 7
        dropLane.borderWidth = 1
        dropLane.zPosition = 8
        for layer in [position, dropLine, dropLane] { layer.isHidden = true }
    }
}

/// A drag that began on an insert's block.
struct VideoInsertDrag {
    enum Part { case body, end, scrubber }
    let id: UUID
    let part: Part
    /// Where the mouse went down, and what the insert was then.
    let grab: CGFloat
    let time: Double
    let duration: Double
    var moved = false
}

extension VideoTimelineView {
    /// Height of the strip along the bottom of a block that shows how far the
    /// insert has played, and scrubs through it.
    private static let scrubberHeight: CGFloat = 8
    private static let blockInset: CGFloat = 7
    /// The icon's box, and where the title starts after it.
    private static let iconWidth: CGFloat = 13, iconRoom: CGFloat = 17

    // MARK: Layout

    /// Gives every insert among `items` its block and its row, and returns
    /// how many rows the edits lane needs.
    func placeInserts(in items: inout [Item]) -> Int {
        let project = document.project
        inserts.blocks.removeAll(keepingCapacity: true)
        guard !project.inserts.isEmpty else { return 1 }
        // Together with those a rounding error away, as they play.
        let numbered = project.inserts.enumerated().map { (order: $0.offset, insert: $0.element) }
        var moments: [(time: Double, inserts: [(order: Int, insert: VideoInsertSegment)])] = []
        for entry in numbered.sorted(by: { ($0.insert.atTime, $0.order) < ($1.insert.atTime, $1.order) }) {
            if let last = moments.last, entry.insert.atTime - last.time <= VideoInsertPlan.sameMoment {
                moments[moments.count - 1].inserts.append(entry)
            } else {
                moments.append((entry.insert.atTime, [entry]))
            }
        }
        let taken = items.filter { item in
            switch item.selection {
            case .cut, .speed, .freeze: return true
            default: return false
            }
        }.map { item in let rect = itemRect(item); return rect.minX...rect.maxX }
        let playing = moments.map { moment in moment.inserts.sorted { $0.order < $1.order }.map(\.insert) }
        let blocks = VideoInsertBlocks.layout(zip(moments, playing).map { (x(for: $0.time), $1.map(blockWidth(of:))) }, taken: taken,
                                              in: Self.leadingInset...max(Self.leadingInset + VideoInsertBlocks.widths.upperBound, x(for: document.duration)))
        for (group, places) in zip(playing, blocks) {
            for (insert, block) in zip(group, places) { inserts.blocks[insert.id] = block }
        }
        for index in items.indices {
            if case .insert(let id) = items[index].selection, let block = inserts.blocks[id] { items[index].row = block.row }
        }
        return (inserts.blocks.values.map(\.row).max() ?? 0) + 1
    }

    private func blockWidth(of insert: VideoInsertSegment) -> CGFloat {
        let title = (Self.title(of: insert) as NSString).size(withAttributes: [.font: Self.blockTitleFont]).width
        let length = (Self.lengthLabel(insert.duration) as NSString).size(withAttributes: [.font: Self.blockLengthFont]).width
        let width = ceil(Self.blockInset + Self.iconRoom + title + 6 + length + Self.blockInset + 3)
        return min(max(width, VideoInsertBlocks.widths.lowerBound), VideoInsertBlocks.widths.upperBound)
    }

    func insertBlock(_ selection: VideoSelection, in lane: NSRect) -> NSRect? {
        guard case .insert(let id) = selection, let block = inserts.blocks[id] else { return nil }
        return NSRect(x: block.x, y: lane.minY + 2, width: block.width, height: lane.height - 4)
    }

    private func blockRect(of id: UUID) -> NSRect? {
        inserts.blocks[id].flatMap { insertBlock(.insert(id), in: laneRect(.edits, row: $0.row)) }
    }

    /// How long an insert plays: "3.0s", from a minute on "1:15".
    static func lengthLabel(_ seconds: Double) -> String {
        guard seconds >= 59.95 else { return String(format: "%.1fs", seconds) }
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    // MARK: Drawing

    private static let blockTitleFont = VideoEditorStyle.font(11, .semibold)
    private static var blockLengthFont: NSFont { VideoEditorStyle.mono(10) }

    /// The moment each insert plays at, from the footage down to its block.
    func drawInsertPoles(_ dirty: NSRect) {
        let project = document.project
        for insert in project.inserts {
            guard let block = blockRect(of: insert.id) else { continue }
            let pole = NSRect(x: x(for: insert.atTime) - 1, y: laneRect(.clip).minY, width: 2, height: block.maxY - laneRect(.clip).minY)
            guard pole.intersects(dirty) else { continue }
            let plays = VideoInsertPlan.plays(atTime: insert.atTime, trimStart: project.trimStart, trimEnd: project.trimEnd)
            VideoEditorStyle.insert.withAlphaComponent(plays ? 0.95 : 0.4).setFill()
            pole.fill(using: .sourceOver)
        }
    }

    func drawInsert(_ item: Item, rect: NSRect, selected: Bool) {
        guard case .insert(let id) = item.selection,
              let insert = document.project.inserts.first(where: { $0.id == id }) else { return }
        let project = document.project
        // Outside the trim it isn't played, like the footage around it.
        let strength: CGFloat = VideoInsertPlan.plays(atTime: insert.atTime, trimStart: project.trimStart, trimEnd: project.trimEnd) ? 1 : 0.45
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        // Nothing of the lane or a pole behind it shows through.
        VideoEditorStyle.panel.setFill()
        shape.fill()
        item.color.withAlphaComponent((selected ? 0.92 : 0.34) * strength).setFill()
        shape.fill()
        (selected ? NSColor.white.withAlphaComponent(0.9) : item.color.withAlphaComponent(0.85 * strength)).setStroke()
        shape.lineWidth = selected ? 1.5 : 1
        shape.stroke()

        let text = NSColor.white.withAlphaComponent((selected ? 1 : 0.9) * strength)
        let line = NSRect(x: rect.minX + Self.blockInset, y: rect.minY + 3, width: rect.width - 2 * Self.blockInset - 3, height: 14)
        let missing = delegate?.timeline(self, canShow: insert) == false
        var left = line.minX
        if let symbol = VideoEditorStyle.symbol(missing ? "exclamationmark.triangle.fill" : item.symbol ?? "film", size: 10, weight: .semibold) {
            let icon = symbol.tinted(missing ? VideoEditorStyle.text : text)
            let scale = min(1, Self.iconWidth / icon.size.width), width = icon.size.width * scale, height = icon.size.height * scale
            icon.draw(in: NSRect(x: left + (Self.iconWidth - width) / 2, y: line.midY - height / 2, width: width, height: height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            left += Self.iconRoom
        }
        let length = NSAttributedString(string: Self.lengthLabel(insert.duration), attributes: [
            .font: Self.blockLengthFont, .foregroundColor: text.withAlphaComponent(text.alphaComponent * 0.8)])
        let size = length.size()
        length.draw(at: NSPoint(x: line.maxX - size.width, y: line.midY - size.height / 2))
        let paragraph = NSMutableParagraphStyle()
        // A file's name says what it is at both ends, a title in its first words.
        paragraph.lineBreakMode = insert.kind == .card ? .byTruncatingTail : .byTruncatingMiddle
        let title = NSAttributedString(string: item.title, attributes: [
            .font: Self.blockTitleFont, .foregroundColor: text, .paragraphStyle: paragraph])
        let room = line.maxX - size.width - 6 - left
        if room > 10 {
            title.draw(with: NSRect(x: left, y: line.midY - title.size().height / 2, width: room, height: title.size().height),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        NSColor.white.withAlphaComponent((selected ? 0.4 : 0.22) * strength).setFill()
        NSBezierPath(roundedRect: scrubber(in: rect), xRadius: 1, yRadius: 1).fill()
        if selected {
            NSColor.white.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.maxX - 5, y: rect.midY - 6, width: 2, height: 12), xRadius: 1, yRadius: 1).fill()
        }
    }

    /// The line a position inside the insert is shown on.
    private func scrubber(in block: NSRect) -> NSRect {
        NSRect(x: block.minX + Self.blockInset, y: block.maxY - 6, width: block.width - 2 * Self.blockInset - 3, height: 2)
    }

    /// Follows the playhead while it is inside an insert.
    func updateInsertPosition() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let moment = delegate?.timelineCurrentInsert(self), let block = blockRect(of: moment.id),
              let insert = document.project.inserts.first(where: { $0.id == moment.id }), insert.duration > 0 else {
            inserts.position.isHidden = true
            return
        }
        let line = scrubber(in: block)
        let fraction = min(1, max(0, moment.offset / insert.duration))
        inserts.position.isHidden = false
        inserts.position.frame = CGRect(x: line.minX + line.width * fraction - 1.5, y: line.midY - 5, width: 3, height: 10)
    }

    // MARK: Mouse

    /// The insert whose scrubber is at a point, and the moment of it there.
    private func scrubbed(at p: NSPoint) -> VideoTimelineMapping.InsertMoment? {
        for insert in document.project.inserts {
            guard let block = blockRect(of: insert.id), block.contains(p), p.y >= block.maxY - Self.scrubberHeight,
                  p.x < block.maxX - 6 else { continue }
            return .init(id: insert.id, offset: offset(at: p, in: block, of: insert))
        }
        return nil
    }

    private func offset(at p: NSPoint, in block: NSRect, of insert: VideoInsertSegment) -> Double {
        let line = scrubber(in: block)
        return Double(min(1, max(0, (p.x - line.minX) / max(line.width, 1)))) * insert.duration
    }

    /// Scrubbing the recording also goes through an insert it is dragged over.
    func scrubInsert(at p: NSPoint) -> Bool {
        for insert in document.project.inserts {
            guard let block = blockRect(of: insert.id), block.contains(p) else { continue }
            delegate?.timeline(self, show: .init(id: insert.id, offset: offset(at: p, in: block, of: insert)))
            return true
        }
        return false
    }

    func insertCursor(at p: NSPoint) -> NSCursor? { scrubbed(at: p) == nil ? nil : .pointingHand }

    func insertDrag(_ id: UUID, edge: Edge, at p: NSPoint) -> VideoInsertDrag? {
        guard let insert = document.project.inserts.first(where: { $0.id == id }) else { return nil }
        return VideoInsertDrag(id: id, part: scrubbed(at: p) != nil ? .scrubber : edge == .end ? .end : .body,
                               grab: p.x, time: insert.atTime, duration: insert.duration)
    }

    /// Shows the insert whose block was pressed, unless it is on screen already.
    func showGrabbedInsert(_ drag: VideoInsertDrag, at p: NSPoint) {
        if let position = scrubbed(at: p) { delegate?.timeline(self, show: position) }
        else if delegate?.timelineCurrentInsert(self)?.id != drag.id, let insert = document.project.inserts.first(where: { $0.id == drag.id }) {
            showWhole(insert)
        }
    }

    func dragInsert(_ drag: inout VideoInsertDrag, to p: NSPoint) {
        guard let insert = document.project.inserts.first(where: { $0.id == drag.id }) else { return }
        drag.moved = drag.moved || abs(p.x - drag.grab) > 3
        switch drag.part {
        case .scrubber:
            guard let block = blockRect(of: drag.id) else { return }
            delegate?.timeline(self, show: .init(id: drag.id, offset: offset(at: p, in: block, of: insert)))
        case .end:
            guard drag.moved else { return }
            let id = drag.id, length = drag.duration + Double(p.x - drag.grab) * secondsPerPoint(length: drag.duration)
            document.edit(Self.dragChange(for: .insert(id))) { p in p.inserts.first { $0.id == id }?.setLength(length) }
            delegate?.timeline(self, show: .init(id: id, offset: VideoInsertPlan.lastWholePicture(of: insert, in: document.project)))
        case .body:
            guard drag.moved else { return }
            let project = document.project
            let wanted = drag.time + time(for: p.x) - time(for: drag.grab)
            // Never snaps to the playhead, which this drag takes along.
            let moment = min(max(project.trimStart, snap(wanted, excluding: .insert(drag.id), toPlayhead: false)), project.trimEnd)
            if insert.atTime != moment {
                let id = drag.id
                document.edit(Self.dragChange(for: .insert(id))) { p in p.inserts.first { $0.id == id }?.atTime = moment }
            }
            // What the insert would come before, to choose the place by.
            delegate?.timeline(self, showRecordingAt: moment)
        }
    }

    /// A block's width says nothing about the insert's length, so its end
    /// moves by feel: finer for a short one, and never coarser than the
    /// timeline around it.
    private func secondsPerPoint(length: Double) -> Double {
        min(1 / Double(effectivePointsPerSecond), max(0.05, length / 300))
    }

    func endInsertDrag(_ drag: VideoInsertDrag) {
        guard drag.part == .body, drag.moved, let insert = document.project.inserts.first(where: { $0.id == drag.id }) else { return }
        showWhole(insert)
    }

    private func showWhole(_ insert: VideoInsertSegment) {
        delegate?.timeline(self, show: .init(id: insert.id, offset: VideoInsertPlan.firstWholePicture(of: insert)))
    }

    // MARK: Trim edges

    /// Notes which inserts sit on a trim edge as it is grabbed: only those
    /// move with it, not the ones it passes on the way.
    func beginTrimDrag(at edge: Double) { inserts.carried = VideoInsertPlan.inserts(at: edge, in: document.project) }

    func carryInserts(to edge: Double, in project: VideoProject) {
        VideoInsertPlan.move(inserts.carried, to: edge, in: project)
    }
}
