import CoreMedia
import XCTest

/// The arithmetic of joining takes: what happened at a moment of one take is
/// at that moment after the takes before it, in every file beside the movie.
final class TakeJoinClockTests: XCTestCase {
    private typealias Header = CursorTelemetry.Header

    private func header(points: CGSize = CGSize(width: 400, height: 200), pixels: CGSize = CGSize(width: 800, height: 400),
                        fps: Int = 60, hidden: Bool = true, overlays: Bool = true,
                        mode: CursorTelemetry.KeystrokeMode? = .shortcutsOnly) -> Header {
        Header(sourcePointSize: points, pixelSize: pixels, frameRate: fps, createdAt: Date(timeIntervalSince1970: 0),
               cursorHiddenInVideo: hidden, overlaysInTelemetry: overlays, keystrokeMode: mode)
    }

    private func recording(_ header: Header, _ events: [CursorTelemetry.Event]) -> CursorRecording {
        CursorRecording(header: header, events: [.start(time: 0)] + events)
    }

    private func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 60_000) }

    /// Joins and reads the file back, the way Studio does.
    private func joined(_ takes: [(recording: CursorRecording?, duration: Double, size: CGSize)],
                        canvas: CGSize = CGSize(width: 800, height: 400)) throws -> CursorRecording {
        let clock = TakeJoinClock(takes.map { seconds($0.duration) })
        let parts = zip(takes, clock.parts).map { take, part in
            TakeJoinTelemetry.Take(recording: take.recording, part: part, fit: TakeFit(take.size, in: canvas))
        }
        let data = try XCTUnwrap(TakeJoinTelemetry.file(joining: parts, pixelSize: canvas, createdAt: Date(timeIntervalSince1970: 9)))
        let decoded = try CursorTelemetry.decode(data)
        return CursorRecording(header: decoded.header, events: decoded.events)
    }

    private let full = CGSize(width: 800, height: 400)

    // MARK: Clock

    /// No rounding adds up: every start is the exact sum of the lengths.
    func testEveryTakeStartsExactlyWhereThePictureBeforeItEnds() {
        let lengths = [CMTime(value: 100_100, timescale: 60_000), CMTime(value: 1001, timescale: 30_000),
                       CMTime(value: 7, timescale: 600), CMTime(value: 123_457, timescale: 60_000)]
        let clock = TakeJoinClock(lengths)
        XCTAssertEqual(clock.parts.map(\.start), [.zero, CMTime(value: 100_100, timescale: 60_000),
                                                  CMTime(value: 102_102, timescale: 60_000), CMTime(value: 102_802, timescale: 60_000)])
        XCTAssertEqual(clock.duration, CMTime(value: 226_259, timescale: 60_000))
        XCTAssertEqual(clock.parts.map(\.duration), lengths)
        XCTAssertEqual(TakeJoinClock([]).duration, .zero)
    }

    func testAMomentAfterThePictureEndedHasNoPlace() {
        let part = TakeJoinClock([seconds(2), seconds(3)]).parts[1]
        XCTAssertEqual(part.joined(0), 2)
        XCTAssertEqual(part.joined(1.5), 3.5)
        XCTAssertEqual(part.joined(3), 5)
        for outside in [3.001, -0.1, .nan, .infinity] { XCTAssertNil(part.joined(outside)) }
    }

    // MARK: Fit

    func testTakesOfAnotherSizeAreFittedInsideTheFirst() {
        XCTAssertEqual(TakeFit(full, in: full).frame, CGRect(origin: .zero, size: full))
        XCTAssertEqual(TakeFit(full, in: full).scale, 1)
        let square = TakeFit(CGSize(width: 1000, height: 1000), in: full)
        XCTAssertEqual(square.frame, CGRect(x: 200, y: 0, width: 400, height: 400))
        XCTAssertEqual(square.scale, 0.4)
        let small = TakeFit(CGSize(width: 200, height: 50), in: full)
        XCTAssertEqual(small.frame, CGRect(x: 0, y: 100, width: 800, height: 200))
        // Whole pixels, never outside.
        for size in [CGSize(width: 1366, height: 767), CGSize(width: 333, height: 1), CGSize(width: 799, height: 401)] {
            let frame = TakeFit(size, in: full).frame
            XCTAssertEqual(frame, frame.integral)
            XCTAssertTrue(CGRect(origin: .zero, size: full).contains(frame))
        }
        let point = square.point(x: 0.5, y: 0.25)
        XCTAssertEqual(point.x, 0.5)
        XCTAssertEqual(point.y, 0.25)
        XCTAssertEqual(square.point(x: 0, y: 1).x, 0.25)
    }

    // MARK: Pointer, clicks, keys

    func testEverythingMovesWithItsTake() throws {
        let first = recording(header(), [.move(time: 0.1, x: 0.2, y: 0.3), .move(time: 1.9, x: 0.4, y: 0.3)])
        let second = recording(header(), [
            .move(time: 0.05, x: 0.6, y: 0.7), .move(time: 0.5, x: 0.7, y: 0.7),
            .button(time: 1, button: .right, down: true, x: 0.8, y: 0.6), .button(time: 1.25, button: .right, down: false, x: 0.9, y: 0.6),
            .key(time: 1.5, down: true, keyCode: 8, modifiers: KeystrokeTimeline.commandMask, characters: "c"),
        ])
        let result = try joined([(first, 2, full), (second, 3, full)])
        XCTAssertEqual(result.stretches.map(\.start), [0, 2])
        XCTAssertEqual(result.clicks, [.init(time: 3, upTime: 3.25, button: .right, position: CGPoint(x: CGFloat(Float(0.8)), y: CGFloat(Float(0.6))))])
        XCTAssertEqual(result.keys, [.init(time: 3.5, keyCode: 8, modifiers: KeystrokeTimeline.commandMask, characters: "c")])
        let own = result.recorded(in: result.stretches[1])
        for time in stride(from: 0.0, through: 2.9, by: 0.05) {
            let expected = try XCTUnwrap(second.rawPosition(at: time)), actual = try XCTUnwrap(own.rawPosition(at: 2 + time))
            XCTAssertEqual(actual.x, expected.x, accuracy: 1e-4, "\(time)")
            XCTAssertEqual(actual.y, expected.y, accuracy: 1e-4, "\(time)")
        }
        XCTAssertEqual(result.header.keystrokeMode, .shortcutsOnly)
        XCTAssertTrue(result.header.cursorHiddenInVideo)
        XCTAssertTrue(result.header.overlaysInTelemetry)
        XCTAssertEqual(result.header.createdAt, Date(timeIntervalSince1970: 9))
    }

    /// Seen without the list of parts, as an older version reads the file, the
    /// pointer rests at the end of one take and starts at its place in the next.
    func testAReaderThatDoesNotKnowAboutPartsSeesNoSlide() throws {
        let first = recording(header(), [.move(time: 0.5, x: 0.1, y: 0.1)])
        let second = recording(header(), [.move(time: 0.8, x: 0.9, y: 0.9)])
        let result = try joined([(first, 2, full), (second, 2, full)])
        for (time, x) in [(0.0, 0.1), (1.0, 0.1), (1.997, 0.1), (2.0, 0.9), (2.4, 0.9), (3.9, 0.9)] {
            XCTAssertEqual(try XCTUnwrap(result.rawPosition(at: time)).x, x, accuracy: 0.001, "\(time)")
        }
    }

    func testWhatCameAfterThePictureEndedIsLeftOut() throws {
        // The pointer data runs on a little while the writer finishes.
        let first = recording(header(), [
            .move(time: 0, x: 0.1, y: 0.1), .move(time: 1, x: 0.2, y: 0.1),
            .button(time: 1.8, button: .left, down: true, x: 0.2, y: 0.1), .button(time: 2.4, button: .left, down: false, x: 0.9, y: 0.1),
            .button(time: 2.1, button: .right, down: true, x: 0.9, y: 0.1),
            .key(time: 2.2, down: true, keyCode: 0, modifiers: 0, characters: "x"), .move(time: 2.6, x: 0.9, y: 0.9),
        ])
        let second = recording(header(), [.move(time: 0, x: 0.5, y: 0.5)])
        let result = try joined([(first, 2, full), (second, 2, full)])
        XCTAssertEqual(result.clicks.map(\.time), [1.8])
        XCTAssertEqual(try XCTUnwrap(result.clicks[0].upTime), 1.998, accuracy: 1e-9, "a held button is let go at the cut")
        XCTAssertTrue(result.keys.isEmpty)
        XCTAssertEqual(try XCTUnwrap(result.rawPosition(at: 2.2)).x, 0.5, accuracy: 1e-6)
    }

    /// Without its release, a press would be let go by the next take's click.
    func testAPressStillHeldAtTheCutStaysOutOfTheNextTake() throws {
        let first = recording(header(), [.move(time: 0, x: 0.1, y: 0.1), .button(time: 1.5, button: .left, down: true, x: 0.1, y: 0.1)])
        let second = recording(header(), [.button(time: 0.5, button: .left, down: true, x: 0.5, y: 0.5),
                                          .button(time: 0.6, button: .left, down: false, x: 0.5, y: 0.5)])
        let result = try joined([(first, 2, full), (second, 2, full)])
        XCTAssertEqual(result.clicks.map(\.time), [1.5, 2.5])
        XCTAssertEqual(try XCTUnwrap(result.clicks[1].upTime), 2.6, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(result.clicks[0].upTime ?? 1.5, 2)
    }

    func testATakeWithoutPointerDataLeavesAGap() throws {
        let some = recording(header(), [.move(time: 0, x: 0.5, y: 0.5), .key(time: 0.5, down: true, keyCode: 0, modifiers: 0, characters: "k")])
        let result = try joined([(nil, 2, full), (some, 1, full), (nil, 4, full), (some, 1, full)])
        XCTAssertEqual(result.stretches.map(\.start), [0, 2, 3, 7])
        XCTAssertEqual(result.stretches.map { result.hasPointer(in: $0) }, [false, true, false, true])
        XCTAssertEqual(result.keys.map(\.time), [2.5, 7.5])
        XCTAssertFalse(result.header.cursorHiddenInVideo, "an older version must not draw a pointer over a picture it knows nothing about")
        XCTAssertFalse(result.header.overlaysInTelemetry)
        XCTAssertNil(result.header.keystrokeMode)
        XCTAssertTrue(result.header.keystrokesIncludeTyping)

        let clock = TakeJoinClock([seconds(1), seconds(1)])
        XCTAssertNil(try TakeJoinTelemetry.file(joining: clock.parts.map { .init(recording: nil, part: $0, fit: TakeFit(full, in: full)) },
                                                pixelSize: full, createdAt: Date()))
    }

    /// The whole take claims only what holds for every part of it.
    func testTheWholeClaimsOnlyWhatHoldsForEveryPart() throws {
        let move: [CursorTelemetry.Event] = [.move(time: 0, x: 0.5, y: 0.5)]
        func claims(_ headers: Header...) throws -> Header {
            try joined(headers.map { (recording($0, move), 1, full) }).header
        }
        XCTAssertEqual(try claims(header(), header()).keystrokeMode, .shortcutsOnly)
        XCTAssertEqual(try claims(header(), header(mode: .allKeystrokes)).keystrokeMode, .allKeystrokes)
        XCTAssertEqual(try claims(header(mode: .allKeystrokes), header(mode: .allKeystrokes)).keystrokeMode, .allKeystrokes)
        XCTAssertNil(try claims(header(), header(mode: nil)).keystrokeMode, "it may hold typing, and nobody knows")
        XCTAssertNil(try claims(header(mode: .allKeystrokes), header(mode: nil)).keystrokeMode)

        let mixed = try claims(header(), header(hidden: false, overlays: false))
        XCTAssertFalse(mixed.cursorHiddenInVideo)
        XCTAssertFalse(mixed.overlaysInTelemetry)
        XCTAssertEqual(mixed.parts?.map(\.cursorHiddenInVideo), [true, false])
        XCTAssertEqual(mixed.parts?.map(\.overlaysInTelemetry), [true, false])
        XCTAssertEqual(try claims(header(fps: 30), header(fps: 120)).frameRate, 120)
    }

    // MARK: Fitted takes

    func testPositionsAndPointerSizeFollowTheFittedPicture() throws {
        let square = CGSize(width: 1000, height: 1000)
        let first = recording(header(), [.move(time: 0, x: 0.5, y: 0.5)])
        // A square take at 1x, drawn at 40 % of its size.
        let second = recording(header(points: square, pixels: square), [
            .move(time: 0, x: 0, y: 0), .button(time: 0.5, button: .left, down: true, x: 1, y: 0.5),
            .button(time: 0.6, button: .left, down: false, x: 1, y: 0.5),
        ])
        let result = try joined([(first, 1, full), (second, 1, square)])
        XCTAssertEqual(result.stretches.map(\.pixelsPerPoint), [2, 0.4])
        XCTAssertEqual(try XCTUnwrap(result.rawPosition(at: 1)).x, 0.25, accuracy: 1e-6)
        XCTAssertEqual(result.clicks[0].position.x, 0.75, accuracy: 1e-6)
        XCTAssertEqual(result.clicks[0].position.y, 0.5, accuracy: 1e-6)
        XCTAssertEqual(result.header.pixelSize, full)
        XCTAssertEqual(result.pixelsPerPoint, 2, "the first take's, for a reader that knows no parts")
    }

    // MARK: Pointer images

    private func shape(_ id: UInt32, _ byte: UInt8) -> CursorTelemetry.Shape {
        .init(id: id, hotspot: CGPoint(x: 4, y: 4), size: CGSize(width: 20, height: 20), png: Data([byte]))
    }

    /// Every take numbers its pointer images from one.
    func testPointerImagesOfTheTakesAreNotMixedUp() throws {
        let arrow = shape(1, 1), hand = shape(2, 2), otherHand = shape(1, 2), beam = shape(2, 3)
        let first = recording(header(), [.shapeDefinition(arrow), .shape(time: 0, id: 1), .move(time: 0, x: 0.5, y: 0.5),
                                         .shapeDefinition(hand), .shape(time: 1, id: 2)])
        let second = recording(header(), [.shapeDefinition(otherHand), .shape(time: 0.2, id: 1), .move(time: 0, x: 0.5, y: 0.5),
                                          .shapeDefinition(beam), .shape(time: 1, id: 2)])
        let result = try joined([(first, 2, full), (second, 2, full)])
        XCTAssertEqual(result.shapes.count, 3, "the hand is kept once")
        func image(at time: Double) -> UInt8? { result.shapeID(at: time).flatMap { result.shapes[$0]?.png.first } }
        XCTAssertEqual([0, 0.9, 1, 1.9, 2, 2.1, 2.9, 3, 3.9].map(image), [1, 1, 2, 2, 2, 2, 2, 3, 3])
    }

    /// The arrow of the first take doesn't stay over the start of the second.
    func testThePointerImageIsSaidAgainAtTheStartOfATake() throws {
        let first = recording(header(), [.shapeDefinition(shape(1, 1)), .shape(time: 0, id: 1), .move(time: 0, x: 0.5, y: 0.5)])
        let second = recording(header(), [.shapeDefinition(shape(1, 2)), .shape(time: 0.5, id: 1), .move(time: 0, x: 0.5, y: 0.5)])
        let result = try joined([(first, 1, full), (second, 1, full)])
        let own = result.recorded(in: result.stretches[1])
        XCTAssertEqual(own.shapeTimes.first, 1)
        XCTAssertEqual(own.shapeID(at: 1).flatMap { own.shapes[$0]?.png.first }, 2)
    }

    // MARK: Joining a joined take again

    func testAJoinedTakeKeepsItsPartsWhenItIsJoinedAgain() throws {
        let hidden = recording(header(), [.move(time: 0, x: 0.1, y: 0.1), .button(time: 0.5, button: .left, down: true, x: 0.1, y: 0.1),
                                          .button(time: 0.6, button: .left, down: false, x: 0.1, y: 0.1)])
        let shown = recording(header(hidden: false, overlays: false, mode: .allKeystrokes), [.move(time: 0, x: 0.9, y: 0.9)])
        let once = try joined([(hidden, 1, full), (nil, 1, full), (shown, 1, full)])
        let twice = try joined([(shown, 2, full), (once, 3, full), (hidden, 1, full)])
        XCTAssertEqual(twice.stretches.map(\.start), [0, 2, 3, 4, 5])
        XCTAssertEqual(twice.stretches.map(\.cursorHiddenInVideo), [false, true, false, false, true])
        XCTAssertEqual(twice.stretches.map { twice.hasPointer(in: $0) }, [true, true, false, true, true])
        XCTAssertEqual(twice.clicks.map(\.time), [2.5, 5.5])
        XCTAssertNil(twice.header.keystrokeMode, "one of the parts of its part said nothing")
    }

    func testMoreTakesThanTheFileCanDescribeAreRefused() throws {
        let one = recording(header(), [.move(time: 0, x: 0.5, y: 0.5)])
        let clock = TakeJoinClock(Array(repeating: seconds(1), count: 1000))
        let takes = clock.parts.map { TakeJoinTelemetry.Take(recording: one, part: $0, fit: TakeFit(full, in: full)) }
        XCTAssertThrowsError(try TakeJoinTelemetry.file(joining: takes, pixelSize: full, createdAt: Date())) {
            XCTAssertEqual($0 as? TakeJoinTelemetry.JoinError, .tooManyTakes)
        }
        XCTAssertNoThrow(try TakeJoinTelemetry.file(joining: Array(takes.prefix(100)), pixelSize: full, createdAt: Date()))
    }

    // MARK: Webcam placement

    private func placement(_ samples: [(Double, Double, Double, Double)]) -> CameraPlacementTrack {
        CameraPlacementTrack(samples: samples.map { .init(time: $0.0, centerX: $0.1, centerY: $0.2, size: $0.3) })
    }

    func testTheWebcamStaysWhereEachTakeHadIt() throws {
        let clock = TakeJoinClock([seconds(2), seconds(2), seconds(2)])
        let square = CGSize(width: 1000, height: 1000)
        let track = try XCTUnwrap(TakeJoinPlacement.join([
            // The last move runs on after the picture.
            .init(track: placement([(0, 0.1, 0.9, 0.2), (1.9, 0.2, 0.9, 0.2), (2.05, 0.8, 0.9, 0.2)]), size: full, part: clock.parts[0], fit: TakeFit(full, in: full)),
            .init(track: nil, size: full, part: clock.parts[1], fit: TakeFit(full, in: full)),
            .init(track: placement([(0.1, 1, 0.5, 0.5)]), size: square, part: clock.parts[2], fit: TakeFit(square, in: full)),
        ]))
        XCTAssertEqual(try XCTUnwrap(track.sample(at: 0)).centerX, 0.1)
        XCTAssertEqual(try XCTUnwrap(track.sample(at: 1.5)).centerX, 0.1)
        XCTAssertEqual(try XCTUnwrap(track.sample(at: 1.92)).centerX, 0.28, accuracy: 0.001, "a drag goes on up to the cut")
        for time in [2.0, 3.0, 3.999] { XCTAssertEqual(try XCTUnwrap(track.sample(at: time)).centerX, 0.592, accuracy: 0.001, "\(time)") }
        for time in [4.0, 4.05, 5.9] {
            let sample = try XCTUnwrap(track.sample(at: time))
            XCTAssertEqual(sample.centerX, 0.75, accuracy: 1e-9, "\(time)")
            XCTAssertEqual(sample.centerY, 0.5, accuracy: 1e-9)
            XCTAssertEqual(sample.size, 0.5, accuracy: 1e-9, "half of the picture's shorter side, which fills the height")
        }
        XCTAssertNil(TakeJoinPlacement.join([.init(track: nil, size: full, part: clock.parts[0], fit: TakeFit(full, in: full))]))
    }

    func testTheWebcamJumpsAtACutInsteadOfSliding() throws {
        let clock = TakeJoinClock([seconds(1), seconds(1)])
        let track = try XCTUnwrap(TakeJoinPlacement.join([(0.1, clock.parts[0]), (0.9, clock.parts[1])].map {
            .init(track: placement([(0, $0.0, 0.5, 0.2)]), size: full, part: $0.1, fit: TakeFit(full, in: full))
        }))
        XCTAssertEqual(try XCTUnwrap(track.sample(at: 0.997)).centerX, 0.1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(track.sample(at: 1)).centerX, 0.9, accuracy: 1e-9)
    }

    func testAWebcamInATakeScaledDownKeepsItsShareOfThePicture() throws {
        // 400 points of a 1600x800 take become 200 in 800x400.
        let large = CGSize(width: 1600, height: 800)
        let part = TakeJoinClock([seconds(1)]).parts[0]
        let track = try XCTUnwrap(TakeJoinPlacement.join([.init(track: placement([(0, 0.5, 0.5, 0.5)]), size: large, part: part,
                                                                fit: TakeFit(large, in: full))]))
        XCTAssertEqual(try XCTUnwrap(track.sample(at: 0)).size, 0.5, accuracy: 1e-9)
        // A wide strip fills the width: its height is an eighth of the canvas's.
        let strip = CGSize(width: 1600, height: 100)
        let inStrip = try XCTUnwrap(TakeJoinPlacement.join([.init(track: placement([(0, 0.5, 0.5, 0.8)]), size: strip, part: part,
                                                                  fit: TakeFit(strip, in: full))]))
        XCTAssertEqual(try XCTUnwrap(inStrip.sample(at: 0)).size, 0.1, accuracy: 1e-9)
    }

    // MARK: Marked moments

    func testMarkersMoveWithTheirTake() throws {
        let clock = TakeJoinClock([seconds(2), seconds(3), seconds(1)])
        let first = RecordingMarkers(markers: [.init(time: 0.5), .init(time: 2.5)])
        let third = RecordingMarkers(markers: [.init(time: 1), .init(time: 0)])
        let joined = RecordingMarkers.join([(first, clock.parts[0]), (nil, clock.parts[1]), (third, clock.parts[2])])
        XCTAssertEqual(joined?.markers.map(\.time), [0.5, 5, 6])
        XCTAssertNil(RecordingMarkers.join([(nil, clock.parts[0]), (RecordingMarkers(), clock.parts[1])]))
        XCTAssertNil(RecordingMarkers.join([(RecordingMarkers(markers: [.init(time: 9)]), clock.parts[0])]))
    }
}
