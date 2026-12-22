import AppKit

/// Files dropped on the timeline: a movie or picture plays at that moment, a
/// sound starts there.
extension VideoTimelineView {
    /// How close to the edge of a zoomed timeline a drag scrolls it, and how
    /// far each time AppKit reports the drag.
    private static let scrollMargin: CGFloat = 28, scrollStep: CGFloat = 10

    func acceptDroppedFiles() { registerForDraggedTypes([.fileURL]) }

    /// Where dropped files land: within the trim, where they are played.
    func dropTime(at x: CGFloat) -> Double {
        let project = document.project
        return min(max(project.trimStart, snap(time(for: x), excluding: nil)), project.trimEnd)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        inserts.dropped = VideoDroppedFiles(sender.draggingPasteboard)
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !inserts.dropped.isEmpty else { return [] }
        let x = convert(sender.draggingLocation, from: nil).x
        scrollTowards(x)
        showDrop(at: dropTime(at: convert(sender.draggingLocation, from: nil).x))
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { endDrop() }
    override func draggingEnded(_ sender: NSDraggingInfo) { endDrop() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !inserts.dropped.isEmpty }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = inserts.dropped
        guard !files.isEmpty else { return false }
        delegate?.timeline(self, drop: files, at: dropTime(at: convert(sender.draggingLocation, from: nil).x))
        endDrop()
        return true
    }

    /// Lights up the lane the files go to, and the moment they start at.
    private func showDrop(at time: Double) {
        let isMedia = !inserts.dropped.media.isEmpty
        let color = isMedia ? VideoEditorStyle.insert : VideoEditorStyle.audio
        let lanes = laneLayout.filter { $0.0 == (isMedia ? .edits : .audio) }.map(\.1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        inserts.dropLine.backgroundColor = color.cgColor
        inserts.dropLine.frame = CGRect(x: x(for: time) - 1.5, y: Self.rulerHeight, width: 3, height: bounds.height - Self.rulerHeight)
        inserts.dropLine.isHidden = false
        inserts.dropLane.isHidden = lanes.isEmpty
        if let lane = lanes.first {
            inserts.dropLane.backgroundColor = color.withAlphaComponent(0.14).cgColor
            inserts.dropLane.borderColor = color.withAlphaComponent(0.7).cgColor
            inserts.dropLane.frame = CGRect(x: x(for: 0), y: lane.minY, width: CGFloat(document.duration) * effectivePointsPerSecond, height: lane.height)
        }
    }

    private func endDrop() {
        inserts.dropped = VideoDroppedFiles([])
        inserts.dropLine.isHidden = true
        inserts.dropLane.isHidden = true
    }

    /// Brings the rest of a zoomed timeline into view.
    private func scrollTowards(_ x: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let visible = visibleRect
        let step = x < visible.minX + Self.scrollMargin ? -Self.scrollStep : x > visible.maxX - Self.scrollMargin ? Self.scrollStep : 0
        let origin = min(max(0, visible.minX + step), max(0, bounds.width - visible.width))
        guard step != 0, origin != visible.minX else { return }
        scroll.contentView.scroll(to: NSPoint(x: origin, y: scroll.contentView.bounds.minY))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
