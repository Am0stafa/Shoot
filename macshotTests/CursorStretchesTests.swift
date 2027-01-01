import AppKit
import CoreImage
import XCTest

/// A joined take holds several takes that can disagree about what their
/// pictures already show. Each is drawn for itself.
final class CursorStretchesTests: XCTestCase {
    private typealias Part = CursorTelemetry.Part

    private func header(_ parts: [Part]?, hidden: Bool = true, overlays: Bool = true) -> CursorTelemetry.Header {
        var header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 400, height: 200),
                                            pixelSize: CGSize(width: 400, height: 200), frameRate: 30,
                                            createdAt: Date(timeIntervalSince1970: 0),
                                            cursorHiddenInVideo: hidden, overlaysInTelemetry: overlays)
        header.parts = parts
        return header
    }

    /// Two takes of two seconds: the pointer crosses the first from left to
    /// right, and starts the second one at the bottom.
    private func twoTakes(_ first: Part, _ second: Part) -> CursorRecording {
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        for step in 0...99 { events.append(.move(time: Double(step) * 0.02, x: Float(step) / 100, y: 0.2)) }
        events.append(.button(time: 1.9, button: .left, down: true, x: 0.95, y: 0.2))
        events.append(.button(time: 1.95, button: .left, down: false, x: 0.97, y: 0.2))
        events.append(.key(time: 1.8, down: true, keyCode: 8, modifiers: KeystrokeTimeline.commandMask, characters: "c"))
        for step in 0...99 { events.append(.move(time: 2 + Double(step) * 0.02, x: 0.1, y: 0.9 - Float(step) / 1000)) }
        events.append(.button(time: 3, button: .left, down: true, x: 0.1, y: 0.85))
        events.append(.button(time: 3.05, button: .left, down: false, x: 0.1, y: 0.85))
        events.append(.key(time: 3.2, down: true, keyCode: 9, modifiers: KeystrokeTimeline.commandMask, characters: "v"))
        let ordered = events.dropFirst().enumerated().sorted { a, b in
            let (x, y) = (time(of: a.element), time(of: b.element))
            return (x, a.offset) < (y, b.offset)
        }
        return CursorRecording(header: header([first, second]), events: [.start(time: 0)] + ordered.map(\.element))
    }

    private func time(of event: CursorTelemetry.Event) -> Double {
        switch event {
        case let .move(time, _, _), let .button(time, _, _, _, _), let .key(time, _, _, _, _), let .shape(time, _): return time
        default: return 0
        }
    }

    private let hidden = Part(start: 0, cursorHiddenInVideo: true, overlaysInTelemetry: true, pixelsPerPoint: 1)
    private func hidden(at start: Double, pixelsPerPoint: Double = 1) -> Part {
        Part(start: start, cursorHiddenInVideo: true, overlaysInTelemetry: true, pixelsPerPoint: pixelsPerPoint)
    }
    private func shown(at start: Double) -> Part {
        Part(start: start, cursorHiddenInVideo: false, overlaysInTelemetry: false)
    }

    // MARK: Header

    func testAnOrdinaryTakeSaysNothingAboutParts() throws {
        let data = try CursorTelemetry.encodeHeader(header(nil))
        XCTAssertNil(data.range(of: Data("parts".utf8)))
        XCTAssertNil(try CursorTelemetry.decode(data).header.parts)
        let recording = CursorRecording(header: header(nil, hidden: true, overlays: false),
                                        events: [.start(time: 0), .move(time: 1, x: 0.5, y: 0.5)])
        XCTAssertEqual(recording.stretches, [CursorStretch(start: 0, end: .infinity, cursorHiddenInVideo: true,
                                                           overlaysInTelemetry: false, pixelsPerPoint: 1)])
    }

    func testPartsSurviveTheFileAndDamagedOnesAreLeftOut() throws {
        let parts = [hidden, shown(at: 2.5)]
        XCTAssertEqual(try CursorTelemetry.decode(CursorTelemetry.encodeHeader(header(parts))).header.parts, parts)

        let json = """
            {"sourcePointSize":[400,200],"pixelSize":[800,400],"frameRate":60,"createdAt":0,
             "cursorHiddenInVideo":false,"overlaysInTelemetry":false,
             "parts":[{"start":4,"cursorHiddenInVideo":true,"later":1},{"cursorHiddenInVideo":true},
                      {"start":-3,"cursorHiddenInVideo":true},{"start":0,"overlaysInTelemetry":true,"pixelsPerPoint":0},
                      {"start":4.0002,"cursorHiddenInVideo":false}]}
            """
        var data = Data(CursorTelemetry.magic)
        data.appendLE(CursorTelemetry.version)
        data.appendLE(UInt32(json.utf8.count))
        data.append(Data(json.utf8))
        let recording = CursorRecording(header: try CursorTelemetry.decode(data).header)
        XCTAssertEqual(recording.stretches, [
            CursorStretch(start: 0, end: 4, cursorHiddenInVideo: false, overlaysInTelemetry: true, pixelsPerPoint: 2),
            CursorStretch(start: 4, end: .infinity, cursorHiddenInVideo: true, overlaysInTelemetry: false, pixelsPerPoint: 2),
        ])
    }

    func testTheTimeBeforeTheFirstPartIsLeftAsItIs() {
        let recording = CursorRecording(header: header([hidden(at: 3)]))
        XCTAssertEqual(recording.stretches.map(\.start), [0, 3])
        XCTAssertEqual(recording.stretches.map(\.cursorHiddenInVideo), [false, true])
    }

    // MARK: Motion

    /// Every take moves as it would on its own: nothing glides over the cut.
    func testSmoothingNeverReachesOverACut() throws {
        let joined = twoTakes(hidden, hidden(at: 2))
        let track = CursorMotion.buildTrack(from: joined, smoothing: 0.8)
        let stretches = joined.stretches
        for (index, stretch) in stretches.enumerated() {
            let alone = CursorMotion.buildTrack(from: joined.recorded(in: stretch), smoothing: 0.8)
            for step in 0..<100 {
                let time = Double(index) * 2 + Double(step) * 0.02
                XCTAssertEqual(track.position(at: time), alone.position(at: time), "\(time)")
            }
        }
        let before = try XCTUnwrap(track.position(at: 1.98)), after = try XCTUnwrap(track.position(at: 2))
        XCTAssertGreaterThan(before.x, 0.5)
        XCTAssertEqual(after.x, 0.1, accuracy: 0.001, "the next take starts where its own pointer was")
        XCTAssertEqual(after.y, 0.9, accuracy: 0.001)
    }

    func testAStretchWithoutPointerDataHasNoPosition() {
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        for step in 0..<50 { events.append(.move(time: Double(step) * 0.02, x: 0.5, y: 0.5)) }
        let recording = CursorRecording(header: header([hidden, shown(at: 1)]), events: events)
        let track = CursorMotion.buildTrack(from: recording, smoothing: 0.5)
        XCTAssertFalse(track.isEmpty)
        XCTAssertNotNil(track.position(at: 0.9))
        XCTAssertNil(track.position(at: 1.5), "a zoom that follows the pointer rests where the user put it")
        XCTAssertFalse(recording.hasPointer(in: recording.stretches[1]))
    }

    // MARK: Pointer, clicks and keys

    private func layer(_ recording: CursorRecording, loop: ClosedRange<Double>? = nil,
                       style: VideoCursorStyle = VideoCursorStyle(), smoothing: Double = 0) -> VideoCursorLayer {
        let white = CIImage(color: CIColor.white).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 40))
        let layer = VideoCursorLayer(track: CursorMotion.buildTrack(from: recording, smoothing: smoothing),
                                     shapeTimes: recording.shapeTimes, shapeIDs: recording.shapeIDs, sprites: [:],
                                     fallback: CursorSprite(image: white, hotspot: .zero, size: CGSize(width: 10, height: 10)),
                                     style: style, pixelsPerPoint: recording.pixelsPerPoint, clicks: recording.clicks,
                                     keyTimes: recording.keys.map(\.time), rippleSprite: white, ringSprite: white, loopRange: loop)
        layer.divide(into: recording)
        return layer
    }

    func testAnOrdinaryTakeIsDrawnByItsOwnLayer() {
        let recording = CursorRecording(header: header(nil), events: [.start(time: 0), .move(time: 0, x: 0.5, y: 0.5)])
        let whole = layer(recording)
        XCTAssertTrue(whole.stretches.isEmpty)
        XCTAssertTrue(whole.layer(at: 0) === whole)
        XCTAssertTrue(whole.layer(at: 99) === whole)
    }

    func testEachTakeHasItsOwnClicksKeysAndPointerSize() throws {
        let whole = layer(twoTakes(hidden, hidden(at: 2, pixelsPerPoint: 2)))
        let first = try XCTUnwrap(whole.layer(at: 1.99)), second = try XCTUnwrap(whole.layer(at: 2))
        XCTAssertFalse(first === second)
        XCTAssertEqual(first.clicks.map(\.time), [1.9])
        XCTAssertEqual(second.clicks.map(\.time), [3], "the ripple of a click just before the cut ends with it")
        XCTAssertEqual(first.keyTimes, [1.8])
        XCTAssertEqual(second.keyTimes, [3.2])
        XCTAssertEqual([first.pixelsPerPoint, second.pixelsPerPoint], [1, 2])
        // A time that lost a little on its way through several clocks.
        XCTAssertTrue(whole.layer(at: 2 - 0.0004) === second)
        XCTAssertTrue(whole.layer(at: 1.998) === first)
    }

    /// Never drawn twice, and never missing where it could be drawn.
    func testThePointerIsDrawnOnlyWhereThePictureDoesNotShowIt() {
        for (first, second) in [(hidden, shown(at: 2)), (shown(at: 0), hidden(at: 2))] {
            let recording = twoTakes(first, second)
            let whole = layer(recording)
            XCTAssertEqual(whole.layer(at: 1) != nil, first.cursorHiddenInVideo)
            XCTAssertEqual(whole.layer(at: 3) != nil, second.cursorHiddenInVideo)
            XCTAssertTrue(recording.drawsPointer)
            XCTAssertTrue(recording.showsPointerInPicture)
            XCTAssertTrue(recording.drawsOverlays)
            XCTAssertTrue(recording.showsOverlaysInPicture)
        }
        XCTAssertFalse(twoTakes(shown(at: 0), shown(at: 2)).drawsPointer)
        XCTAssertFalse(twoTakes(hidden, hidden(at: 2)).showsPointerInPicture)
    }

    func testTheRendererFollowsTheStretches() {
        let size = CGSize(width: 400, height: 200)
        let content = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(origin: .zero, size: size))
        var frame = VideoFrameStyle()
        frame.enabled = false
        let layout = VideoSceneGeometry.layout(contentSize: size, crop: CGRect(x: 0, y: 0, width: 1, height: 1), frame: frame)!
        var style = VideoCursorStyle()
        style.size = 1
        style.motionBlur = 0
        style.pressBounce = false
        style.clickEffect = .none
        style.hideWhenIdle = false
        style.hideWhileTyping = false
        let context = CIContext()
        func isDrawn(_ recording: CursorRecording, at time: Double) -> Bool {
            let layer = layer(recording, style: style)
            let snapshot = VideoSceneSnapshot(layout: layout, background: nil, foreground: nil, camera: .empty,
                                              cameraMotionBlur: 0, cursor: layer, keystrokes: [],
                                              keystrokeStyle: VideoKeystrokeStyle(), captions: [],
                                              captionStyle: VideoCaptionStyle(), webcam: nil)
            let image = VideoSceneRenderer.render(content: content, time: time, scene: snapshot, censors: [], texts: [])
            let position = recording.rawPosition(at: time)!
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: Int(position.x * 400) + 4, y: 200 - Int(position.y * 200) - 5, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return pixel[1] > 200
        }
        for (first, second) in [(hidden, shown(at: 2)), (shown(at: 0), hidden(at: 2)), (hidden, hidden(at: 2))] {
            let recording = twoTakes(first, second)
            XCTAssertEqual(isDrawn(recording, at: 1), first.cursorHiddenInVideo)
            XCTAssertEqual(isDrawn(recording, at: 3.5), second.cursorHiddenInVideo)
        }
    }

    func testALoopEndsWhereTheFirstTakeStarts() throws {
        let whole = layer(twoTakes(hidden, hidden(at: 2)), loop: 0.2...3.8)
        let end = try XCTUnwrap(whole.layer(at: 3.8)?.position(at: 3.8))
        XCTAssertEqual(end.x, 0.1, accuracy: 0.001)
        XCTAssertEqual(end.y, 0.2, accuracy: 0.001)

        // The picture shows the pointer at the start: there is none to meet.
        let mixed = layer(twoTakes(shown(at: 0), hidden(at: 2)), loop: 0.2...3.8)
        let held = try XCTUnwrap(mixed.layer(at: 3.8)?.position(at: 3.8))
        XCTAssertEqual(held.y, 0.81, accuracy: 0.001)
    }

    // MARK: Keystroke labels

    func testALabelEndsWithTheTakeItWasTypedIn() {
        let labels = KeystrokeTimeline.labels(of: twoTakes(hidden, hidden(at: 2)), shortcutsOnly: false)
        XCTAssertEqual(labels, [.init(start: 1.8, end: 2, text: "⌘ C"), .init(start: 3.2, end: 3.2 + KeystrokeTimeline.hold, text: "⌘ V")])
    }

    func testKeysThePictureShowsGetNoLabel() {
        XCTAssertEqual(KeystrokeTimeline.labels(of: twoTakes(shown(at: 0), hidden(at: 2)), shortcutsOnly: false).map(\.text), ["⌘ V"])
        XCTAssertEqual(KeystrokeTimeline.labels(of: twoTakes(hidden, shown(at: 2)), shortcutsOnly: false).map(\.text), ["⌘ C"])
    }

    /// Typing at the end of one take and at the start of the next is not one word.
    func testTypingIsNotContinuedInTheNextTake() {
        let events: [CursorTelemetry.Event] = [.start(time: 0), .move(time: 0, x: 0, y: 0)]
            + ["a", "b"].enumerated().map { .key(time: 1.6 + Double($0.offset) * 0.2, down: true, keyCode: 0, modifiers: 0, characters: $0.element) }
            + ["c", "d"].enumerated().map { .key(time: 2.1 + Double($0.offset) * 0.2, down: true, keyCode: 0, modifiers: 0, characters: $0.element) }
        let recording = CursorRecording(header: header([hidden, hidden(at: 2)]), events: events)
        let labels = KeystrokeTimeline.labels(of: recording, shortcutsOnly: false)
        XCTAssertEqual(labels.map(\.text), ["a", "ab", "c", "cd"])
        XCTAssertEqual(labels[1].end, 2)
    }

    // MARK: Auto zoom

    func testNoSuggestedZoomStaysOverACut() {
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        for (index, time) in [1.2, 1.6, 2.2, 2.6].enumerated() {
            let x: Float = index < 2 ? 0.2 : 0.25
            events.append(.button(time: time, button: .left, down: true, x: x, y: 0.5))
            events.append(.button(time: time + 0.05, button: .left, down: false, x: x, y: 0.5))
        }
        func zooms(_ parts: [Part]?) -> [AutoZoomPlanner.Suggestion] {
            let recording = CursorRecording(header: header(parts), events: events)
            return AutoZoomPlanner.suggestions(recording: recording, track: nil, range: 0...6, level: 2)
        }
        XCTAssertEqual(zooms(nil).count, 1, "one take: the clicks belong together")
        let joined = zooms([hidden, hidden(at: 2)])
        XCTAssertEqual(joined.count, 2)
        for zoom in joined { XCTAssertFalse(zoom.start < 2 && zoom.end > 2, "\(zoom)") }
    }
}
