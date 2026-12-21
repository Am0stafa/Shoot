import AppKit
import XCTest

/// #506 in the real view: only moving the zoomed timeline sideways stops it
/// following the playhead. A vertical scroll to see other lanes, a click on an
/// item or a drag in place used to stop it too, and a playhead that then
/// crossed the right edge ran off the view for the rest of the take.
final class VideoTimelineFollowTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var timeline: VideoTimelineView!
    private var scroll: NSScrollView!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Ten seconds at 400 pt/s: a timeline far wider than its view.
        let url = try await RecordingMediaFixture.mixedMovie(in: directory, frameCount: 300)
        let snapshot = try VideoSourceSnapshot.prepare(url: url, deleteOnClose: false,
            workspaceRoot: directory.appendingPathComponent("working"),
            cleanupQueue: DispatchQueue(label: "macshot.tests.timeline-follow"))
        let prepared = try await PreparedVideoSource.load(snapshot)
        document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                       externalProjectsRoot: directory.appendingPathComponent("projects"))
        timeline = VideoTimelineView(document: document)
        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 120))
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.documentView = timeline
        timeline.fitWidth = 600
        timeline.pointsPerSecond = 400
        timeline.setFrameSize(NSSize(width: timeline.intrinsicContentSize.width, height: 400))
        scroll.tile()
    }

    override func tearDown() async throws {
        timeline?.tearDown()
        // Write any pending autosave now, inside the folder about to go.
        document?.saveNow(synchronously: true)
        timeline = nil
        scroll = nil
        document = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private var visible: NSRect { scroll.contentView.bounds }

    private func scrollClip(x: CGFloat? = nil, y: CGFloat? = nil) {
        scroll.contentView.scroll(to: NSPoint(x: x ?? visible.minX, y: y ?? visible.minY))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// A trackpad gesture or scroller drag, the way NSScrollView reports one.
    private func liveScroll(x: CGFloat? = nil, y: CGFloat? = nil) {
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scrollClip(x: x, y: y)
        center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    }

    private func time(atViewX offset: CGFloat) -> Double { timeline.time(for: visible.minX + offset) }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: timeline.convert(point, to: nil), modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testAVerticalScrollKeepsFollowing() {
        scrollClip(x: 1000)
        XCTAssertTrue(timeline.followsPlayhead)
        liveScroll(y: 60)
        XCTAssertEqual(visible.minY, 60, accuracy: 0.5, "the fixture must really scroll vertically")
        XCTAssertTrue(timeline.followsPlayhead, "a vertical scroll only shows other lanes")
    }

    func testASidewaysScrollStopsFollowingUntilAnExplicitSeek() {
        liveScroll(x: 1500)
        XCTAssertFalse(timeline.followsPlayhead)
        // A tick right away doesn't resume: the resume delay hasn't passed.
        timeline.revealPlayhead(time: time(atViewX: 100))
        XCTAssertFalse(timeline.followsPlayhead)
        XCTAssertEqual(visible.minX, 1500, accuracy: 0.5, "playback never undoes the user's scroll")
        timeline.followPlayhead(time: time(atViewX: 100))
        XCTAssertTrue(timeline.followsPlayhead)
    }

    func testPagingDuringAVerticalScrollIsNotTheUsersScroll() {
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        // Playback crosses the right edge mid-gesture and pages forward.
        timeline.revealPlayhead(time: time(atViewX: visible.width - 41))
        timeline.revealPlayhead(time: time(atViewX: visible.width - 30))
        XCTAssertGreaterThan(visible.minX, 0, "following pages forward")
        scrollClip(y: 40)
        center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        XCTAssertTrue(timeline.followsPlayhead)
    }

    func testAPlayheadPastTheEdgeOfANarrowedViewIsPagedTo() {
        timeline.revealPlayhead(time: time(atViewX: 500))
        // Leaving full screen: the view narrows past the playhead.
        scroll.setFrameSize(NSSize(width: 400, height: 120))
        scroll.tile()
        let t = time(atViewX: 502)
        timeline.revealPlayhead(time: t)
        XCTAssertTrue(PlayheadFollowPolicy.isInView(visible: visible, playheadX: timeline.x(for: t)),
                      "the playhead must not run off the narrowed view")
    }

    func testClickingAnItemKeepsFollowingAndADragThatScrollsStopsIt() throws {
        let zoom = VideoZoomSegment(startTime: 0.5, endTime: 1.0)
        document.edit([.segments, .render]) { $0.zooms.append(zoom) }
        let item = try XCTUnwrap(timeline.items.first { $0.selection == .zoom(zoom.id) })
        let rect = timeline.itemRect(item)
        let point = NSPoint(x: rect.midX, y: rect.midY)

        // A click (and a drag that stays in place) leaves the view alone.
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: point))
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: point.x + 2, y: point.y)))
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: point.x + 2, y: point.y)))
        XCTAssertEqual(document.selection, .zoom(zoom.id))
        XCTAssertTrue(timeline.followsPlayhead)

        // A drag that carries the view sideways (autoscroll) is the user moving it.
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: NSPoint(x: point.x + 2, y: point.y)))
        scrollClip(x: 300)
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: point.x + 302, y: point.y)))
        XCTAssertFalse(timeline.followsPlayhead)
    }
}
