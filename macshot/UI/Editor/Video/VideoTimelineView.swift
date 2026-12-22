import AVFoundation
import AppKit

@MainActor
protocol VideoTimelineDelegate: AnyObject {
    func timeline(_ timeline: VideoTimelineView, seekTo sourceTime: Double)
    func timelineDidBeginScrub(_ timeline: VideoTimelineView)
    func timelineDidEndScrub(_ timeline: VideoTimelineView)
    func timeline(_ timeline: VideoTimelineView, add kind: VideoTimelineView.Lane, at time: Double)
    func timelineDidRequestTextEdit(_ timeline: VideoTimelineView, id: UUID)
    func timelineDidRequestAnnotationEdit(_ timeline: VideoTimelineView, id: UUID)
    func timelineCurrentTime(_ timeline: VideoTimelineView) -> Double
    /// The insert the playhead is inside of.
    func timelineCurrentInsert(_ timeline: VideoTimelineView) -> VideoTimelineMapping.InsertMoment?
    func timeline(_ timeline: VideoTimelineView, show moment: VideoTimelineMapping.InsertMoment)
    /// The recording itself, also where an insert plays first.
    func timeline(_ timeline: VideoTimelineView, showRecordingAt time: Double)
    /// Whether an insert's file is there and can be read.
    func timeline(_ timeline: VideoTimelineView, canShow insert: VideoInsertSegment) -> Bool
    func timeline(_ timeline: VideoTimelineView, drop files: VideoDroppedFiles, at time: Double)
}

/// Multi-lane editing timeline. Lanes: clip (thumbnails, waveform, trim,
/// cuts, speed), zoom, edits (cuts, speed, freezes, inserts), overlays (text,
/// blur, drawings, media), camera layouts, sounds and captions; markers sit
/// on the ruler. Times are source seconds; the playhead is a separate layer
/// so playback never redraws the lanes.
final class VideoTimelineView: NSView {
    /// Top to bottom. Camera, audio and captions show only when there is
    /// something to put in them (`visibleLanes`).
    enum Lane: Int, CaseIterable { case clip, zoom, edits, overlays, camera, audio, captions }

    struct Item {
        var selection: VideoSelection
        var lane: Lane
        var row: Int
        var start: Double
        var end: Double
        var title: String
        var subtitle: String?
        var color: NSColor
        var symbol: String?
        var isPoint = false
        /// A point item whose right edge changes how long it plays (inserts).
        /// It uses no source time; its width is its block's (`VideoInsertBlocks`).
        var resizesEnd = false
        /// Segment-local keyframes (annotation/overlay only), drawn as
        /// diamonds at `start + key.time` — the same mixing of source
        /// `start` and (for overlays) output-clock keyframe times the pill's
        /// own layout already uses for its end edge.
        var keyframes: [VideoKeyframe] = []
    }

    weak var delegate: VideoTimelineDelegate?
    let document: VideoEditorDocument
    let inserts = VideoTimelineInserts()

    // Geometry
    static let leadingInset: CGFloat = 14
    static let trailingInset: CGFloat = 24
    static let rulerHeight: CGFloat = 26
    static let clipHeight: CGFloat = 58
    static let laneHeight: CGFloat = 30
    static let laneGap: CGFloat = 6
    /// Points per second; 0 means fit to the visible width.
    var pointsPerSecond: CGFloat = 0 { didSet { layoutInserts(); invalidateIntrinsicContentSize(); needsLayout = true; needsDisplay = true } }
    var fitWidth: CGFloat = 800 { didSet { if pointsPerSecond == 0 { layoutInserts(); invalidateIntrinsicContentSize(); needsDisplay = true } } }

    private(set) var items: [Item] = []
    /// Lanes shown below the clip, top to bottom, with their row counts.
    /// Layout, hints and the gutter all read this one list.
    private(set) var visibleLanes: [(lane: Lane, rows: Int)] = [(.zoom, 1), (.edits, 1), (.overlays, 1)]
    private var thumbnails: [(time: Double, image: CGImage)] = []
    private var thumbnailGenerator: AVAssetImageGenerator?
    private var thumbnailDensity = 0
    private var waveform: [Float] = []
    private var waveformTask: Task<Void, Never>?
    /// Annotation summaries are decoded `Annotation` lists; cache by segment
    /// id + the data that produced them so a rebuild (or a drag, which
    /// rebuilds constantly) doesn't re-decode unchanged segments.
    private var annotationSummaryCache: [UUID: (data: Data, title: String)] = [:]

    private let playheadLayer = CALayer()
    private let playheadKnob = CAShapeLayer()
    private let hoverLayer = CALayer()
    private var observerID: UUID?

    // Interaction
    private enum Drag {
        case scrub
        case trimStart, trimEnd
        /// Tracked by identity: items re-sort while dragging, so an index
        /// could start pointing at a different overlay mid-drag.
        case item(selection: VideoSelection, edge: Edge, grab: Double, originalStart: Double, originalEnd: Double)
        /// Retiming a keyframe diamond. `itemStart` is the pill's own start
        /// (source clock), matching `Item.keyframes`'s doc comment on how a
        /// keyframe's timeline position is derived.
        case keyframe(selection: VideoSelection, keyframeID: UUID, itemStart: Double)
        case insert(VideoInsertDrag)
    }
    enum Edge { case start, end, body }
    private var drag: Drag?
    private var hoverX: CGFloat?
    private var tracking: NSTrackingArea?

