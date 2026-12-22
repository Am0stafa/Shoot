import AppKit
import XCTest

/// ⌘D and the frame-by-frame nudge, on a four-second recording.
@MainActor
final class VideoItemCopiesTests: XCTestCase {
    private var directory: URL!
    private var document: VideoEditorDocument!
    private var timeline: VideoTimelineView!
    private var project: VideoProject { document.project }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        document = try await InsertFixture.document(in: directory)
        timeline = VideoTimelineView(document: document)
    }

    override func tearDown() async throws {
        timeline?.tearDown()
        document?.saveNow(synchronously: true)
        timeline = nil
        document = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func edit(_ change: (VideoProject) -> Void) { document.edit([.segments, .timing, .render], change) }

    @discardableResult
    private func duplicate(_ selection: VideoSelection) -> VideoSelection? { VideoItemCopies(document: document).duplicate(selection) }

    private func sound(at time: Double, for seconds: Double) -> VideoAudioClip {
        VideoAudioClip(kind: .music, fileName: "a.m4a", displayName: "a", startTime: time, duration: seconds, mediaDuration: seconds)
    }

    private func overlay(at time: Double, for seconds: Double) -> VideoOverlaySegment {
        VideoOverlaySegment(kind: .image, fileName: "a.png", displayName: "a", startTime: time, duration: seconds, mediaDuration: 0,
                            mediaSize: CGSize(width: 10, height: 10), rect: CGRect(x: 0, y: 0, width: 0.2, height: 0.2))
    }

    // MARK: Copies

    /// Everything an item is, except where it stands and what it is called.
    private func settings<Item: Encodable>(_ item: Item) throws -> NSDictionary {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? NSDictionary
        let all = NSMutableDictionary(dictionary: try XCTUnwrap(object))
        all.removeObjects(forKeys: ["id", "startTime", "endTime", "atTime", "time"])
        XCTAssertGreaterThan(all.count, 0)
        return all
    }

    func testACopyIsLikeItsOriginalAndStandsBehindIt() throws {
        let zoom = VideoZoomSegment(startTime: 0.5, endTime: 1.7, zoomLevel: 2.4, center: CGPoint(x: 0.2, y: 0.7), fadeIn: 0.2, fadeOut: 0.3)
        let speed = VideoSpeedSegment(startTime: 0.5, endTime: 1.5, speedFactor: 3)
        let text = VideoTextSegment(startTime: 0.5, endTime: 1.25, rect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.2), text: "Look")
        let censor = VideoCensorSegment(startTime: 0.5, endTime: 1.5, rect: CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.2), style: .solid)
        let layout = VideoCameraLayoutSegment(startTime: 0.5, endTime: 1.5, layout: .sideBySide)
        let caption = VideoCaptionSegment(startTime: 0.5, endTime: 1.5, text: "Hello there")
        edit {
            $0.zooms = [zoom]; $0.speeds = [speed]; $0.texts = [text]; $0.censors = [censor]; $0.cameraLayouts = [layout]; $0.captions = [caption]
        }
        func check<Item: VideoTimedItem>(_ items: KeyPath<VideoProject, [Item]>, _ original: Item, _ selection: (UUID) -> VideoSelection,
                                         line: UInt = #line) throws {
            let copied = duplicate(selection(original.id))
            let copy = try XCTUnwrap(project[keyPath: items].last, line: line)
            XCTAssertEqual(project[keyPath: items].count, 2, line: line)
            XCTAssertNotEqual(copy.id, original.id, line: line)
            XCTAssertEqual(copied, selection(copy.id), line: line)
            XCTAssertEqual(copy.startTime, original.endTime, accuracy: 0.0001, line: line)
            XCTAssertEqual(copy.endTime - copy.startTime, original.endTime - original.startTime, accuracy: 0.0001, line: line)
            XCTAssertEqual(try settings(copy), try settings(original), line: line)
        }
        try check(\.zooms, zoom) { .zoom($0) }
        try check(\.speeds, speed) { .speed($0) }
        try check(\.texts, text) { .text($0) }
        try check(\.censors, censor) { .censor($0) }
        try check(\.cameraLayouts, layout) { .cameraLayout($0) }
        try check(\.captions, caption) { .caption($0) }
        for _ in 0..<6 { document.undo() }
        XCTAssertEqual(project.zooms.count + project.speeds.count + project.texts.count + project.censors.count + project.cameraLayouts.count
            + project.captions.count, 6, "each copy is one undo step")
    }

    /// The word that is being said can light up, so its time goes where its
    /// caption goes.
    func testACaptionTakesTheTimesOfItsWordsAlong() throws {
        let words = [VideoCaptionWord(range: NSRange(location: 0, length: 5), start: 0.5, end: 0.9),
                     VideoCaptionWord(range: NSRange(location: 6, length: 5), start: 1, end: 1.4)]
        let caption = VideoCaptionSegment(startTime: 0.5, endTime: 1.5, text: "Hello there", words: words)
        edit { $0.captions = [caption] }
        func check(_ index: Int, _ starts: [Double], line: UInt = #line) {
            let found = project.captions[index].words.map(\.start.source)
            XCTAssertEqual(found.count, starts.count, line: line)
            for (found, start) in zip(found, starts) { XCTAssertEqual(found, start, accuracy: 0.001, line: line) }
        }
        XCTAssertNotNil(duplicate(.caption(caption.id)))
        check(1, [1.5, 2])
        timeline.nudge(.caption(caption.id), by: -0.25)
        check(0, [0.25, 0.75])
        timeline.apply(selection: .caption(caption.id), start: 0.4, end: 1.25, edge: .start)
        XCTAssertEqual(project.captions[0].startTime, 0.4)
        check(0, [0.25, 0.75])
    }

    /// Someone speaks over a frozen picture: there the recording stands still,
    /// and right behind such a caption is the place it has already.
    func testACaptionWithinAFreezeHasNoCopy() {
        var caption = VideoCaptionSegment(startTime: 2, endTime: 2, text: "Look here")
        (caption.startHeld, caption.endHeld) = (0.5, 1.5)
        edit { $0.freezes = [VideoFreezeSegment(atTime: 2, holdDuration: 3)]; $0.captions = [caption] }
        XCTAssertNil(duplicate(.caption(caption.id)))
        XCTAssertEqual(project.captions.count, 1)
    }

    func testZoomsGoToTheNextGapAndTextsStack() throws {
        let first = VideoZoomSegment(startTime: 0, endTime: 1.2, zoomLevel: 2), second = VideoZoomSegment(startTime: 1.5, endTime: 2.7, zoomLevel: 2)
        let texts = [VideoTextSegment(startTime: 0, endTime: 1), VideoTextSegment(startTime: 1, endTime: 2)]
        edit { $0.zooms = [first, second]; $0.texts = texts }
        XCTAssertNotNil(duplicate(.zoom(first.id)))
        XCTAssertEqual(try XCTUnwrap(project.zooms.last).startTime, 2.7, accuracy: 0.0001)
        XCTAssertNotNil(duplicate(.text(texts[0].id)))
        XCTAssertEqual(try XCTUnwrap(project.texts.last).startTime, 1, accuracy: 0.0001)
    }

    func testWithoutRoomNothingChanges() {
        let zoom = VideoZoomSegment(startTime: 1, endTime: 3, zoomLevel: 2)
        edit { $0.zooms = [zoom] }
        let before = project.encoded()
        XCTAssertNil(duplicate(.zoom(zoom.id)))
        XCTAssertEqual(project.encoded(), before)
        document.undo()
        XCTAssertTrue(project.zooms.isEmpty, "the refused copy left no undo step behind")
    }

    func testACopyStaysWithinTheTrimWhenItsOriginalIsThere() throws {
        let inside = VideoZoomSegment(startTime: 0, endTime: 1.2, zoomLevel: 2), outside = VideoTextSegment(startTime: 2.5, endTime: 3)
        edit { $0.trimEnd = 2; $0.zooms = [inside]; $0.texts = [outside] }
        XCTAssertNil(duplicate(.zoom(inside.id)), "behind the trim nobody would see it")
        XCTAssertNotNil(duplicate(.text(outside.id)))
        XCTAssertEqual(try XCTUnwrap(project.texts.last).startTime, 3, accuracy: 0.0001)
    }

    func testACopyOfSomethingAutomaticIsTheUsers() throws {
        let zoom = VideoZoomSegment(startTime: 0, endTime: 1.2, zoomLevel: 2, isAutomatic: true)
        let speed = VideoSpeedSegment(startTime: 0, endTime: 1, speedFactor: 4, automatic: .idle)
        let cut = VideoCutSegment(startTime: 2, endTime: 2.5, isAutomatic: true)
        edit { $0.zooms = [zoom]; $0.speeds = [speed]; $0.cuts = [cut] }
        for selection in [.zoom(zoom.id), .speed(speed.id), .cut(cut.id)] as [VideoSelection] { XCTAssertNotNil(duplicate(selection)) }
        XCTAssertEqual(project.zooms.map(\.isAutomatic), [true, false])
        XCTAssertEqual(project.speeds.map(\.automatic), [.idle, nil])
        XCTAssertEqual(project.cuts.map(\.isAutomatic), [true, false])
    }

    func testADrawingTakesItsHeldPictureAlong() throws {
        let drawing = VideoAnnotationSegment(startTime: 0.5, endTime: 1.5, canvasSize: CGSize(width: 320, height: 180), annotationData: Data("[]".utf8))
        edit { $0.annotations = [drawing]; $0.freezes = [VideoFreezeSegment(atTime: drawing.holdTime, holdDuration: 2)] }
        XCTAssertNotNil(duplicate(.annotation(drawing.id)))
        let copy = try XCTUnwrap(project.annotations.last)
        XCTAssertEqual(copy.startTime, 1.5, accuracy: 0.0001)
        XCTAssertEqual(project.freezes.map(\.holdDuration), [2, 2])
        XCTAssertEqual(try XCTUnwrap(project.freezes.last).atTime, copy.holdTime, accuracy: 0.0001)
        document.undo()
        XCTAssertEqual(project.annotations.count + project.freezes.count, 2, "both went in one step")
    }

    func testOverlaysAndSoundsFollowWhereTheirOriginalEndsInTheVideo() throws {
        let overlay = overlay(at: 0, for: 1), sound = sound(at: 0, for: 1)
        // One second of the video is two of the recording.
        edit { $0.speeds = [VideoSpeedSegment(startTime: 0, endTime: 4, speedFactor: 2)]; $0.overlays = [overlay]; $0.audioClips = [sound] }
        XCTAssertNotNil(duplicate(.overlay(overlay.id)))
        XCTAssertEqual(try XCTUnwrap(project.overlays.last).startTime, 2, accuracy: 0.001)
        XCTAssertNotNil(duplicate(.audio(sound.id)))
        XCTAssertEqual(try XCTUnwrap(project.audioClips.last).startTime, 2, accuracy: 0.001)
    }

    func testAnInsertPlaysTwiceInARow() throws {
        let first = InsertFixture.card(.red, title: "One", at: 1, for: 1), second = InsertFixture.card(.blue, title: "Two", at: 1, for: 1)
        edit { $0.inserts = [first, second] }
        let copy = try XCTUnwrap(duplicate(.insert(first.id)))
        XCTAssertEqual(project.inserts.map(\.card.title), ["One", "One", "Two"])
        XCTAssertEqual(copy, .insert(project.inserts[1].id))
        XCTAssertEqual(project.inserts.map(\.atTime), [1, 1, 1])
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: project), 7, accuracy: 0.001)
    }

    func testAFreezeAndAMarkerStandALittleLater() throws {
        let freeze = VideoFreezeSegment(atTime: 1, holdDuration: 0.5), marker = VideoMarker(time: 1, title: "Here")
        edit { $0.freezes = [freeze]; $0.markers = [marker, VideoMarker(time: 2)] }
        XCTAssertNotNil(duplicate(.freeze(freeze.id)))
        XCTAssertEqual(try XCTUnwrap(project.freezes.last).atTime, 1.5, accuracy: 0.0001)
        let copy = try XCTUnwrap(duplicate(.marker(marker.id)))
        XCTAssertEqual(project.markers.map(\.time), [1, 2, 3], "there is one at 2 already")
        XCTAssertEqual(copy, .marker(project.markers[2].id))
        XCTAssertEqual(project.markers[2].title, "Here")
    }

    // MARK: Moving frame by frame

    private let frame = 1.0 / 30

    func testANudgeMovesAnItemWithoutChangingItsLength() {
        let zoom = VideoZoomSegment(startTime: 1, endTime: 2.2, zoomLevel: 2, isAutomatic: true)
        let speed = VideoSpeedSegment(startTime: 1, endTime: 2, speedFactor: 4, automatic: .idle)
        edit { $0.zooms = [zoom]; $0.speeds = [speed] }
        timeline.nudge(.zoom(zoom.id), by: frame)
        timeline.nudge(.speed(speed.id), by: -10 * frame)
        XCTAssertEqual(project.zooms[0].startTime, 1 + frame, accuracy: 0.0001)
        XCTAssertEqual(project.zooms[0].endTime, 2.2 + frame, accuracy: 0.0001)
        XCTAssertEqual(project.speeds[0].startTime, 1 - 10 * frame, accuracy: 0.0001)
        XCTAssertEqual(project.speeds[0].endTime, 2 - 10 * frame, accuracy: 0.0001)
        XCTAssertFalse(project.zooms[0].isAutomatic, "someone put it there")
        XCTAssertNil(project.speeds[0].automatic)
    }

    func testANudgeStopsAtTheNeighbourAndAtTheEndsOfTheRecording() {
        let first = VideoZoomSegment(startTime: 0.02, endTime: 1.22, zoomLevel: 2), second = VideoZoomSegment(startTime: 1.24, endTime: 2.5, zoomLevel: 2)
        edit { $0.zooms = [first, second] }
        timeline.nudge(.zoom(first.id), by: 10 * frame)
        XCTAssertEqual(project.zooms[0].startTime, 0.04, accuracy: 0.0001)
        XCTAssertEqual(project.zooms[0].endTime, 1.24, accuracy: 0.0001)
        timeline.nudge(.zoom(first.id), by: -10 * frame)
        XCTAssertEqual(project.zooms[0].startTime, 0, accuracy: 0.0001)
        XCTAssertEqual(project.zooms[0].endTime, 1.2, accuracy: 0.0001)
        let before = project.encoded()
        timeline.nudge(.zoom(first.id), by: -frame)
        XCTAssertEqual(project.encoded(), before)
    }

    func testANudgedCaptionStopsAtTheNextOne() {
        let first = VideoCaptionSegment(startTime: 1, endTime: 1.5, text: "One"), second = VideoCaptionSegment(startTime: 1.6, endTime: 2.5, text: "Two")
        edit { $0.captions = [first, second] }
        timeline.nudge(.caption(first.id), by: 10 * frame)
        XCTAssertEqual(project.captions[0].startTime, 1.1, accuracy: 0.0001)
        XCTAssertEqual(project.captions[0].endTime, 1.6, accuracy: 0.0001)
        XCTAssertEqual(project.captions[1].startTime, 1.6, accuracy: 0.0001)
    }

    func testMomentsOverlaysAndSoundsMoveByWhereTheyStart() {
        let freeze = VideoFreezeSegment(atTime: 3.9, holdDuration: 5), marker = VideoMarker(time: 1), sound = sound(at: 3, for: 20)
        let overlay = overlay(at: 3, for: 20), card = InsertFixture.card(.red, at: 3.4, for: 9)
        edit {
            $0.trimEnd = 3.5; $0.freezes = [freeze]; $0.markers = [marker]; $0.audioClips = [sound]; $0.overlays = [overlay]; $0.inserts = [card]
        }
        for selection in [.freeze(freeze.id), .marker(marker.id), .audio(sound.id), .overlay(overlay.id), .insert(card.id)] as [VideoSelection] {
            timeline.nudge(selection, by: 10 * frame)
        }
        XCTAssertEqual(project.freezes[0].atTime, document.duration - 0.01, accuracy: 0.0001)
        XCTAssertEqual(project.markers[0].time, 1 + 10 * frame, accuracy: 0.0001)
        XCTAssertEqual(project.audioClips[0].startTime, 3 + 10 * frame, accuracy: 0.0001)
        XCTAssertEqual(project.overlays[0].startTime, 3 + 10 * frame, accuracy: 0.0001)
        XCTAssertEqual(project.inserts[0].atTime, 3.5, accuracy: 0.0001, "behind the trim it wouldn't play")
        XCTAssertEqual(project.inserts[0].duration, 9)
    }
}
