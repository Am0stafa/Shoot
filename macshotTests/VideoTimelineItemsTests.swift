import AppKit
import XCTest

/// A crowded timeline: whatever is on it can be read, or says what it is when
/// the pointer rests on it, and the pointer finds it.
@MainActor
final class VideoTimelineItemsTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var timeline: VideoTimelineView!
    private var scroll: NSScrollView!

    /// Four seconds of recording at 100 points a second.
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        document = try await InsertFixture.document(in: directory)
        timeline = VideoTimelineView(document: document)
        let width = VideoTimelineView.leadingInset + 400 + VideoTimelineView.trailingInset
        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        scroll.documentView = timeline
        timeline.fitWidth = width
        timeline.setFrameSize(NSSize(width: width, height: 400))
        XCTAssertEqual(timeline.effectivePointsPerSecond, 100, accuracy: 0.5)
    }

    override func tearDown() async throws {
        timeline?.tearDown()
        document?.saveNow(synchronously: true)
        timeline = nil
        scroll = nil
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func edit(_ change: (VideoProject) -> Void) { document.edit([.segments, .timing, .render], change) }

    private func item(_ selection: VideoSelection) throws -> VideoTimelineView.Item {
        try XCTUnwrap(timeline.items.first { $0.selection == selection })
    }

    private func pixels(_ rect: NSRect) throws -> [[Int]] {
        let rep = try XCTUnwrap(timeline.bitmapImageRepForCachingDisplay(in: rect))
        timeline.cacheDisplay(in: rect, to: rep)
        return (0..<rep.pixelsHigh).map { y in
            (0..<rep.pixelsWide).map { x in
                let color = rep.colorAt(x: x, y: y)
                return Int(((color?.redComponent ?? 0) * 255).rounded()) << 16 | Int(((color?.greenComponent ?? 0) * 255).rounded()) << 8
                    | Int(((color?.blueComponent ?? 0) * 255).rounded())
            }
        }
    }

    // MARK: Markers

    func testTheRulersTimesStayReadableHoweverManyMarkersThereAre() throws {
        let times = NSRect(x: 0, y: 0, width: 438, height: VideoTimelineView.flagTop)
        for zoom in [0, 170, 400] as [CGFloat] {
            timeline.pointsPerSecond = zoom
            edit { $0.markers = [] }
            let without = try pixels(times)
            XCTAssertGreaterThan(Set(without.joined()).count, 2, "the times are there")
            edit { $0.markers = (0..<40).map { VideoMarker(time: Double($0) * 0.1, title: $0 % 3 == 0 ? "" : "Step \($0)") } }
            XCTAssertEqual(try pixels(times), without, "at \(zoom) points a second")
        }
    }

    func testTheTimesEndAboveTheFlags() throws {
        edit { $0.markers = [] }
        // Down to where the ticks begin, right of the playhead, there is only the background.
        let below = try pixels(NSRect(x: 40, y: 13, width: 398, height: 5))
        XCTAssertEqual(Set(below.joined()).count, 1)
    }

    func testAFlagStandsAtItsMomentWithItsPoleDownToTheClip() throws {
        let intro = VideoMarker(time: 1, title: "Intro"), end = VideoMarker(time: 3.9, title: "The end of it all")
        edit { $0.markers = [end, intro] }
        let first = timeline.itemRect(try item(.marker(intro.id))), last = timeline.itemRect(try item(.marker(end.id)))
        XCTAssertEqual(first.minX, timeline.x(for: 1) - 1, accuracy: 0.01)
        XCTAssertGreaterThan(first.width, 25)
        XCTAssertEqual(last.maxX, timeline.x(for: 3.9) + 1, accuracy: 0.01, "to the left of its pole, or its name would be cut off")
        XCTAssertLessThan(first.maxX, last.minX)
        XCTAssertEqual(first.maxY, VideoTimelineView.flagTop + VideoTimelineView.flagHeight)
        XCTAssertLessThanOrEqual(first.maxY, timeline.laneRect(.clip).minY - 4, "the trim handles' reach begins there")
        let pole = try pixels(NSRect(x: timeline.x(for: 1) - 1, y: first.maxY, width: 1, height: timeline.laneRect(.clip).minY - first.maxY))
        XCTAssertEqual(Set(pole.joined()).count, 1)
        XCTAssertNotEqual(pole[0][0], try pixels(NSRect(x: timeline.x(for: 1) + 20, y: first.maxY, width: 1, height: 1))[0][0])
    }

    // MARK: The pointer

    /// The rule for what is under the pointer, item by item.
    private func hit(_ p: NSPoint) -> VideoSelection? {
        let items = timeline.items.filter { $0.selection == document.selection } + timeline.items.filter { $0.selection != document.selection }
        return items.first { item in
            let rect = timeline.itemRect(item)
            guard rect.insetBy(dx: -4, dy: 0).contains(p) else { return false }
            return item.isPoint || abs(p.x - rect.minX) <= 6 || abs(p.x - rect.maxX) <= 6 || rect.contains(p)
        }?.selection
    }

    func testThePointerFindsWhatIsUnderIt() throws {
        func random(_ range: ClosedRange<Double>) -> Double { Double.random(in: range) }
        edit { p in
            p.zooms = (0..<30).map { VideoZoomSegment(startTime: Double($0) * 0.13, endTime: Double($0) * 0.13 + 0.12) }
            p.cuts = (0..<12).map { _ in let start = random(0...3.5); return VideoCutSegment(startTime: start, endTime: start + random(0.05...0.5)) }
            p.freezes = (0..<4).map { _ in VideoFreezeSegment(atTime: random(0.1...3.9), holdDuration: random(0.1...2)) }
            p.texts = (0..<12).map { _ in let start = random(0...3); return VideoTextSegment(startTime: start, endTime: start + random(0.1...1)) }
            p.markers = (0..<15).map { VideoMarker(time: random(0...4), title: $0 % 2 == 0 ? "" : "Marker \($0)") }
            p.inserts = [1.0, 1.0, 3.9].map { VideoInsertSegment(kind: .card, atTime: $0, duration: 2) }
        }
        XCTAssertEqual(timeline.items.count, 76)
        var found = 0
        for zoom in [0, 60, 400] as [CGFloat] {
            timeline.pointsPerSecond = zoom
            for selection in [nil, timeline.items[3].selection, timeline.items[40].selection, timeline.items[70].selection] {
                document.select(selection)
                for _ in 0..<500 {
                    let p = NSPoint(x: random(0...Double(timeline.x(for: 4.2))), y: random(0...260))
                    let hit = hit(p)
                    XCTAssertEqual(timeline.hitItem(at: p).map { timeline.items[$0.0].selection }, hit, "\(p) at \(zoom)")
                    found += hit == nil ? 0 : 1
                }
            }
        }
        XCTAssertGreaterThan(found, 1000, "most of it isn't empty")
    }

    func testAnItemIsFoundWhereItWasDraggedTo() throws {
        let marker = VideoMarker(time: 1)
        edit { $0.markers = [marker] }
        let before = NSPoint(x: timeline.x(for: 1) + 3, y: 20)
        XCTAssertEqual(timeline.hitItem(at: before)?.0, 0)
        edit { $0.markers[0].time = 2 }
        XCTAssertNil(timeline.hitItem(at: before))
        XCTAssertEqual(timeline.hitItem(at: NSPoint(x: timeline.x(for: 2) + 3, y: 20))?.0, 0)
        timeline.pointsPerSecond = 300
        XCTAssertEqual(timeline.hitItem(at: NSPoint(x: timeline.x(for: 2) + 3, y: 20))?.0, 0)
    }

    // MARK: Tooltips

    private func toolTip(_ selection: VideoSelection) throws -> String {
        let rect = timeline.itemRect(try item(selection))
        return timeline.view(timeline, stringForToolTip: 0, point: NSPoint(x: rect.midX, y: rect.midY), userData: nil)
    }

    private func isReadable(_ selection: VideoSelection) throws -> Bool {
        let item = try item(selection)
        return timeline.isReadable(item, in: timeline.itemRect(item))
    }

    func testAnItemTooNarrowForItsWordsSaysThemInItsTooltip() throws {
        let zoom = VideoZoomSegment(startTime: 1, endTime: 1.3, zoomLevel: 1.8, isAutomatic: true)
        let wide = VideoZoomSegment(startTime: 1.5, endTime: 3, zoomLevel: 2)
        let text = VideoTextSegment(startTime: 1, endTime: 1.4)
        text.text = "Open the settings\nof this page"
        let unnamed = VideoMarker(time: 0.5), named = VideoMarker(time: 2, title: "A marker with a name that is far too long for its flag")
        edit { $0.zooms = [zoom, wide]; $0.texts = [text]; $0.markers = [unnamed, named] }
        XCTAssertFalse(try isReadable(.zoom(zoom.id)))
        XCTAssertEqual(try toolTip(.zoom(zoom.id)), "Zoom 1.8× · Auto")
        XCTAssertTrue(try isReadable(.zoom(wide.id)), "a tooltip would only repeat it")
        XCTAssertFalse(try isReadable(.text(text.id)))
        XCTAssertEqual(try toolTip(.text(text.id)), "Open the settings of this page")
        XCTAssertFalse(try isReadable(.marker(unnamed.id)))
        XCTAssertEqual(try toolTip(.marker(unnamed.id)), L("Timeline Marker"))
        XCTAssertFalse(try isReadable(.marker(named.id)))
        XCTAssertEqual(try toolTip(.marker(named.id)), named.title)
        timeline.pointsPerSecond = 400
        XCTAssertTrue(try isReadable(.zoom(zoom.id)), "zoomed in it has the room")
        XCTAssertEqual(timeline.view(timeline, stringForToolTip: 0, point: NSPoint(x: 3, y: 200), userData: nil), "")
    }

    // MARK: A cut that waits for its other end

    func testThePendingCutReachesFromItsStartToThePlayhead() {
        let range = timeline.cutting.range, edge = timeline.cutting.edge
        XCTAssertTrue(range.isHidden && edge.isHidden)
        timeline.updatePlayhead(time: 1)
        timeline.cutStart = 1
        timeline.updatePlayhead(time: 2.5)
        XCTAssertFalse(range.isHidden || edge.isHidden)
        XCTAssertEqual(range.frame.minX, timeline.x(for: 1), accuracy: 0.01)
        XCTAssertEqual(range.frame.maxX, timeline.x(for: 2.5), accuracy: 0.01)
        XCTAssertEqual(range.frame.height, timeline.laneRect(.clip).height, accuracy: 0.01)
        // Played back past where it began.
        timeline.updatePlayhead(time: 0.5)
        XCTAssertEqual(range.frame.minX, timeline.x(for: 0.5), accuracy: 0.01)
        XCTAssertEqual(range.frame.maxX, timeline.x(for: 1), accuracy: 0.01)
        XCTAssertEqual(edge.frame.midX, timeline.x(for: 1), accuracy: 0.01)
        timeline.cutStart = nil
        XCTAssertTrue(range.isHidden && edge.isHidden)
    }
}
