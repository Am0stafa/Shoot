import AppKit

/// Covers on the stage: the box is where the cover is in the frame that shows,
/// and dragging it corrects a followed cover from that frame on.
extension VideoStageOverlay {

    /// The moment covers are drawn and moved for: the one in the picture. The
    /// box has to lie on what the user sees, also where the playhead is a
    /// frame further or in a part that is cut out.
    private var coverTime: Double { stagePlayback?.shownSourceTime ?? currentSourceTime }

    /// Before the item's start and after its end, the place it has there.
    func spot(of cover: VideoCensorSegment) -> CGRect { cover.spot(at: cover.nearest(to: coverTime)) }

    func label(of cover: VideoCensorSegment) -> String {
        let now = cover.nearest(to: coverTime)
        let isUnsure = cover.unsure.contains { $0.lowerBound <= now && now < $0.upperBound }
        return isUnsure ? L("Check this place") : ""
    }

    /// The cover that is drawn at a point of the stage, the smallest one when
    /// several are.
    func cover(at point: NSPoint) -> UUID? {
        guard mode == .selection, let stage, let playback = stagePlayback, playback.currentInsert == nil, let scene = playback.displayedScene else { return nil }
        let canvas = stage.canvasRectInOverlay, size = scene.layout.canvasSize, time = coverTime
        guard canvas.contains(point) else { return nil }
        let camera = scene.recordingCamera(at: time, laidOut: true).transform(canvasSize: size)
        guard abs(camera.a * camera.d - camera.b * camera.c) > 0.000_001 else { return nil }
        let shown = CGPoint(x: (point.x - canvas.minX) / canvas.width * size.width, y: (point.y - canvas.minY) / canvas.height * size.height)
            .applying(camera.inverted())
        let place = scene.layout.contentNormalized(forScene: CGPoint(x: shown.x / size.width, y: shown.y / size.height))
        return document.project.censors.filter { $0.startTime <= time && time <= $0.endTime && $0.place(at: time).contains(place) }
            .min { $0.spot(at: time).area < $1.spot(at: time).area }?.id
    }

    /// - Parameter way: The cover's path when the drag began.
    func moveCover(_ id: UUID, to rect: CGRect, from way: VideoCensorPath?) {
        let now = coverTime
        document.edit([.render]) { project in
            guard let cover = project.censors.first(where: { $0.id == id }) else { return }
            cover.move(to: rect, at: cover.nearest(to: now), from: way)
        }
    }

    /// The smallest side of a box, in fractions of the canvas. What follows a
    /// line of text may be as thin as that.
    var smallestSide: CGFloat {
        guard mode == .selection, case .censor(let id)? = document.selection,
              document.project.censors.first(where: { $0.id == id })?.path != nil else { return 0.03 }
        return 0.004
    }

    /// On a cover as thin as a line of text, handles in the middle of its sides
    /// would leave nothing to take hold of.
    func hasRoom(forHandleAt point: NSPoint, on box: NSRect) -> Bool {
        guard mode == .selection, case .censor? = document.selection else { return true }
        return point.x == box.midX ? box.width >= 50 && box.height >= 24 : box.height >= 44
    }

    /// A line through the middle of every place the selected cover goes to,
    /// with a dot where the user has put it.
    func drawWayOfCover() {
        guard mode == .selection, case .censor(let id)? = document.selection, let layout,
              let cover = document.project.censors.first(where: { $0.id == id }), let path = cover.path else { return }
        let places = Self.way(of: path, from: cover.startTime, to: cover.endTime)
        guard places.count > 1 else { return }
        func point(_ place: CGRect) -> NSPoint {
            let pixels = layout.canvasRect(forContent: place), canvas = layout.canvasSize
            let box = viewRect(normalized: CGRect(x: pixels.minX / canvas.width, y: pixels.minY / canvas.height,
                                                  width: pixels.width / canvas.width, height: pixels.height / canvas.height))
            return NSPoint(x: box.midX, y: box.midY)
        }
        let line = NSBezierPath()
        line.lineJoinStyle = .round
        line.lineCapStyle = .round
        for (index, place) in places.enumerated() {
            if index == 0 { line.move(to: point(place.rect)) } else { line.line(to: point(place.rect)) }
        }
        // Readable on a light page and on a dark one.
        line.lineWidth = 4
        NSColor(white: 0, alpha: 0.35).setStroke()
        line.stroke()
        line.lineWidth = 2
        VideoEditorStyle.censor.setStroke()
        line.stroke()
        for place in places where place.isUser {
            let at = point(place.rect), dot = NSBezierPath(ovalIn: NSRect(x: at.x - 3.5, y: at.y - 3.5, width: 7, height: 7))
            NSColor.white.setFill()
            dot.fill()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    /// Outlines around private text that a search has found and nothing hides yet, where
    /// it is in the frame that shows. They belong to the list in the Privacy panel.
    func drawFoundPlaces() {
        guard mode == .selection, let stage, !stage.isPlaying, let playback = stagePlayback, playback.currentInsert == nil, let scene = playback.displayedScene,
              (window?.windowController as? VideoEditorWindowController)?.listsFindings == true else { return }
        let canvas = scene.layout.canvasSize, camera = scene.recordingCamera(at: coverTime, laidOut: true).transform(canvasSize: canvas)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        stage.canvasRectInOverlay.clip()
        for place in document.privacySearch.places(at: coverTime) {
            let pixels = scene.layout.canvasRect(forContent: place).applying(camera)
            let box = viewRect(normalized: CGRect(x: pixels.minX / canvas.width, y: pixels.minY / canvas.height,
                                                  width: pixels.width / canvas.width, height: pixels.height / canvas.height))
            let line = NSBezierPath(roundedRect: box.insetBy(dx: -1, dy: -1), xRadius: 2, yRadius: 2)
            // Readable on a light page and on a dark one.
            line.lineWidth = 3
            NSColor(white: 0, alpha: 0.35).setStroke()
            line.stroke()
            line.lineWidth = 1.5
            line.setLineDash([5, 3], count: 2, phase: 0)
            VideoEditorStyle.censor.setStroke()
            line.stroke()
        }
    }

    /// The places of a path while its item shows, each once.
    static func way(of path: VideoCensorPath, from start: Double, to end: Double) -> [(rect: CGRect, isUser: Bool)] {
        var places = [(rect: path.spot(at: start), isUser: false)]
        for key in path.keys where key.time <= end && (key.time >= start || key.isUser && key.time > start - VideoCensorPath.margin * 2) {
            if places[places.count - 1].rect == key.rect {
                places[places.count - 1].isUser = places[places.count - 1].isUser || key.isUser
            } else {
                places.append((key.rect, key.isUser))
            }
        }
        return places
    }
}

extension VideoCensorSegment {
    /// The moment of the item that is nearest to `time`.
    func nearest(to time: Double) -> Double { min(max(time, startTime), max(startTime, endTime)) }

    /// Where nobody knows whether the cover is right, see `VideoCensorPath.unsure`.
    var unsure: [ClosedRange<Double>] { path?.unsure(in: startTime...max(startTime, endTime)) ?? [] }
}

private extension CGRect {
    var area: CGFloat { width * height }
}