    init(document: VideoEditorDocument) {
        self.document = document
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        playheadLayer.backgroundColor = NSColor.white.cgColor
        playheadLayer.zPosition = 10
        playheadLayer.shadowColor = NSColor.black.cgColor
        playheadLayer.shadowOpacity = 0.5
        playheadLayer.shadowRadius = 2
        playheadLayer.shadowOffset = .zero
        playheadKnob.fillColor = NSColor.white.cgColor
        playheadKnob.zPosition = 11
        hoverLayer.backgroundColor = NSColor(white: 1, alpha: 0.28).cgColor
        hoverLayer.zPosition = 9
        hoverLayer.isHidden = true
        layer?.addSublayer(hoverLayer)
        layer?.addSublayer(playheadLayer)
        layer?.addSublayer(playheadKnob)
        for insertLayer in [inserts.position, inserts.dropLane, inserts.dropLine] { layer?.addSublayer(insertLayer) }
        acceptDroppedFiles()
        observerID = document.observe { [weak self] change in
            guard let self else { return }
            if change.contains(.segments) || change.contains(.timing) || change.contains(.render)
                || change.contains(.selection) {
                self.rebuildItems()
            }
        }
        rebuildItems()
        loadWaveform()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { waveformTask?.cancel() }

    func tearDown() {
        if let observerID { document.removeObserver(observerID) }
        liveScrollObservers.forEach { NotificationCenter.default.removeObserver($0) }
        liveScrollObservers = []
        thumbnailGenerator?.cancelAllCGImageGeneration()
        waveformTask?.cancel()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// Clicks act immediately even when the editor window is inactive.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Layout

    var effectivePointsPerSecond: CGFloat {
        if pointsPerSecond > 0 { return pointsPerSecond }
        let usable = max(100, fitWidth - Self.leadingInset - Self.trailingInset)
        return usable / CGFloat(max(document.duration, 0.1))
    }

    var fitPointsPerSecond: CGFloat {
        max(1, fitWidth - Self.leadingInset - Self.trailingInset) / CGFloat(max(document.duration, 0.1))
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.leadingInset + CGFloat(document.duration) * effectivePointsPerSecond + Self.trailingInset,
               height: contentHeight)
    }

    var contentHeight: CGFloat {
        let rows = visibleLanes.reduce(0) { $0 + $1.rows }
        return Self.rulerHeight + 6 + Self.clipHeight + Self.laneGap + CGFloat(rows) * (Self.laneHeight + Self.laneGap) + 8
    }

    func x(for time: Double) -> CGFloat { Self.leadingInset + CGFloat(time) * effectivePointsPerSecond }
    func time(for x: CGFloat) -> Double { Double((x - Self.leadingInset) / effectivePointsPerSecond) }

    /// Vertical span of a lane row. A lane that isn't shown sits below the
    /// last one.
    func laneRect(_ lane: Lane, row: Int = 0) -> NSRect {
        var y = Self.rulerHeight + 6
        let width = bounds.width
        if lane == .clip { return NSRect(x: 0, y: y, width: width, height: Self.clipHeight) }
        y += Self.clipHeight + Self.laneGap
        for shown in visibleLanes {
            if shown.lane == lane { break }
            y += CGFloat(shown.rows) * (Self.laneHeight + Self.laneGap)
        }
        return NSRect(x: 0, y: y + CGFloat(row) * (Self.laneHeight + Self.laneGap), width: width, height: Self.laneHeight)
    }

    /// Lanes visible to the gutter, with their vertical rects.
    var laneLayout: [(Lane, NSRect)] {
        [(.clip, laneRect(.clip))] + visibleLanes.map { shown in
            (shown.lane, laneRect(shown.lane).union(laneRect(shown.lane, row: shown.rows - 1)))
        }
    }

    override func layout() {
        super.layout()
        updatePlayhead(time: delegate?.timelineCurrentTime(self) ?? 0)
        requestThumbnailsIfNeeded()
    }

    // MARK: Items

    func rebuildItems() {
        let p = document.project
        var result: [Item] = []
        for z in p.zooms {
            let mode = z.followsCursor ? L("Follow") : L("Fixed")
            result.append(Item(selection: .zoom(z.id), lane: .zoom, row: 0, start: z.startTime, end: z.endTime,
                               title: String(format: "%.1f×", z.zoomLevel), subtitle: z.isAutomatic ? L("Auto") : mode,
                               color: VideoEditorStyle.zoom, symbol: "plus.magnifyingglass"))
        }
        for c in p.cuts {
            result.append(Item(selection: .cut(c.id), lane: .edits, row: 0, start: c.startTime, end: c.endTime,
                               title: L("Cut"), subtitle: c.isAutomatic ? L("Auto") : nil, color: VideoEditorStyle.cut,
                               symbol: "scissors"))
        }
        for s in p.speeds {
            result.append(Item(selection: .speed(s.id), lane: .edits, row: 0, start: s.startTime, end: s.endTime,
                               title: Self.speedLabel(s.speedFactor), color: VideoEditorStyle.speed, symbol: "gauge.with.dots.needle.67percent"))
        }
        for f in p.freezes {
            result.append(Item(selection: .freeze(f.id), lane: .edits, row: 0, start: f.atTime,
                               end: f.atTime + f.holdDuration, title: String(format: "%.1fs", f.holdDuration),
                               color: VideoEditorStyle.freeze, symbol: "snowflake", isPoint: true))
        }
        for i in p.inserts {
            result.append(Item(selection: .insert(i.id), lane: .edits, row: 0, start: i.atTime, end: i.atTime,
                               title: Self.title(of: i), color: VideoEditorStyle.insert, symbol: Self.symbol(of: i),
                               isPoint: true, resizesEnd: true))
        }
        let editRows = placeInserts(in: &result)
        for m in p.markers {
            // On the ruler (`itemRect`), not in a lane.
            result.append(Item(selection: .marker(m.id), lane: .clip, row: 0, start: m.time, end: m.time, title: m.title,
                               color: VideoEditorStyle.marker, symbol: nil, isPoint: true))
        }
        // Overlays stack into rows when they overlap in time.
        var overlays: [Item] = p.texts.map { t in
            Item(selection: .text(t.id), lane: .overlays, row: 0, start: t.startTime, end: t.endTime,
                 title: t.text.isEmpty ? L("Text") : t.text.replacingOccurrences(of: "\n", with: " "),
                 color: VideoEditorStyle.text, symbol: "textformat")
        }
        overlays += p.censors.map { c in
            let label: String
            switch c.style {
            case .blur: label = L("Blur")
            case .pixelate: label = L("Pixelate")
            case .solid: label = L("Solid")
            }
            return Item(selection: .censor(c.id), lane: .overlays, row: 0, start: c.startTime, end: c.endTime,
                        title: label, color: VideoEditorStyle.censor, symbol: "eye.slash")
        }
        overlays += p.annotations.map { a in
            Item(selection: .annotation(a.id), lane: .overlays, row: 0, start: a.startTime, end: a.endTime,
                 title: annotationSummary(for: a), color: VideoEditorStyle.annotation, symbol: "scribble.variable",
                 keyframes: a.keyframes)
        }
        overlays += p.overlays.map { o in
            Item(selection: .overlay(o.id), lane: .overlays, row: 0, start: o.startTime, end: o.startTime + o.duration,
                 title: o.displayName, color: VideoEditorStyle.overlay,
                 symbol: o.kind == .video ? "film.stack" : "photo.stack", keyframes: o.keyframes)
        }
        let overlayRows = Self.stack(&overlays)
        result += overlays
        var layouts = p.cameraLayouts.map { l in
            Item(selection: .cameraLayout(l.id), lane: .camera, row: 0, start: l.startTime, end: l.endTime,
                 title: Self.title(of: l.layout), color: VideoEditorStyle.cameraLayout, symbol: Self.symbol(of: l.layout))
        }
        layouts.sort { $0.start < $1.start }
        result += layouts
        var sounds = p.audioClips.map { a in
            Item(selection: .audio(a.id), lane: .audio, row: 0, start: a.startTime, end: a.startTime + a.duration,
                 title: a.displayName, color: VideoEditorStyle.audio, symbol: a.kind == .voiceover ? "mic" : "music.note")
        }
        let audioRows = Self.stack(&sounds)
        result += sounds
        for c in p.captions {
            result.append(Item(selection: .caption(c.id), lane: .captions, row: 0, start: c.startTime, end: c.endTime,
                               title: c.text, color: VideoEditorStyle.caption, symbol: nil))
        }
        var lanes: [(lane: Lane, rows: Int)] = [(.zoom, 1), (.edits, editRows), (.overlays, max(1, overlayRows))]
        // A take with a camera always shows its lane, so the layouts can be found.
        if document.cameraURL != nil || !layouts.isEmpty { lanes.append((.camera, 1)) }
        if audioRows > 0 { lanes.append((.audio, audioRows)) }
        if !p.captions.isEmpty { lanes.append((.captions, 1)) }
        let heightChanged = !lanes.elementsEqual(visibleLanes, by: { $0.lane == $1.lane && $0.rows == $1.rows })
        visibleLanes = lanes
        items = result
        let liveAnnotationIDs = Set(p.annotations.map(\.id))
        annotationSummaryCache = annotationSummaryCache.filter { liveAnnotationIDs.contains($0.key) }
        if heightChanged { invalidateIntrinsicContentSize() }
        invalidateIntrinsicContentSize()
        needsDisplay = true
        onLayoutChange?()
    }

    /// Fired when lane geometry may have changed (for the gutter).
    var onLayoutChange: (() -> Void)?

    /// An insert's block keeps its size at every zoom, so what it would cover
    /// changes with the zoom, and with it the rows the lane needs.
    private func layoutInserts() {
        var placed = items
        let rows = placeInserts(in: &placed)
        items = placed
        if let lane = visibleLanes.firstIndex(where: { $0.lane == .edits }) { visibleLanes[lane].rows = rows }
    }

    /// Sorts items by start and gives each the first row where it doesn't
    /// overlap an earlier one. Returns how many rows that took.
    static func stack(_ items: inout [Item]) -> Int {
        items.sort { $0.start < $1.start }
        var rowEnds: [Double] = []
        for i in items.indices {
            if let row = rowEnds.firstIndex(where: { $0 <= items[i].start + 0.0001 }) {
                items[i].row = row
                rowEnds[row] = items[i].end
            } else {
                items[i].row = rowEnds.count
                rowEnds.append(items[i].end)
            }
        }
        return rowEnds.count
    }

    static func title(of insert: VideoInsertSegment) -> String {
        guard insert.kind == .card else { return insert.displayName }
        let title = insert.card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? L("Title Card") : title.replacingOccurrences(of: "\n", with: " ")
    }

    static func symbol(of insert: VideoInsertSegment) -> String {
        switch insert.kind {
        case .clip: return "film"
        case .picture: return "photo"
        case .card: return "textformat.size"
        }
    }

    static func title(of layout: VideoCameraLayoutSegment.Layout) -> String {
        switch layout {
        case .fullScreen: return L("Full Screen")
        case .sideBySide: return L("Side by Side")
        case .hidden: return L("Hidden")
        }
    }

    static func symbol(of layout: VideoCameraLayoutSegment.Layout) -> String {
        switch layout {
        case .fullScreen: return "person.fill"
        case .sideBySide: return "rectangle.split.2x1"
        case .hidden: return "video.slash"
        }
    }

    /// `VideoAnnotationSegment.summary` decodes its stored `Annotation` list;
    /// cache the result so scrubbing/dragging doesn't redecode every frame.
    private func annotationSummary(for segment: VideoAnnotationSegment) -> String {
        if let cached = annotationSummaryCache[segment.id], cached.data == segment.annotationData {
            return cached.title
        }
        let title = segment.summary
        annotationSummaryCache[segment.id] = (segment.annotationData, title)
        return title
    }

    static func speedLabel(_ factor: Double) -> String {
        factor >= 1 ? String(format: factor.rounded() == factor ? "%.0f×" : "%.1f×", factor)
            : String(format: "%.2g×", factor)
    }

    /// Longest a marker's flag gets on the ruler.
    static let maxMarkerWidth: CGFloat = 120

    func itemRect(_ item: Item) -> NSRect {
        if case .marker = item.selection {
            let title = item.title.isEmpty ? 0
                : ceil((item.title as NSString).size(withAttributes: [.font: VideoEditorStyle.font(9.5, .semibold)]).width) + 10
            // Never covers the next marker's flag.
            let next = items.filter { if case .marker = $0.selection { return $0.start > item.start }; return false }.map(\.start).min()
            let room = next.map { max(11, x(for: $0) - x(for: item.start) - 2) } ?? Self.maxMarkerWidth
            return NSRect(x: x(for: item.start) - 1, y: 2, width: min(max(11, title), Self.maxMarkerWidth, room), height: 14)
        }
        let lane = laneRect(item.lane, row: item.row)
        if let block = insertBlock(item.selection, in: lane) { return block }
        if item.isPoint {
            let x = x(for: item.start)
            let width = max(22, CGFloat(item.end - item.start) * effectivePointsPerSecond)
            return NSRect(x: x - 1, y: lane.minY + 2, width: width, height: lane.height - 4)
        }
        let x0 = x(for: item.start), x1 = x(for: item.end)
        return NSRect(x: x0, y: lane.minY + 2, width: max(6, x1 - x0), height: lane.height - 4)
    }

    // MARK: Playhead

    func updatePlayhead(time: Double) {
        let x = round(x(for: time)) + 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLayer.frame = CGRect(x: x - 1, y: 12, width: 2, height: bounds.height - 12)
        let knob = CGMutablePath()
        let top: CGFloat = 4
        knob.move(to: CGPoint(x: x - 6, y: top))
        knob.addLine(to: CGPoint(x: x + 6, y: top))
        knob.addLine(to: CGPoint(x: x + 6, y: top + 8))
        knob.addLine(to: CGPoint(x: x, y: top + 14))
        knob.addLine(to: CGPoint(x: x - 6, y: top + 8))
        knob.closeSubpath()
        playheadKnob.path = knob
        playheadKnob.frame = bounds
        CATransaction.commit()
        updateInsertPosition()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        VideoEditorStyle.panel.setFill()
        dirtyRect.fill()
        drawRuler(dirtyRect)
        drawLaneBackgrounds(dirtyRect)
        drawClip(dirtyRect)
        drawInsertPoles(dirtyRect)
        let selection = document.selection
        for item in items {
            let rect = itemRect(item)
            guard rect.intersects(dirtyRect.insetBy(dx: -8, dy: -2)) else { continue }
            drawItem(item, rect: rect, selected: item.selection == selection)
        }
    }

    private func drawRuler(_ dirty: NSRect) {
        let ruler = NSRect(x: dirty.minX, y: 0, width: dirty.width, height: Self.rulerHeight)
        guard ruler.intersects(dirty) else { return }
        let pps = effectivePointsPerSecond
        // Pick a label step that keeps labels ~90pt apart.
        let steps: [Double] = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let step = steps.first { CGFloat($0) * pps >= 80 } ?? 3600
        let minor = step / 5
        let first = max(0, Int(floor(time(for: dirty.minX) / minor)))
        let last = Int(ceil(min(document.duration, time(for: dirty.maxX) + minor) / minor))
        let attrs: [NSAttributedString.Key: Any] = [.font: VideoEditorStyle.mono(10, .medium),
                                                    .foregroundColor: VideoEditorStyle.textTertiary]
        let path = NSBezierPath()
        let minorPerMajor = 5
        guard first <= last else { return }
        for index in first...last {
            let t = Double(index) * minor
            guard t <= document.duration + 0.0001 else { break }
            let x = round(x(for: t)) + 0.5
            let isMajor = index % minorPerMajor == 0
            path.move(to: NSPoint(x: x, y: Self.rulerHeight - (isMajor ? 8 : 4)))
            path.line(to: NSPoint(x: x, y: Self.rulerHeight))
            if isMajor {
                let label = Self.formatRuler(t + 0.0005, step: step) as NSString
                let width = label.size(withAttributes: attrs).width
                // The end label would clip past the view edge; put it left of its tick.
                let labelX = x + 4 + width > bounds.maxX - 2 ? x - 4 - width : x + 4
                label.draw(at: NSPoint(x: labelX, y: 4), withAttributes: attrs)
            }
        }
        NSColor(white: 1, alpha: 0.18).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    static func formatRuler(_ t: Double, step: Double) -> String {
        let total = Int(t.rounded(.down))
        let m = total / 60, s = total % 60
        if step < 1 { return String(format: "%d:%02d.%d", m, s, Int(((t - Double(total)) * 10).rounded(.down))) }
        if m >= 60 { return String(format: "%d:%02d:%02d", m / 60, m % 60, s) }
        return String(format: "%d:%02d", m, s)
    }

    private func drawLaneBackgrounds(_ dirty: NSRect) {
        let content = NSRect(x: x(for: 0), y: 0, width: CGFloat(document.duration) * effectivePointsPerSecond, height: 0)
        for (lane, rect) in laneLayout where lane != .clip {
            let r = NSRect(x: content.minX, y: rect.minY, width: content.width, height: rect.height)
            guard r.intersects(dirty) else { continue }
            NSColor(white: 1, alpha: 0.028).setFill()
            NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
        }
        // Hint for empty lanes.
        let hints: [Lane: String] = [.zoom: document.hasPointerData ? L("Double-click to add a zoom, or use Auto Zoom")
                                                                    : L("Double-click to add a zoom"),
                                     .edits: L("Cuts, speed, freeze frames and inserts"),
                                     .overlays: L("Text, blur, drawings and media"),
                                     .camera: L("Double-click to change the camera layout")]
        let attrs: [NSAttributedString.Key: Any] = [.font: VideoEditorStyle.font(10.5), .foregroundColor: VideoEditorStyle.textTertiary]
        for (lane, _) in visibleLanes where !items.contains(where: { $0.lane == lane }) {
            guard let hint = hints[lane] else { continue }
            let rect = laneRect(lane)
            guard rect.intersects(dirty) else { continue }
            (hint as NSString).draw(at: NSPoint(x: content.minX + 10, y: rect.midY - 7), withAttributes: attrs)
        }
    }

    private func drawClip(_ dirty: NSRect) {
        let lane = laneRect(.clip)
        guard lane.intersects(dirty) else { return }
        let x0 = x(for: 0), x1 = x(for: document.duration)
        let clip = NSRect(x: x0, y: lane.minY, width: x1 - x0, height: lane.height)
        let path = NSBezierPath(roundedRect: clip, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSColor(white: 0.16, alpha: 1).setFill()
        clip.fill()
        drawThumbnails(in: clip, dirty: dirty)
        drawWaveform(in: clip, dirty: dirty)
        let p = document.project
        // Speed regions and cuts over the thumbnails.
        for s in p.speeds {
            let r = NSRect(x: x(for: s.startTime), y: clip.minY, width: x(for: s.endTime) - x(for: s.startTime), height: clip.height)
            VideoEditorStyle.speed.withAlphaComponent(0.22).setFill()
            r.fill(using: .sourceOver)
        }
        for c in p.cuts {
            let r = NSRect(x: x(for: c.startTime), y: clip.minY, width: max(1, x(for: c.endTime) - x(for: c.startTime)),
                           height: clip.height)
            NSColor(white: 0, alpha: 0.62).setFill()
            r.fill(using: .sourceOver)
            Self.hatch(r, color: VideoEditorStyle.cut.withAlphaComponent(0.55))
        }
        // Outside the trim: dimmed.
        NSColor(white: 0, alpha: 0.64).setFill()
        let trimStartX = x(for: p.trimStart), trimEndX = x(for: p.trimEnd)
        if trimStartX > clip.minX { NSRect(x: clip.minX, y: clip.minY, width: trimStartX - clip.minX, height: clip.height).fill(using: .sourceOver) }
        if trimEndX < clip.maxX { NSRect(x: trimEndX, y: clip.minY, width: clip.maxX - trimEndX, height: clip.height).fill(using: .sourceOver) }
        NSGraphicsContext.restoreGraphicsState()

        // Trim frame with handles.
        let trim = NSRect(x: trimStartX, y: clip.minY, width: trimEndX - trimStartX, height: clip.height)
        let accent = VideoEditorStyle.accent
        let frame = NSBezierPath(roundedRect: trim.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
        frame.lineWidth = 2
        accent.setStroke()
        frame.stroke()
        for edgeX in [trimStartX, trimEndX] {
            let handle = NSRect(x: edgeX - (edgeX == trimStartX ? 0 : 10), y: clip.minY, width: 10, height: clip.height)
            let handlePath = NSBezierPath(roundedRect: handle, xRadius: 4, yRadius: 4)
            accent.setFill()
            handlePath.fill()
            NSColor(white: 1, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: handle.midX - 1, y: handle.midY - 8, width: 2, height: 16), xRadius: 1, yRadius: 1).fill()
        }
    }

    private func drawThumbnails(in clip: NSRect, dirty: NSRect) {
        guard !thumbnails.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let aspect = document.contentSize.width / max(document.contentSize.height, 1)
        let thumbHeight = clip.height
        let thumbWidth = max(20, thumbHeight * aspect)
        var x = clip.minX + floor((max(dirty.minX, clip.minX) - clip.minX) / thumbWidth) * thumbWidth
        context.saveGState()
        context.interpolationQuality = .medium
        while x < min(dirty.maxX, clip.maxX) {
            let t = time(for: x + thumbWidth / 2)
            if let image = nearestThumbnail(to: t) {
                // Flipped view: draw with a local flip so images stay upright.
                let rect = CGRect(x: x, y: clip.minY, width: thumbWidth, height: thumbHeight)
                context.saveGState()
                context.translateBy(x: 0, y: rect.maxY + rect.minY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: rect)
                context.restoreGState()
            }
            x += thumbWidth
        }
        context.restoreGState()
        // Soften thumbnails so chips and handles read clearly.
        NSColor(white: 0, alpha: 0.18).setFill()
        clip.fill(using: .sourceOver)
    }

    private func nearestThumbnail(to t: Double) -> CGImage? {
        guard !thumbnails.isEmpty else { return nil }
        var lo = 0, hi = thumbnails.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if thumbnails[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(thumbnails[lo - 1].time - t) < abs(thumbnails[lo].time - t) { return thumbnails[lo - 1].image }
        return thumbnails[lo].image
    }

    private func drawWaveform(in clip: NSRect, dirty: NSRect) {
        guard !waveform.isEmpty, !document.project.muted else { return }
        let height: CGFloat = 16
        let baseline = clip.maxY - 3
        let startX = max(dirty.minX, clip.minX), endX = min(dirty.maxX, clip.maxX)
        guard endX > startX else { return }
        let path = NSBezierPath()
        let buckets = waveform.count
        var x = startX
        path.move(to: NSPoint(x: x, y: baseline))
        while x <= endX {
            let t = time(for: x) / max(document.duration, 0.001)
            let i = min(buckets - 1, max(0, Int(t * Double(buckets))))
            path.line(to: NSPoint(x: x, y: baseline - CGFloat(waveform[i]) * height))
            x += 1.5
        }
        path.line(to: NSPoint(x: endX, y: baseline))
        path.close()
        NSColor(white: 1, alpha: 0.38).setFill()
        path.fill()
    }

    static func hatch(_ rect: NSRect, color: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        color.setStroke()
        let stripes = NSBezierPath()
        stripes.lineWidth = 1.5
        var x = rect.minX - rect.height
        while x < rect.maxX {
            stripes.move(to: NSPoint(x: x, y: rect.maxY))
            stripes.line(to: NSPoint(x: x + rect.height, y: rect.minY))
            x += 7
        }
        stripes.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A small white diamond marking a keyframe on a segment pill.
    static func drawKeyframeDiamond(at center: NSPoint, selected: Bool) {
        let r: CGFloat = 4.5
        let path = NSBezierPath()
        path.move(to: NSPoint(x: center.x, y: center.y - r))
        path.line(to: NSPoint(x: center.x + r, y: center.y))
        path.line(to: NSPoint(x: center.x, y: center.y + r))
        path.line(to: NSPoint(x: center.x - r, y: center.y))
        path.close()
        NSColor.white.setFill()
        path.fill()
        (selected ? NSColor.black.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.35)).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    /// A flag on the ruler, its pole at the marked moment.
    private func drawMarker(_ item: Item, rect: NSRect, selected: Bool) {
        let color = selected ? NSColor.white : item.color
        color.withAlphaComponent(selected ? 0.9 : 0.75).setFill()
        NSRect(x: rect.minX, y: rect.minY, width: 1.5, height: Self.rulerHeight - rect.minY).fill(using: .sourceOver)
        color.withAlphaComponent(selected ? 1 : 0.9).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        guard rect.width > 16 else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (item.title as NSString).draw(in: rect.insetBy(dx: 5, dy: 1), withAttributes: [
            .font: VideoEditorStyle.font(9.5, .semibold), .foregroundColor: NSColor.black, .paragraphStyle: paragraph,
        ])
    }

    private func drawItem(_ item: Item, rect: NSRect, selected: Bool) {
        if case .marker = item.selection {
            drawMarker(item, rect: rect, selected: selected)
            return
        }
        if case .insert = item.selection {
            drawInsert(item, rect: rect, selected: selected)
            return
        }
        let radius: CGFloat = 6
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let base = item.color
        (selected ? base.withAlphaComponent(0.92) : base.withAlphaComponent(0.34)).setFill()
        path.fill()
        if item.selection == .cut(item.selection.id), case .cut = item.selection {
            Self.hatch(rect.insetBy(dx: 2, dy: 2), color: NSColor(white: 1, alpha: 0.18))
        }
        (selected ? NSColor.white.withAlphaComponent(0.9) : base.withAlphaComponent(0.85)).setStroke()
        path.lineWidth = selected ? 1.5 : 1
        let inner = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        inner.lineWidth = path.lineWidth
        inner.stroke()

        if !item.keyframes.isEmpty {
            for kf in item.keyframes {
                let kx = x(for: VideoKeyframeEditing.timelinePosition(itemStart: item.start, keyframeTime: kf.time))
                guard kx >= rect.minX - 1, kx <= rect.maxX + 1 else { continue }
                Self.drawKeyframeDiamond(at: NSPoint(x: kx, y: rect.midY), selected: selected)
            }
        }

        // Label.
        let textColor = selected ? NSColor.white : NSColor.white.withAlphaComponent(0.9)
        // Keep the label visible when the chip starts left of the viewport.
        var x = max(rect.minX, min(visibleRect.minX, rect.maxX - 60)) + 7
        if let symbol = item.symbol, rect.width > 30, let image = VideoEditorStyle.symbol(symbol, size: 10, weight: .semibold) {
            let tinted = image.tinted(textColor)
            let size = tinted.size
            tinted.draw(in: NSRect(x: x, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            x += size.width + 4
        }
        let available = rect.maxX - x - 6
        guard available > 12 else { return }
        let title = NSMutableAttributedString(string: item.title, attributes: [
            .font: VideoEditorStyle.font(11, .semibold), .foregroundColor: textColor,
        ])
        if let subtitle = item.subtitle {
            title.append(NSAttributedString(string: "  " + subtitle, attributes: [
                .font: VideoEditorStyle.font(10, .medium), .foregroundColor: textColor.withAlphaComponent(0.7),
            ]))
        }
        let size = title.size()
        title.draw(with: NSRect(x: x, y: rect.midY - size.height / 2, width: available, height: size.height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        if selected && !item.isPoint {
            for edgeX in [rect.minX + 3, rect.maxX - 5] {
                NSColor.white.setFill()
                NSBezierPath(roundedRect: NSRect(x: edgeX, y: rect.midY - 6, width: 2, height: 12), xRadius: 1, yRadius: 1).fill()
            }
        }
    }

    // MARK: Thumbnails and waveform

    func requestThumbnailsIfNeeded() {
        guard document.duration > 0 else { return }
        let aspect = document.contentSize.width / max(document.contentSize.height, 1)
        let thumbWidth = max(20, Self.clipHeight * aspect)
        let width = CGFloat(document.duration) * effectivePointsPerSecond
        let needed = min(400, max(4, Int(ceil(width / thumbWidth)) + 1))
        guard needed > thumbnailDensity * 3 / 2 || thumbnailDensity == 0 else { return }
        thumbnailDensity = needed
        thumbnailGenerator?.cancelAllCGImageGeneration()
        let generator = AVAssetImageGenerator(asset: document.asset)
        generator.appliesPreferredTrackTransform = true
        let scale = window?.backingScaleFactor ?? 2
        generator.maximumSize = CGSize(width: thumbWidth * scale, height: Self.clipHeight * scale)
        let tolerance = CMTime(seconds: max(0.05, document.duration / Double(needed) / 2), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        thumbnailGenerator = generator
        let times = (0..<needed).map { i in
            NSValue(time: CMTime(seconds: document.duration * (Double(i) + 0.5) / Double(needed), preferredTimescale: 600))
        }
        let lease = document.source.lease
        let collector = TimelineThumbnailCollector(count: needed)
        generator.generateCGImagesAsynchronously(forTimes: times) { [weak self] requested, image, _, _, _ in
            withExtendedLifetime(lease) {}
            guard let image else { return }
            let t = requested.seconds
            let batch = collector.add(time: t, image: image)
            DispatchQueue.main.async {
                guard let self, self.thumbnailGenerator === generator, let batch else { return }
                self.thumbnails = batch
                self.needsDisplay = true
            }
        }
    }

    private func loadWaveform() {
        let asset = document.asset
        let duration = document.duration
        let lease = document.source.lease
        let reader = WaveformInput(asset: asset)
        waveformTask = Task { [weak self] in
            let peaks = await Task.detached(priority: .utility) {
                defer { withExtendedLifetime(lease) {} }
                return VideoWaveform.peaks(asset: reader.asset, duration: duration, buckets: 2400)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.waveform = peaks
            self.needsDisplay = true
        }
    }

    // MARK: Hit testing

    private func hitItem(at p: NSPoint) -> (Int, Edge)? {
        let selection = document.selection
        // Selected item first so its handles win over neighbors.
        let order = items.indices.sorted { a, b in (items[a].selection == selection ? 0 : 1) < (items[b].selection == selection ? 0 : 1) }
        for i in order {
            let rect = itemRect(items[i])
            guard rect.insetBy(dx: -4, dy: 0).contains(p) else { continue }
            if items[i].isPoint { return (i, items[i].resizesEnd && abs(p.x - rect.maxX) <= 6 ? .end : .body) }
            if abs(p.x - rect.minX) <= 6 { return (i, .start) }
            if abs(p.x - rect.maxX) <= 6 { return (i, .end) }
            if rect.contains(p) { return (i, .body) }
        }
        return nil
    }

    /// A keyframe diamond, checked before `hitItem` so it wins over the
    /// pill's own body/edge hit-testing at the same point.
    private func hitKeyframe(at p: NSPoint) -> (item: Int, keyframeID: UUID)? {
        let selection = document.selection
        let order = items.indices.sorted { a, b in (items[a].selection == selection ? 0 : 1) < (items[b].selection == selection ? 0 : 1) }
        for i in order where !items[i].keyframes.isEmpty {
            let rect = itemRect(items[i])
            for kf in items[i].keyframes {
                let kx = x(for: VideoKeyframeEditing.timelinePosition(itemStart: items[i].start, keyframeTime: kf.time))
                guard abs(kx - p.x) <= 6, abs(rect.midY - p.y) <= 8 else { continue }
                return (i, kf.id)
            }
        }
        return nil
    }

    private func lane(at p: NSPoint) -> Lane? {
        for (lane, rect) in laneLayout where rect.contains(NSPoint(x: rect.midX, y: p.y)) { return lane }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        showHover(at: p.x)
        updateCursor(at: p)
    }

    override func mouseExited(with event: NSEvent) {
        hoverLayer.isHidden = true
        NSCursor.arrow.set()
    }

    private func showHover(at x: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.isHidden = x < self.x(for: 0) || x > self.x(for: document.duration)
        hoverLayer.frame = CGRect(x: round(x), y: 0, width: 1, height: bounds.height)
        CATransaction.commit()
    }

    private func updateCursor(at p: NSPoint) {
        let clip = laneRect(.clip)
        if clip.contains(p) {
            let s = x(for: document.project.trimStart), e = x(for: document.project.trimEnd)
            if abs(p.x - s) < 8 || abs(p.x - e) < 8 { NSCursor.resizeLeftRight.set(); return }
        }
        if let cursor = insertCursor(at: p) { cursor.set(); return }
        if let (_, edge) = hitItem(at: p), edge != .body { NSCursor.resizeLeftRight.set(); return }
        if hitItem(at: p) != nil { NSCursor.openHand.set(); return }
        NSCursor.arrow.set()
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let project = document.project
        if event.clickCount == 2 {
            if let (index, _) = hitItem(at: p) {
                if case .text(let id) = items[index].selection { delegate?.timelineDidRequestTextEdit(self, id: id) }
                if case .annotation(let id) = items[index].selection { delegate?.timelineDidRequestAnnotationEdit(self, id: id) }
                // A title card's words are in its panel.
                if case .insert(let id) = items[index].selection { delegate?.timelineDidRequestTextEdit(self, id: id) }
                return
            }
            if let lane = lane(at: p), lane != .clip, lane != .captions {
                delegate?.timeline(self, add: lane, at: clampTime(time(for: p.x)))
            }
            return
        }
        // Keyframe diamonds win over the pill's own body/edge dragging.
        if let (index, keyframeID) = hitKeyframe(at: p) {
            let item = items[index]
            document.select(item.selection)
            if let kf = item.keyframes.first(where: { $0.id == keyframeID }) {
                delegate?.timeline(self, seekTo: clampTime(VideoKeyframeEditing.timelinePosition(itemStart: item.start, keyframeTime: kf.time)))
            }
            beginDrag(.keyframe(selection: item.selection, keyframeID: keyframeID, itemStart: item.start))
            return
        }
        // Trim handles.
        let clip = laneRect(.clip)
        if clip.insetBy(dx: 0, dy: -4).contains(p) {
            let s = x(for: project.trimStart), e = x(for: project.trimEnd)
            if abs(p.x - e) < 9 { beginDrag(.trimEnd); return }
            if abs(p.x - s) < 9 { beginDrag(.trimStart); return }
        }
        if let (index, edge) = hitItem(at: p) {
            let item = items[index]
            document.select(item.selection)
            if case .insert(let id) = item.selection {
                guard let drag = insertDrag(id, edge: edge, at: p) else { return }
                beginDrag(.insert(drag))
                showGrabbedInsert(drag, at: p)
                return
            }
            if case .marker = item.selection {
                // A marker is a place to go to.
                delegate?.timeline(self, seekTo: clampTime(item.start))
            }
            beginDrag(.item(selection: item.selection, edge: edge, grab: time(for: p.x) - item.start,
                            originalStart: item.start, originalEnd: item.end))
            if edge == .body { NSCursor.closedHand.set() }
            return
        }
        document.select(nil)
        beginDrag(.scrub)
        delegate?.timeline(self, seekTo: clampTime(time(for: p.x)))
    }

    private func beginDrag(_ newDrag: Drag) {
        drag = newDrag
        switch newDrag {
        case .scrub: delegate?.timelineDidBeginScrub(self)
        case .insert(let insert) where insert.part == .scrubber: delegate?.timelineDidBeginScrub(self)
        default:
            if case .trimStart = newDrag { beginTrimDrag(at: document.project.trimStart) }
            if case .trimEnd = newDrag { beginTrimDrag(at: document.project.trimEnd) }
            // Playback keeps running, but its ticks leave the view alone
            // while `drag` is set. A drag that autoscrolls the view stops
            // following when it ends; a click or a drag in place does not.
            dragStartOriginX = visibleOriginX
            document.beginGesture()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        autoscroll(with: event)
        showHover(at: p.x)
        let t = clampTime(time(for: p.x))
        guard let drag else { return }
        switch drag {
        case .scrub:
            if !scrubInsert(at: p) { delegate?.timeline(self, seekTo: t) }
        case .trimStart:
            let snapped = snap(t, excluding: nil)
            document.edit([.timing, .render]) { project in
                project.trimStart = min(max(0, snapped), project.trimEnd - 0.1)
                carryInserts(to: project.trimStart, in: project)
            }
            delegate?.timeline(self, showRecordingAt: document.project.trimStart)
        case .trimEnd:
            let snapped = snap(t, excluding: nil)
            document.edit([.timing, .render]) { project in
                project.trimEnd = max(min(document.duration, snapped), project.trimStart + 0.1)
                carryInserts(to: project.trimEnd, in: project)
            }
            delegate?.timeline(self, showRecordingAt: document.project.trimEnd)
        case let .item(selection, edge, grab, originalStart, originalEnd):
            var start = originalStart, end = originalEnd
            switch edge {
            case .body:
                let length = originalEnd - originalStart
                // Freezes, inserts and markers are moments: only where they
                // start is a place on the recording.
                let isMoment = Self.isMoment(selection)
                start = snap(t - grab, excluding: selection)
                let snappedEnd = isMoment ? start + length : snap(start + length, excluding: selection)
                if !isMoment, abs(snappedEnd - (start + length)) > 0.0001,
                   abs(snappedEnd - (start + length)) < abs(start - (t - grab)) + 0.0001 {
                    start = snappedEnd - length
                }
                start = min(max(0, start), isMoment ? document.duration : max(0, document.duration - length))
                end = start + length
            case .start:
                start = min(snap(t, excluding: selection), end - Self.minDragLength(for: selection))
            case .end:
                end = max(snap(t, excluding: selection), start + Self.minDragLength(for: selection))
            }
            apply(selection: selection, start: max(0, start), end: min(document.duration, end), edge: edge)
        case let .keyframe(selection, keyframeID, itemStart):
            let local = VideoKeyframeEditing.keyframeTime(forTimelinePosition: t, itemStart: itemStart)
            applyKeyframeRetime(selection: selection, keyframeID: keyframeID, to: local)
            delegate?.timeline(self, seekTo: t)
        case .insert(var insert):
            dragInsert(&insert, to: p)
            self.drag = .insert(insert)
        }
    }

    /// Drags a keyframe diamond to a new local time, clamped to the
    /// segment's own duration.
    private func applyKeyframeRetime(selection: VideoSelection, keyframeID: UUID, to localTime: Double) {
        document.edit([.render]) { project in
            switch selection {
            case .annotation(let id):
                guard let seg = project.annotations.first(where: { $0.id == id }) else { return }
                let clamped = min(max(0, localTime), seg.duration)
                seg.keyframes = VideoKeyframeEditing.movingKeyframe(id: keyframeID, to: clamped, in: seg.keyframes)
            case .overlay(let id):
                guard let seg = project.overlays.first(where: { $0.id == id }) else { return }
                let clamped = min(max(0, localTime), seg.duration)
                seg.keyframes = VideoKeyframeEditing.movingKeyframe(id: keyframeID, to: clamped, in: seg.keyframes)
            default:
                break
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        switch drag {
        case .scrub: delegate?.timelineDidEndScrub(self)
        case .insert(let insert) where insert.part == .scrubber: delegate?.timelineDidEndScrub(self)
        default:
            if case .insert(let insert) = drag { endInsertDrag(insert) }
            if let start = dragStartOriginX, abs(visibleOriginX - start) > Self.userScrollTolerance {
                suspendFollowing()
            }
            dragStartOriginX = nil
            document.endGesture()
        }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    private func clampTime(_ t: Double) -> Double { min(max(0, t), document.duration) }

    /// Shortest edge-drag length for a selection type. Most lanes share the
    /// same feel; annotations use their own model minimum.
    private static func minDragLength(for selection: VideoSelection) -> Double {
        switch selection {
        case .annotation: return VideoAnnotationSegment.minDuration
        case .overlay: return VideoOverlaySegment.minDuration
        case .audio: return VideoAudioClip.minDuration
        case .cameraLayout: return VideoCameraLayoutSegment.minDuration
        default: return 0.2
        }
    }

    /// Items that sit at one moment of the recording and use none of its time.
    private static func isMoment(_ selection: VideoSelection) -> Bool {
        switch selection {
        case .freeze, .insert, .marker: return true
        default: return false
        }
    }

    /// Snaps to the playhead, trim edges and other item edges within 7 pt.
    func snap(_ t: Double, excluding: VideoSelection?, toPlayhead: Bool = true) -> Double {
        let threshold = Double(7 / effectivePointsPerSecond)
        var candidates = [document.project.trimStart, document.project.trimEnd, 0, document.duration]
        if toPlayhead, let playhead = delegate?.timelineCurrentTime(self) { candidates.append(playhead) }
        for item in items where item.selection != excluding {
            candidates.append(item.start)
            // A moment's end is output time, not a place on the recording.
            if !Self.isMoment(item.selection) { candidates.append(item.end) }
        }
        var best = t
        var bestDistance = threshold
        for c in candidates where abs(c - t) < bestDistance {
            best = c
            bestDistance = abs(c - t)
        }
        return best
    }

    /// What dragging an item changes: only cuts, speed, freezes and inserts
    /// reshape the edited timeline; everything else just moves on it.
    static func dragChange(for selection: VideoSelection) -> VideoEditChange {
        switch selection {
        // A drawing can carry the freeze that holds the video while it shows.
        case .cut, .speed, .freeze, .annotation, .insert: return [.segments, .render, .timing]
        case .zoom, .censor, .text, .caption, .overlay, .audio, .cameraLayout: return [.segments, .render]
        // Markers are never in the picture.
        case .marker: return [.segments]
        }
    }

    /// Writes a dragged range back to the model, preventing overlaps where
    /// the renderer requires exclusivity (zooms, speeds).
    private func apply(selection: VideoSelection, start: Double, end: Double, edge: Edge) {
        document.edit(Self.dragChange(for: selection)) { project in
            switch selection {
            case .zoom(let id):
                guard let z = project.zooms.first(where: { $0.id == id }) else { return }
                let others = project.zooms.filter { $0.id != id }.map { ($0.startTime, $0.endTime) }
                let (s, e) = Self.resolve(start: start, end: end, edge: edge, others: others,
                                          fallback: (z.startTime, z.endTime))
                z.startTime = s; z.endTime = e
            case .speed(let id):
                guard let seg = project.speeds.first(where: { $0.id == id }) else { return }
                let others = project.speeds.filter { $0.id != id }.map { ($0.startTime, $0.endTime) }
                let (s, e) = Self.resolve(start: start, end: end, edge: edge, others: others,
                                          fallback: (seg.startTime, seg.endTime))
                seg.startTime = s; seg.endTime = e
            case .cut(let id):
                guard let seg = project.cuts.first(where: { $0.id == id }) else { return }
                seg.startTime = start; seg.endTime = end
            case .freeze(let id):
                guard let seg = project.freezes.first(where: { $0.id == id }) else { return }
                if edge == .body { seg.atTime = min(max(0, start), document.duration - 0.01) }
            case .censor(let id):
                guard let seg = project.censors.first(where: { $0.id == id }) else { return }
                seg.startTime = start; seg.endTime = end
            case .text(let id):
                guard let seg = project.texts.first(where: { $0.id == id }) else { return }
                seg.startTime = start; seg.endTime = end
            case .annotation(let id):
                guard let seg = project.annotations.first(where: { $0.id == id }) else { return }
                // `holdTime` moves with `startTime`; keep an attached "hold
                // video while shown" freeze with it, in the same undo step.
                let oldHold = seg.holdTime
                let oldStart = seg.startTime
                seg.startTime = start; seg.endTime = end
                // Keys are relative to `startTime`, so a body move (both
                // edges shift together) needs no change. Trimming the start
                // edge keeps keys at the same absolute moment; trimming the
                // end edge drops keys past the new end.
                switch edge {
                case .start: seg.keyframes = VideoKeyframeEditing.shiftedForStartTrim(seg.keyframes, delta: start - oldStart)
                case .end: seg.keyframes = VideoKeyframeEditing.trimmedForEndTrim(seg.keyframes, newDuration: seg.duration)
                case .body: break
                }
                document.relocateAnnotationFreeze(in: project, from: oldHold, to: seg.holdTime)
            case .caption(let id):
                guard let i = project.captions.firstIndex(where: { $0.id == id }) else { return }
                project.captions[i].startTime = start; project.captions[i].endTime = end
            case .overlay(let id):
                guard let seg = project.overlays.first(where: { $0.id == id }) else { return }
                switch edge {
                case .body:
                    seg.startTime = start
                case .end:
                    seg.duration = VideoOverlayEditing.resizedDuration(proposedEnd: end, startTime: seg.startTime,
                                                                       minDuration: VideoOverlaySegment.minDuration,
                                                                       maxDuration: seg.maxDuration)
                    seg.keyframes = VideoKeyframeEditing.trimmedForEndTrim(seg.keyframes, newDuration: seg.duration)
                case .start:
                    // The out point (`mediaStart + duration`) stays pinned;
                    // recomputing from the segment's own current fields each
                    // call keeps repeated drag updates and clamp boundaries
                    // consistent without needing a separate drag-begin snapshot.
                    let trim = VideoOverlayEditing.trimHead(kind: seg.kind, proposedStart: start, originalStart: seg.startTime,
                                                            originalMediaStart: seg.mediaStart, originalDuration: seg.duration,
                                                            minDuration: VideoOverlaySegment.minDuration)
                    let delta = trim.startTime - seg.startTime
                    seg.startTime = trim.startTime
                    seg.mediaStart = trim.mediaStart
                    seg.duration = trim.duration
                    // Keeps keys at the same absolute moment — same
                    // start-trim shift as an annotation's, expressed in the
                    // same seconds `duration`/keyframe times already use.
                    seg.keyframes = VideoKeyframeEditing.shiftedForStartTrim(seg.keyframes, delta: delta)
                }
            // Dragged by its block (`dragInsert`).
            case .insert: break
            case .audio(let id):
                guard let seg = project.audioClips.first(where: { $0.id == id }) else { return }
                switch edge {
                case .body:
                    seg.startTime = start
                case .end:
                    seg.duration = VideoOverlayEditing.resizedDuration(proposedEnd: end, startTime: seg.startTime,
                                                                       minDuration: VideoAudioClip.minDuration,
                                                                       maxDuration: seg.maxDuration)
                case .start:
                    // A looping clip can always start earlier; its sound
                    // begins at the same place in the file.
                    let trim = VideoOverlayEditing.trimHead(kind: seg.loops ? .image : .video, proposedStart: start,
                                                            originalStart: seg.startTime, originalMediaStart: seg.mediaStart,
                                                            originalDuration: seg.duration,
                                                            minDuration: VideoAudioClip.minDuration)
                    seg.startTime = trim.startTime
                    if !seg.loops { seg.mediaStart = trim.mediaStart }
                    seg.duration = trim.duration
                }
            case .cameraLayout(let id):
                guard let seg = project.cameraLayouts.first(where: { $0.id == id }) else { return }
                let others = project.cameraLayouts.filter { $0.id != id }.map { ($0.startTime, $0.endTime) }
                let (s, e) = Self.resolve(start: start, end: end, edge: edge, others: others,
                                          fallback: (seg.startTime, seg.endTime))
                seg.startTime = s; seg.endTime = e
            case .marker(let id):
                guard let i = project.markers.firstIndex(where: { $0.id == id }) else { return }
                project.markers[i].time = min(max(0, start), document.duration)
                project.markers.sort { $0.time < $1.time }
            }
        }
    }

    /// Keeps a range from overlapping `others`: moves stop at neighbors,
    /// resizes stop at the nearest boundary.
    static func resolve(start: Double, end: Double, edge: Edge, others: [(Double, Double)],
                        fallback: (Double, Double)) -> (Double, Double) {
        let overlaps = { (s: Double, e: Double) in others.contains { $0.0 < e - 0.0001 && $0.1 > s + 0.0001 } }
        guard overlaps(start, end) else { return (start, end) }
        switch edge {
        case .start:
            let limit = others.filter { $0.1 <= fallback.1 + 0.0001 && $0.1 <= end }.map(\.1).filter { $0 <= end }.max() ?? start
            return (max(start, limit), end)
        case .end:
            let limit = others.filter { $0.0 >= fallback.0 - 0.0001 }.map(\.0).filter { $0 >= start }.min() ?? end
            return (start, min(end, limit))
        case .body:
            return fallback
        }
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        if let (index, keyframeID) = hitKeyframe(at: p) {
            document.select(items[index].selection)
            return keyframeMenu(selection: items[index].selection, keyframeID: keyframeID)
        }
        if let (index, _) = hitItem(at: p) {
            document.select(items[index].selection)
            return (window?.windowController as? VideoEditorWindowController)?.menu(for: items[index].selection)
        }
        let t = clampTime(time(for: p.x))
        let menu = NSMenu()
        let entries: [(String, Lane, String)] = [
            (L("Add Zoom Here"), .zoom, "plus.magnifyingglass"),
            (L("Add Cut Here"), .edits, "scissors"),
            (L("Add Text Here"), .overlays, "textformat"),
        ]
        for (title, lane, symbol) in entries {
            let item = NSMenuItem(title: title, action: #selector(addFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.image = VideoEditorStyle.symbol(symbol, size: 12)
            item.representedObject = [lane.rawValue, t] as [Any]
            menu.addItem(item)
        }
        return menu
    }

    @objc private func addFromMenu(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [Any], let raw = values.first as? Int,
              let lane = Lane(rawValue: raw), let t = values.last as? Double else { return }
        delegate?.timeline(self, add: lane, at: t)
    }

    private struct KeyframeMenuPayload {
        let selection: VideoSelection
        let keyframeID: UUID
        let easing: VideoKeyframe.Easing?
    }

    private func keyframeMenu(selection: VideoSelection, keyframeID: UUID) -> NSMenu {
        let menu = NSMenu()
        let easingMenu = NSMenu()
        let easings: [(VideoKeyframe.Easing, String)] = [(.linear, L("Linear")), (.easeIn, L("Ease In")), (.easeOut, L("Ease Out")),
                                                         (.easeInOut, L("Ease In/Out")), (.hold, L("Hold"))]
        for (easing, title) in easings {
            let item = NSMenuItem(title: title, action: #selector(setKeyframeEasing(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = KeyframeMenuPayload(selection: selection, keyframeID: keyframeID, easing: easing)
            easingMenu.addItem(item)
        }
        let easingItem = NSMenuItem(title: L("Easing"), action: nil, keyEquivalent: "")
        easingItem.submenu = easingMenu
        menu.addItem(easingItem)
        menu.addItem(.separator())
        let delete = NSMenuItem(title: L("Delete Keyframe"), action: #selector(deleteKeyframe(_:)), keyEquivalent: "")
        delete.target = self
        delete.representedObject = KeyframeMenuPayload(selection: selection, keyframeID: keyframeID, easing: nil)
        menu.addItem(delete)
        return menu
    }

    @objc private func setKeyframeEasing(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? KeyframeMenuPayload, let easing = payload.easing else { return }
        document.edit([.render]) { project in
            switch payload.selection {
            case .annotation(let id):
                guard let seg = project.annotations.first(where: { $0.id == id }),
                      let i = seg.keyframes.firstIndex(where: { $0.id == payload.keyframeID }) else { return }
                seg.keyframes[i].easing = easing
            case .overlay(let id):
                guard let seg = project.overlays.first(where: { $0.id == id }),
                      let i = seg.keyframes.firstIndex(where: { $0.id == payload.keyframeID }) else { return }
                seg.keyframes[i].easing = easing
            default:
                break
            }
        }
    }

    @objc private func deleteKeyframe(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? KeyframeMenuPayload else { return }
        document.edit([.render]) { project in
            switch payload.selection {
            case .annotation(let id):
                guard let seg = project.annotations.first(where: { $0.id == id }), seg.keyframes.count > 1 else { return }
                seg.keyframes = VideoKeyframeEditing.deletingKeyframe(id: payload.keyframeID, in: seg.keyframes)
            case .overlay(let id):
                guard let seg = project.overlays.first(where: { $0.id == id }), seg.keyframes.count > 1 else { return }
                seg.keyframes = VideoKeyframeEditing.deletingKeyframe(id: payload.keyframeID, in: seg.keyframes)
            default:
                break
            }
        }
    }

    // MARK: Keyboard and zoom

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117:
            document.deleteSelection()
        default:
            nextResponder?.keyDown(with: event)
        }
    }

    override func magnify(with event: NSEvent) {
        // Pinching zooms around the pointer, away from the playhead.
        suspendFollowing()
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil).x)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            suspendFollowing()
            let factor = 1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
            zoom(by: factor, around: convert(event.locationInWindow, from: nil).x)
            return
        }
        // Scrolling sideways moves away from the playhead; scrolling only
        // vertically just shows other lanes. Judge by where the view went:
        // trackpad deltas carry sideways noise even on a vertical swipe.
        let before = visibleOriginX
        super.scrollWheel(with: event)
        if abs(visibleOriginX - before) > Self.userScrollTolerance { suspendFollowing() }
    }

    /// Changes horizontal zoom, keeping the time under `anchorX` in place.
    func zoom(by factor: CGFloat, around anchorX: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let anchorTime = time(for: anchorX)
        let visibleOffset = anchorX - scroll.contentView.bounds.minX
        let fit = fitPointsPerSecond
        let current = effectivePointsPerSecond
        let next = min(400, max(fit, current * factor))
        pointsPerSecond = next <= fit * 1.001 ? 0 : next
        // Resize the scrollable document before scrolling to the anchor.
        onZoomChange?()
        let newX = x(for: anchorTime) - visibleOffset
        scroll.contentView.scroll(to: NSPoint(x: max(0, newX), y: scroll.contentView.bounds.minY))
        scroll.reflectScrolledClipView(scroll.contentView)
        // The last playhead position was measured at the old scale, and so
        // was the start of a live scroll in progress.
        lastPlayheadX = nil
        if isLiveScrolling { liveScrollOriginX = visibleOriginX }
        requestThumbnailsIfNeeded()
    }

    var onZoomChange: (() -> Void)?

    // MARK: Following the playhead

    /// Playback scrolls the zoomed timeline only while this is true (#506).
    /// Moving the view sideways (a scroll, a scroller drag, a drag that
    /// autoscrolls) or zooming around the pointer turns it off; scrolling
    /// only vertically, to see other lanes, or clicking an item does not.
    /// Play, an explicit seek, or the playhead coming back into view turns
    /// it on again.
    private(set) var followsPlayhead = true
    private var lastPlayheadX: CGFloat?
    /// The view's x origin when the current live scroll began, moved along
    /// with any page playback made meanwhile; nil outside a live scroll.
    private var liveScrollOriginX: CGFloat?
    /// The view's x origin when an item or trim drag began.
    private var dragStartOriginX: CGFloat?
    private var lastUserScroll: TimeInterval = -.infinity
    private var liveScrollObservers: [NSObjectProtocol] = []
    /// After the user scrolls, playback waits this long before following a
    /// playhead that is back in view, so a page never lands mid-gesture.
    static let followResumeDelay: TimeInterval = 0.6
    /// Sideways movement up to this (points) is not a user scroll.
    static let userScrollTolerance: CGFloat = 0.5

    private var isLiveScrolling: Bool { liveScrollOriginX != nil }
    private var visibleOriginX: CGFloat { enclosingScrollView?.contentView.bounds.minX ?? 0 }

    /// The user took over the view: stop following until they ask again.
    private func suspendFollowing() {
        followsPlayhead = false
        lastUserScroll = ProcessInfo.processInfo.systemUptime
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        observeLiveScrolling()
    }

    /// Live scrolls cover trackpad gestures, momentum and scroller drags,
    /// none of which pass through `scrollWheel(with:)` reliably.
    private func observeLiveScrolling() {
        liveScrollObservers.forEach { NotificationCenter.default.removeObserver($0) }
        liveScrollObservers = []
        guard let scroll = enclosingScrollView else { return }
        let center = NotificationCenter.default
        liveScrollObservers.append(center.addObserver(forName: NSScrollView.willStartLiveScrollNotification,
                                                      object: scroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveScrollWillStart() }
        })
        liveScrollObservers.append(center.addObserver(forName: NSScrollView.didLiveScrollNotification,
                                                      object: scroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveScrollDidMove() }
        })
        liveScrollObservers.append(center.addObserver(forName: NSScrollView.didEndLiveScrollNotification,
                                                      object: scroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveScrollDidEnd() }
        })
    }

    private func liveScrollWillStart() {
        liveScrollOriginX = visibleOriginX
    }

    /// A live scroll that moved the view sideways is the user taking over;
    /// a vertical one keeps following.
    private func liveScrollDidMove() {
        guard let start = liveScrollOriginX, abs(visibleOriginX - start) > Self.userScrollTolerance else { return }
        suspendFollowing()
    }

    private func liveScrollDidEnd() {
        // Restarts the resume delay at the end of a sideways scroll.
        liveScrollDidMove()
        liveScrollOriginX = nil
    }

    /// Playback tick: pages forward while following, never backward, and
    /// follows again once the playhead is back in view.
    func revealPlayhead(time: Double) {
        let x = x(for: time)
        defer { lastPlayheadX = x }
        guard drag == nil, pointsPerSecond > 0, let scroll = enclosingScrollView else { return }
        let visible = scroll.contentView.bounds
        if !followsPlayhead, !isLiveScrolling,
           ProcessInfo.processInfo.systemUptime - lastUserScroll >= Self.followResumeDelay,
           PlayheadFollowPolicy.isInView(visible: visible, playheadX: x) {
            followsPlayhead = true
        }
        guard let origin = PlayheadFollowPolicy.newOrigin(visible: visible, playheadX: x, previousX: lastPlayheadX,
                                                          follows: followsPlayhead) else { return }
        scrollTimeline(toX: origin)
    }

    /// Play or an explicit seek (keys, buttons, a click on the ruler): follow
    /// the playhead again and bring it into view once, in either direction.
    func followPlayhead(time: Double) {
        guard drag == nil else { return }
        followsPlayhead = true
        let x = x(for: time)
        lastPlayheadX = x
        guard pointsPerSecond > 0, let scroll = enclosingScrollView,
              let origin = PlayheadFollowPolicy.revealOrigin(visible: scroll.contentView.bounds, playheadX: x) else { return }
        scrollTimeline(toX: origin)
    }

    private func scrollTimeline(toX originX: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let x = min(max(0, originX), max(0, frame.width - clip.bounds.width))
        // At the end of the take the view can't move further: don't keep trying.
        let before = clip.bounds.minX
        guard abs(x - before) > 0.5 else { return }
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        // A page during a vertical live scroll is not the user's movement.
        if let start = liveScrollOriginX { liveScrollOriginX = start + (clip.bounds.minX - before) }
    }

    #if VIDEO_EDITOR_PROBE
    var probeFollowDescription: String {
        let visible = enclosingScrollView?.contentView.bounds ?? .zero
        return String(format: "scrollX=%.1f visibleWidth=%.1f width=%.1f pps=%.1f follows=%@", visible.minX,
                      visible.width, frame.width, pointsPerSecond, followsPlayhead ? "true" : "false")
    }
    #endif
}

// MARK: - Playhead following

/// Where the zoomed timeline scrolls to keep the playhead in view during
/// playback (#506). Pure, so the rules are testable without a window.
nonisolated enum PlayheadFollowPolicy {
    /// Playback pages forward once the playhead is this close to the right edge.
    static let edgeMargin: CGFloat = 40
    /// A page moves the view by about this fraction of its width, the way
    /// Final Cut pages: the playhead lands near the left edge.
    static let pageFraction: CGFloat = 0.8

    /// Scroll origin for a playback tick, or nil to stay put. Ticks scroll
    /// only while following and only forward: when the playhead, moving
    /// forward, is past the right margin, so they never undo a user's scroll.
    /// A playhead already past it (the window narrowed, or it got there
    /// during a drag) is paged to as well; at the end of the take the view
    /// can't move, which the caller detects.
    static func newOrigin(visible: CGRect, playheadX: CGFloat, previousX: CGFloat?, follows: Bool) -> CGFloat? {
        guard follows, visible.width > edgeMargin else { return nil }
        let edge = visible.maxX - edgeMargin
        guard playheadX > edge else { return nil }
        if let previousX, previousX > playheadX { return nil }
        return max(visible.minX, playheadX - lead(visible.width))
    }

    /// Scroll origin for play or an explicit seek: a playhead outside the
    /// view (or under the right margin) is revealed once, in either direction.
    static func revealOrigin(visible: CGRect, playheadX: CGFloat) -> CGFloat? {
        guard visible.width > edgeMargin, !isInView(visible: visible, playheadX: playheadX) else { return nil }
        return max(0, playheadX - lead(visible.width))
    }

    /// Inside the view and clear of the right margin: following can resume
    /// there without an immediate page.
    static func isInView(visible: CGRect, playheadX: CGFloat) -> Bool {
        playheadX >= visible.minX && playheadX <= visible.maxX - edgeMargin
    }

    /// Where the zoom keys and buttons zoom around: the playhead while it is
    /// on screen, else the middle of what the user scrolled to, which an
    /// off-screen anchor would drag somewhere neither of them is.
    static func zoomAnchor(visible: CGRect, playheadX: CGFloat) -> CGFloat {
        playheadX >= visible.minX && playheadX <= visible.maxX ? playheadX : visible.midX
    }

    private static func lead(_ width: CGFloat) -> CGFloat { width * (1 - pageFraction) }
}

// MARK: - Lane gutter

/// Fixed icons at the left of each lane.
final class VideoTimelineGutter: NSView {
    weak var timeline: VideoTimelineView?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        VideoEditorStyle.panel.setFill()
        bounds.fill()
        guard let timeline else { return }
        let offset = (timeline.enclosingScrollView?.contentView.bounds.minY ?? 0)
        let symbols: [VideoTimelineView.Lane: String] = [.clip: "film", .zoom: "plus.magnifyingglass", .edits: "scissors",
            .overlays: "textformat", .camera: "person.crop.square", .audio: "music.note", .captions: "captions.bubble"]
        for (lane, rect) in timeline.laneLayout {
            guard let name = symbols[lane], let image = VideoEditorStyle.symbol(name, size: 12)?.tinted(VideoEditorStyle.textTertiary) else { continue }
            let y = rect.minY - offset + min(rect.height, VideoTimelineView.laneHeight) / 2
            image.draw(in: NSRect(x: (bounds.width - image.size.width) / 2, y: y - image.size.height / 2,
                                  width: image.size.width, height: image.size.height))
        }
    }
}

// MARK: - Helpers

private final class TimelineThumbnailCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [(time: Double, image: CGImage)] = []
    private let count: Int
    private var lastPublished = 0

    init(count: Int) { self.count = count }

    /// Returns a sorted batch periodically (progressive loading).
    func add(time: Double, image: CGImage) -> [(time: Double, image: CGImage)]? {
        lock.lock()
        defer { lock.unlock() }
        images.append((time, image))
        guard images.count - lastPublished >= max(1, count / 8) || images.count == count else { return nil }
        lastPublished = images.count
        return images.sorted { $0.time < $1.time }
    }
}

/// The asset is only read by the detached waveform worker.
private struct WaveformInput: @unchecked Sendable {
    nonisolated(unsafe) let asset: AVAsset
}

enum VideoWaveform {
    /// Peak amplitudes (0…1) of the first audio track in `buckets` buckets.
    nonisolated static func peaks(asset: AVAsset, duration: Double, buckets: Int) -> [Float] {
        guard duration > 0, let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        // Low sample rate: a waveform needs peaks, not fidelity.
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                                       AVLinearPCMIsNonInterleaved: false]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        var peaks = [Float](repeating: 0, count: buckets)
        let samplesPerBucket = max(1.0, duration * 8000 / Double(buckets))
        var index = 0.0
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); return [] }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == noErr, let pointer else { continue }
            let count = length / 2
            pointer.withMemoryRebound(to: Int16.self, capacity: count) { samples in
                for i in 0..<count {
                    let bucket = min(buckets - 1, Int(index / samplesPerBucket))
                    let value = Float(abs(Int32(samples[i]))) / 32768
                    if value > peaks[bucket] { peaks[bucket] = value }
                    index += 1
                }
            }
        }
        // Perceptual scaling so quiet speech still shows.
        let maxPeak = max(0.05, peaks.max() ?? 1)
        return peaks.map { sqrt(min(1, $0 / maxPeak)) }
    }
}

extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }
}
