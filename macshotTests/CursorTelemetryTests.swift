import CoreGraphics
import XCTest

final class CursorTelemetryTests: XCTestCase {
    private let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 800, height: 600),
                                                pixelSize: CGSize(width: 1600, height: 1200), frameRate: 60,
                                                createdAt: Date(timeIntervalSince1970: 1_000),
                                                cursorHiddenInVideo: true, overlaysInTelemetry: true)

    private func encode(_ events: [CursorTelemetry.Event]) throws -> Data {
        var data = try CursorTelemetry.encodeHeader(header)
        for event in events { CursorTelemetry.encode(event, into: &data) }
        return data
    }

    private var sampleEvents: [CursorTelemetry.Event] {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        return [
            .shapeDefinition(.init(id: 1, hotspot: CGPoint(x: 5, y: 5), size: CGSize(width: 28, height: 40), png: png)),
            .start(time: 100),
            .shape(time: 100, id: 1),
            .move(time: 100.5, x: 0.1, y: 0.2),
            .button(time: 101, button: .left, down: true, x: 0.3, y: 0.4),
            .button(time: 101.1, button: .left, down: false, x: 0.3, y: 0.4),
            .key(time: 101.5, down: true, keyCode: 0, modifiers: KeystrokeTimeline.commandMask, characters: "a"),
            .key(time: 101.6, down: false, keyCode: 0, modifiers: 0, characters: "a"),
        ]
    }

    func testRoundTripPreservesEveryRecordType() throws {
        let decoded = try CursorTelemetry.decode(try encode(sampleEvents))
        XCTAssertEqual(decoded.header, header)
        XCTAssertEqual(decoded.events, sampleEvents)
    }

    private func file(headerJSON: String) -> Data {
        var data = Data(CursorTelemetry.magic)
        data.appendLE(CursorTelemetry.version)
        data.appendLE(UInt32(headerJSON.utf8.count))
        data.append(Data(headerJSON.utf8))
        return data
    }

    func testHeaderStatesTheKeystrokeMode() throws {
        for mode in [CursorTelemetry.KeystrokeMode.shortcutsOnly, .allKeystrokes] {
            var stated = header
            stated.keystrokeMode = mode
            let decoded = try CursorTelemetry.decode(try CursorTelemetry.encodeHeader(stated)).header
            XCTAssertEqual(decoded, stated)
            XCTAssertEqual(decoded.keystrokesIncludeTyping, mode == .allKeystrokes)
        }
    }

    func testFilesWithoutAKeystrokeModeMayHoldTyping() throws {
        // Written before the mode was stored: every key was recorded.
        let old = try CursorTelemetry.decode(file(headerJSON: """
            {"sourcePointSize":[800,600],"pixelSize":[1600,1200],"frameRate":60,"createdAt":0,
             "cursorHiddenInVideo":true,"overlaysInTelemetry":true}
            """)).header
        XCTAssertNil(old.keystrokeMode)
        XCTAssertTrue(old.keystrokesIncludeTyping)
        XCTAssertEqual(old.pixelSize, CGSize(width: 1600, height: 1200))
        XCTAssertTrue(old.overlaysInTelemetry)
        // A mode from a newer build is unknown here, so it may hold typing.
        let newer = try CursorTelemetry.decode(file(headerJSON: #"{"frameRate":30,"keystrokeMode":"somethingNew"}"#)).header
        XCTAssertNil(newer.keystrokeMode)
        XCTAssertTrue(newer.keystrokesIncludeTyping)
        XCTAssertEqual(newer.frameRate, 30)
    }

    func testEveryTruncationKeepsACompletePrefix() throws {
        let data = try encode(sampleEvents)
        let headerLength = try CursorTelemetry.encodeHeader(header).count
        var previousCount = 0
        for length in headerLength...data.count {
            let decoded = try CursorTelemetry.decode(data.prefix(length))
            XCTAssertGreaterThanOrEqual(decoded.events.count, previousCount, "events vanished at \(length)")
            XCTAssertEqual(Array(sampleEvents.prefix(decoded.events.count)), decoded.events)
            previousCount = decoded.events.count
        }
        XCTAssertEqual(previousCount, sampleEvents.count)
    }

    func testRejectsForeignOrDamagedHeaders() throws {
        XCTAssertThrowsError(try CursorTelemetry.decode(Data("NOPE".utf8)))
        var data = try encode([])
        data[4] = 99 // version
        XCTAssertThrowsError(try CursorTelemetry.decode(data)) { error in
            XCTAssertEqual(error as? CursorTelemetry.FormatError, .unsupportedVersion)
        }
        var huge = Data(CursorTelemetry.magic)
        huge.appendLE(CursorTelemetry.version)
        huge.appendLE(UInt32.max)
        XCTAssertThrowsError(try CursorTelemetry.decode(huge))
    }

    func testUnknownTagStopsReadingWithoutThrowing() throws {
        var data = try encode([.move(time: 1, x: 0.5, y: 0.5)])
        data.append(0xEE)
        data.append(contentsOf: [1, 2, 3])
        let decoded = try CursorTelemetry.decode(data)
        XCTAssertEqual(decoded.events, [.move(time: 1, x: 0.5, y: 0.5)])
    }

    func testMediaClockRemovesPausesAndAnchorsToFirstFrame() {
        let events: [CursorTelemetry.Event] = [
            .move(time: 90, x: 0, y: 0),          // long before the first frame → dropped
            .move(time: 99.8, x: 0, y: 0),        // just before the first frame → clamped to 0
            .start(time: 100),
            .move(time: 101, x: 0.1, y: 0.1),
            .pause(time: 102),
            .move(time: 103, x: 0.9, y: 0.9),     // while paused → dropped
            .resume(time: 110, pausedDuration: 8),
            .move(time: 111, x: 0.2, y: 0.2),
            .button(time: 112, button: .left, down: true, x: 0.2, y: 0.2),
            .button(time: 112.2, button: .left, down: false, x: 0.2, y: 0.2),
        ]
        let recording = CursorRecording(header: header, events: events)
        XCTAssertTrue(recording.hasStartAnchor)
        // Button records carry positions too (press at 4, release at 4.2).
        XCTAssertEqual(recording.times.count, 5)
        for (actual, expected) in zip(recording.times, [0, 1, 3, 4, 4.2]) { XCTAssertEqual(actual, expected, accuracy: 0.0001) }
        XCTAssertFalse(recording.xs.contains(0.9))
        XCTAssertEqual(recording.clicks.count, 1)
        XCTAssertEqual(recording.clicks[0].time, 4, accuracy: 0.0001)
        XCTAssertEqual(recording.clicks[0].upTime ?? 0, 4.2, accuracy: 0.0001)
    }

    /// One bad record in a damaged file must not end the pointer's track, or
    /// make it as long as the time it claims.
    func testTimesNoTakeCanHaveAreLeftOut() {
        let far = 1e15
        let events: [CursorTelemetry.Event] = [
            .start(time: 100), .shape(time: 100, id: 1),
            .move(time: 101, x: 0.1, y: 0.1),
            .move(time: far, x: 0.9, y: 0.9),
            .button(time: far, button: .left, down: true, x: 0.9, y: 0.9),
            .shape(time: far, id: 2),
            .key(time: far, down: true, keyCode: 0, modifiers: KeystrokeTimeline.commandMask, characters: "a"),
            .move(time: 102, x: 0.2, y: 0.2),
            .button(time: 103, button: .left, down: true, x: 0.2, y: 0.2),
            .button(time: far, button: .left, down: false, x: 0.2, y: 0.2),
        ]
        let recording = CursorRecording(header: header, events: events)
        XCTAssertEqual(recording.times, [1, 2, 3])
        XCTAssertEqual(recording.shapeTimes, [0])
        XCTAssertTrue(recording.keys.isEmpty)
        XCTAssertEqual(recording.clicks.map(\.time), [3])
        XCTAssertNil(recording.clicks[0].upTime)
        XCTAssertLessThan(CursorMotion.buildTrack(from: recording, smoothing: 0.5).xs.count, 2_000)
    }

    func testMissingAnchorFallsBackToFirstSample() {
        let recording = CursorRecording(header: header, events: [.move(time: 50, x: 0.1, y: 0.1),
                                                                 .move(time: 51, x: 0.2, y: 0.2)])
        XCTAssertFalse(recording.hasStartAnchor)
        XCTAssertEqual(recording.times, [0, 1])
    }

    func testPositionInterpolatesAndShapesStep() {
        let recording = CursorRecording(header: header, events: [
            .start(time: 0), .shape(time: 0, id: 3), .move(time: 0, x: 0, y: 0), .move(time: 1, x: 1, y: 0.5),
            .shape(time: 2, id: 4),
        ])
        let p = recording.rawPosition(at: 0.5)
        XCTAssertEqual(p?.x ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(p?.y ?? -1, 0.25, accuracy: 0.0001)
        XCTAssertEqual(recording.shapeID(at: 1.9), 3)
        XCTAssertEqual(recording.shapeID(at: 2.1), 4)
        XCTAssertEqual(recording.pixelsPerPoint, 2)
    }

    func testWriterStreamsReadableFileAndClosesIdempotently() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mstl")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try CursorTelemetryWriter(url: url, header: header)
        writer.append(.start(time: 10))
        for i in 0..<5000 {
            writer.append(.move(time: 10 + Double(i) / 120, x: Float(i % 100) / 100, y: 0.5))
        }
        // Readable mid-recording after a flush.
        writer.flush()
        XCTAssertEqual(CursorRecording.load(url: url)?.times.count, 5000)
        writer.append(.button(time: 60, button: .right, down: true, x: 0.5, y: 0.5))
        writer.close()
        writer.close()
        let recording = try XCTUnwrap(CursorRecording.load(url: url))
        XCTAssertEqual(recording.clicks.first?.button, .right)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testKeyTextIsBoundedWithoutSplittingCharacters() throws {
        let long = String(repeating: "é", count: 100)
        let decoded = try CursorTelemetry.decode(try encode([.key(time: 1, down: true, keyCode: 1, modifiers: 0,
                                                                  characters: long)]))
        guard case let .key(_, _, _, _, text)? = decoded.events.first else { return XCTFail("missing key") }
        XCTAssertLessThanOrEqual(text.utf8.count, CursorTelemetry.maxKeyTextBytes)
        XCTAssertTrue(text.allSatisfy { $0 == "é" })
    }

    func testGlobalRegionConvertsAppKitRectsToCoreGraphics() {
        let region = CursorTelemetryRecorder.globalRegion(forAppKitRect: NSRect(x: 10, y: 20, width: 100, height: 50))
        let primary = NSScreen.screens.first?.frame.height ?? 70
        XCTAssertEqual(region.minX, 10)
        XCTAssertEqual(region.minY, primary - 70)
        let n = CursorTelemetryRecorder.normalized(CGPoint(x: 60, y: region.minY + 25), origin: region.origin, size: region.size)
        XCTAssertEqual(n.0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(n.1, 0.5, accuracy: 0.0001)
    }
}

final class CursorMotionTests: XCTestCase {
    private func recording(_ samples: [(Double, Float, Float)], keys: [Double] = []) -> CursorRecording {
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        events += samples.map { .move(time: $0.0, x: $0.1, y: $0.2) }
        events += keys.map { .key(time: $0, down: true, keyCode: 0, modifiers: 0, characters: "a") }
        let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 100, height: 100),
                                            pixelSize: CGSize(width: 200, height: 200), frameRate: 30,
                                            cursorHiddenInVideo: true, overlaysInTelemetry: true)
        return CursorRecording(header: header, events: events)
    }

    func testZeroSmoothingFollowsRawSamples() {
        let rec = recording([(0, 0, 0), (1, 1, 1)])
        let track = CursorMotion.buildTrack(from: rec, smoothing: 0)
        XCTAssertTrue(track.xs.isEmpty)
        XCTAssertEqual(track.position(at: 0.25)?.x ?? -1, 0.25, accuracy: 0.0001)
    }

    func testSmoothingLagsThenSettlesWithoutOvershoot() {
        let rec = recording([(0, 0, 0), (0.01, 1, 0), (3, 1, 0)])
        let track = CursorMotion.buildTrack(from: rec, smoothing: 0.6)
        let early = track.position(at: 0.05)!.x
        XCTAssertLessThan(early, 0.9)
        var previous: CGFloat = 0
        for t in stride(from: 0.0, through: 3.0, by: 0.01) {
            let x = track.position(at: t)!.x
            XCTAssertLessThanOrEqual(x, 1.0001, "critically damped motion must not overshoot")
            XCTAssertGreaterThanOrEqual(x, previous - 0.0001, "motion toward the target is monotonic")
            previous = x
        }
        XCTAssertEqual(track.position(at: 3)!.x, 1, accuracy: 0.001)
    }

    func testTrackIsDeterministicAndQueryableAtAnyTime() {
        let samples = (0..<600).map { i in (Double(i) / 120, Float(sin(Double(i) / 30) * 0.4 + 0.5), Float(0.5)) }
        let a = CursorMotion.buildTrack(from: recording(samples), smoothing: 0.5)
        let b = CursorMotion.buildTrack(from: recording(samples), smoothing: 0.5)
        XCTAssertEqual(a.xs, b.xs)
        for t in [-5.0, 0, 2.5, 100] { XCTAssertNotNil(a.position(at: t)) }
    }

    func testIdleOpacityFadesAfterDelayAndReturnsOnMovement() {
        let rec = recording([(0, 0, 0), (0.1, 0.5, 0.5), (0.2, 0.6, 0.6), (6, 0.6, 0.6), (6.1, 0.8, 0.8)])
        let track = CursorMotion.buildTrack(from: rec, smoothing: 0)
        XCTAssertEqual(track.idleOpacity(at: 0.5, delay: 2), 1)
        XCTAssertEqual(track.idleOpacity(at: 4, delay: 2), 0)
        XCTAssertEqual(track.idleOpacity(at: 6.5, delay: 2), 1)
    }

    func testTypingHidesPointerUntilItMoves() {
        let rec = recording([(0, 0, 0), (0.1, 0.5, 0.5), (4, 0.5, 0.5), (4.1, 0.7, 0.7)], keys: [2])
        let track = CursorMotion.buildTrack(from: rec, smoothing: 0)
        XCTAssertEqual(CursorMotion.typingOpacity(at: 1, keyTimes: [2], track: track), 1)
        XCTAssertEqual(CursorMotion.typingOpacity(at: 3, keyTimes: [2], track: track), 0)
        XCTAssertEqual(CursorMotion.typingOpacity(at: 4.5, keyTimes: [2], track: track), 1)
    }

    func testClickEffectTiming() {
        let clicks = [CursorRecording.Click(time: 1, upTime: 1.1, button: .left, position: .zero)]
        XCTAssertNil(CursorClickEffect.activeClick(at: 0.9, clicks: clicks))
        XCTAssertEqual(CursorClickEffect.activeClick(at: 1.25, clicks: clicks)?.progress ?? -1, 0.5, accuracy: 0.001)
        XCTAssertNil(CursorClickEffect.activeClick(at: 1.6, clicks: clicks))
        XCTAssertLessThan(CursorClickEffect.pressScale(at: 1.05, clicks: clicks), 1)
        XCTAssertEqual(CursorClickEffect.pressScale(at: 3, clicks: clicks), 1)
    }

    // MARK: Click-aware smoothing

    /// Pixel size of the synthetic takes, to express errors in pixels.
    private static let pixels = CGSize(width: 1600, height: 1200)

    private struct Gesture {
        let name: String
        let origin: CGPoint
        /// Minimum-jerk moves (how a hand moves a mouse) between rests.
        let moves: [(start: Double, end: Double, to: CGPoint)]
        let clicks: [(down: Double, up: Double?)]
        let duration: Double

        func position(at t: Double) -> CGPoint {
            var p = origin
            for move in moves {
                guard t > move.start else { return p }
                guard t < move.end else { p = move.to; continue }
                let x = (t - move.start) / (move.end - move.start)
                let s = CGFloat(x * x * x * (10 - 15 * x + 6 * x * x))
                return CGPoint(x: p.x + (move.to.x - p.x) * s, y: p.y + (move.to.y - p.y) * s)
            }
            return p
        }

        /// 120 Hz samples plus button events on the path, in time order, as
        /// the recorder writes them.
        var recording: CursorRecording {
            var timed: [(Double, CursorTelemetry.Event)] = []
            for i in 0...Int(duration * 120) {
                let t = Double(i) / 120, p = position(at: t)
                timed.append((t, .move(time: t, x: Float(p.x), y: Float(p.y))))
            }
            for click in clicks {
                let p = position(at: click.down)
                timed.append((click.down, .button(time: click.down, button: .left, down: true, x: Float(p.x), y: Float(p.y))))
                if let up = click.up {
                    let q = position(at: up)
                    timed.append((up, .button(time: up, button: .left, down: false, x: Float(q.x), y: Float(q.y))))
                }
            }
            let events = timed.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
            let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 800, height: 600), pixelSize: pixels,
                                                frameRate: 60, cursorHiddenInVideo: true, overlaysInTelemetry: true)
            return CursorRecording(header: header, events: [.start(time: 0)] + events)
        }
    }

    private let gestures = [
        // Arrive on a button, settle for 150 ms, click, then move on.
        Gesture(name: "pause", origin: CGPoint(x: 0.2, y: 0.3),
                moves: [(0.5, 0.8, CGPoint(x: 0.45, y: 0.3)), (1.4, 1.7, CGPoint(x: 0.3, y: 0.5))],
                clicks: [(0.95, 1.05)], duration: 2.2),
        // Click the moment the hand arrives, the case a spring misses most,
        // after a quick and after an unhurried move.
        Gesture(name: "arrival", origin: CGPoint(x: 0.2, y: 0.3),
                moves: [(0.5, 0.75, CGPoint(x: 0.45, y: 0.6))],
                clicks: [(0.75, 0.83)], duration: 1.5),
        Gesture(name: "slow arrival", origin: CGPoint(x: 0.2, y: 0.3),
                moves: [(0.5, 1.0, CGPoint(x: 0.45, y: 0.6))],
                clicks: [(1.0, 1.08)], duration: 1.8),
        // Drag with the button held, release, and move straight away.
        Gesture(name: "drag", origin: CGPoint(x: 0.45, y: 0.6),
                moves: [(0.4, 0.8, CGPoint(x: 0.7, y: 0.55)), (1.05, 1.35, CGPoint(x: 0.5, y: 0.5))],
                clicks: [(0.3, 1.0)], duration: 1.8),
        // Double-click after a long move; one press has no recorded release.
        Gesture(name: "double", origin: CGPoint(x: 0.7, y: 0.55),
                moves: [(0.3, 0.6, CGPoint(x: 0.3, y: 0.4))],
                clicks: [(0.7, 0.77), (0.88, nil)], duration: 1.5),
    ]

    private func pixelDistance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot((a.x - b.x) * Self.pixels.width, (a.y - b.y) * Self.pixels.height))
    }

    func testSmoothedPointerIsOnTheRealPointerAtEveryClickAndThroughDrags() throws {
        for smoothing in [0.5, 1.0] {
            for gesture in gestures {
                let recording = gesture.recording
                XCTAssertEqual(recording.clicks.count, gesture.clicks.count)
                let track = CursorMotion.buildTrack(from: recording, smoothing: smoothing)
                XCTAssertFalse(track.xs.isEmpty)
                for click in recording.clicks {
                    let drawn = try XCTUnwrap(track.position(at: click.time))
                    XCTAssertLessThanOrEqual(pixelDistance(drawn, click.position), 0.5,
                        "\(gesture.name) at smoothing \(smoothing): pointer off the click at \(click.time)")
                    let held = stride(from: click.time, through: click.upTime ?? click.time, by: 0.01)
                    for t in held {
                        let real = try XCTUnwrap(recording.rawPosition(at: t))
                        XCTAssertLessThanOrEqual(pixelDistance(try XCTUnwrap(track.position(at: t)), real), 0.5,
                            "\(gesture.name) at smoothing \(smoothing): held pointer left the real one at \(t)")
                    }
                }
            }
        }
    }

    func testSmoothingStillShapesMotionAwayFromClicks() throws {
        // Mid-way through the move after the click, the spring trails the hand.
        let gesture = gestures[0]
        let track = CursorMotion.buildTrack(from: gesture.recording, smoothing: 0.5)
        let real = gesture.position(at: 1.55)
        XCTAssertGreaterThan(pixelDistance(try XCTUnwrap(track.position(at: 1.55)), real), 20)
        // Long after the last click the pointer still settles on the real one.
        XCTAssertLessThan(pixelDistance(try XCTUnwrap(track.position(at: 2.2)), gesture.position(at: 2.2)), 1)
    }

    func testSnappingOntoClicksNeverMakesThePointerJumpOrDart() throws {
        for smoothing in [0.5, 1.0] {
            for gesture in gestures {
                let recording = gesture.recording
                let track = CursorMotion.buildTrack(from: recording, smoothing: smoothing)
                var largestRaw = 0.0, largestDrawn = 0.0
                var previousRaw = try XCTUnwrap(recording.rawPosition(at: 0))
                var previousDrawn = try XCTUnwrap(track.position(at: 0))
                for i in 1...Int((gesture.duration + 0.5) * 240) {
                    let t = Double(i) / 240
                    let raw = try XCTUnwrap(recording.rawPosition(at: t))
                    let drawn = try XCTUnwrap(track.position(at: t))
                    largestRaw = max(largestRaw, pixelDistance(raw, previousRaw))
                    largestDrawn = max(largestDrawn, pixelDistance(drawn, previousDrawn))
                    previousRaw = raw
                    previousDrawn = drawn
                }
                XCTAssertGreaterThan(largestRaw, 5)
                XCTAssertLessThanOrEqual(largestDrawn, 1.5 * largestRaw,
                    "\(gesture.name) at smoothing \(smoothing): \(largestDrawn) px step vs \(largestRaw) px real")
            }
        }
    }

    func testClickSnapWeightRampsBeforeThePressAndHoldsUntilRelease() {
        let clicks = [CursorRecording.Click(time: 1, upTime: 1.3, button: .left, position: .zero),
                      CursorRecording.Click(time: 2, upTime: nil, button: .right, position: .zero)]
        let snap = CursorClickSnap(clicks: clicks, leadIn: 0.2, gridStart: 0, gridInterval: 1.0 / 120)
        XCTAssertEqual(snap.weight(at: 0.5), 0)
        XCTAssertEqual(snap.weight(at: 0.8), 0, accuracy: 0.000001)
        XCTAssertEqual(snap.weight(at: 0.9), 0.5, accuracy: 0.000001)
        XCTAssertEqual(snap.weight(at: 1), 1)
        XCTAssertEqual(snap.weight(at: 1.3), 1)
        XCTAssertEqual(snap.weight(at: 1.31), 0)
        XCTAssertEqual(snap.weight(at: 2), 1)
        XCTAssertEqual(snap.weight(at: 2.5), 0)
        XCTAssertEqual(snap.weight(at: .nan), 0)
        // A hold ends on the first track sample at or after the release.
        XCTAssertEqual(snap.holdEnds.first ?? 0, 1.3, accuracy: 1.0 / 120)
        XCTAssertGreaterThanOrEqual(snap.holdEnds.first ?? 0, 1.3)
        XCTAssertTrue(CursorClickSnap().isEmpty)
        XCTAssertEqual(CursorClickSnap().weight(at: 1), 0)
    }
}

final class CameraPathTests: XCTestCase {
    private let layout = VideoSceneGeometry.layout(contentSize: CGSize(width: 1920, height: 1080),
                                                   crop: CGRect(x: 0, y: 0, width: 1, height: 1),
                                                   frame: VideoFrameStyle())!

    private func zoom(_ start: Double, _ end: Double, level: CGFloat = 2, center: CGPoint = CGPoint(x: 0.5, y: 0.5),
                      follows: Bool = false) -> CameraPathBuilder.Zoom {
        CameraPathBuilder.Zoom(start: start, end: end, level: level, center: center, follows: follows,
                               rampIn: 0.8, rampOut: 0.8)
    }

    func testIdentityOutsideZoomsAndFullLevelOnPlateau() {
        let path = CameraPathBuilder.build(zooms: [zoom(2, 6)], layout: layout, cursor: nil, connect: true)
        XCTAssertTrue(path.state(at: 1).isIdentity)
        XCTAssertTrue(path.state(at: 7).isIdentity)
        XCTAssertEqual(path.state(at: 4).zoom, 2, accuracy: 0.001)
        let ramp = path.state(at: 2.4).zoom
        XCTAssertGreaterThan(ramp, 1)
        XCTAssertLessThan(ramp, 2)
    }

    func testFocusStaysInsideCanvasForEdgeTargets() {
        let path = CameraPathBuilder.build(zooms: [zoom(0, 5, level: 3, center: CGPoint(x: 0, y: 1))],
                                           layout: layout, cursor: nil, connect: true)
        for t in stride(from: 0.0, through: 5.0, by: 0.05) {
            let state = path.state(at: t)
            let visible = state.visibleRect
            XCTAssertGreaterThanOrEqual(visible.minX, -0.0001)
            XCTAssertLessThanOrEqual(visible.maxY, 1.0001)
        }
    }

    func testConnectedZoomsPanWithoutZoomingOut() {
        let zooms = [zoom(0, 3, center: CGPoint(x: 0.3, y: 0.3)), zoom(3.5, 6, center: CGPoint(x: 0.7, y: 0.7))]
        let connected = CameraPathBuilder.build(zooms: zooms, layout: layout, cursor: nil, connect: true)
        let separate = CameraPathBuilder.build(zooms: zooms, layout: layout, cursor: nil, connect: false)
        XCTAssertEqual(connected.state(at: 3.25).zoom, 2, accuracy: 0.01)
        XCTAssertLessThan(separate.state(at: 3.25).zoom, 1.01)
        XCTAssertEqual(connected.state(at: 5.5).focus.x, 0.7, accuracy: 0.03)
    }

    func testTouchingZoomsWithDifferentLevelsBlendSmoothly() {
        let path = CameraPathBuilder.build(zooms: [zoom(0, 3, level: 1.5), zoom(3, 6, level: 3)],
                                           layout: layout, cursor: nil, connect: true)
        var previous = path.state(at: 1).zoom
        for t in stride(from: 1.0, through: 5.0, by: 1.0 / 60) {
            let z = path.state(at: t).zoom
            XCTAssertLessThan(abs(z - previous), 0.1, "zoom jumped at \(t)")
            previous = z
        }
    }

    func testFollowingZoomKeepsThePointerInView() {
        let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 960, height: 540),
                                            pixelSize: CGSize(width: 1920, height: 1080), frameRate: 60,
                                            cursorHiddenInVideo: true, overlaysInTelemetry: true)
        // Pointer sweeps left to right over six seconds.
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        for i in 0...360 { events.append(.move(time: Double(i) / 60, x: Float(0.1 + 0.8 * Double(i) / 360), y: 0.5)) }
        let track = CursorMotion.buildTrack(from: CursorRecording(header: header, events: events), smoothing: 0.3)
        let path = CameraPathBuilder.build(zooms: [zoom(0, 6, level: 2.5, follows: true)], layout: layout,
                                           cursor: track, connect: true)
        for t in stride(from: 1.5, through: 5.0, by: 0.1) {
            let state = path.state(at: t)
            let p = layout.sceneNormalized(forContent: track.position(at: t)!)
            XCTAssertTrue(state.visibleRect.insetBy(dx: -0.02, dy: -0.02).contains(p), "pointer left view at \(t)")
        }
    }

    func testSmootherstepEndpoints() {
        XCTAssertEqual(CameraPathBuilder.smootherstep(0), 0)
        XCTAssertEqual(CameraPathBuilder.smootherstep(1), 1)
        XCTAssertEqual(CameraPathBuilder.smootherstep(0.5), 0.5, accuracy: 0.0001)
    }
}

final class AutoZoomPlannerTests: XCTestCase {
    private func recording(clicks: [(Double, CGFloat, CGFloat)]) -> CursorRecording {
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        for (t, x, y) in clicks {
            events.append(.button(time: t, button: .left, down: true, x: Float(x), y: Float(y)))
            events.append(.button(time: t + 0.1, button: .left, down: false, x: Float(x), y: Float(y)))
        }
        let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 100, height: 100),
                                            pixelSize: CGSize(width: 100, height: 100), frameRate: 30,
                                            cursorHiddenInVideo: true, overlaysInTelemetry: true)
        return CursorRecording(header: header, events: events)
    }

    func testClustersNearbyClicksAndSkipsOffscreenOnes() {
        let rec = recording(clicks: [(2, 0.5, 0.5), (3, 0.52, 0.5), (10, 0.2, 0.2), (15, 1.4, 0.5)])
        let suggestions = AutoZoomPlanner.suggestions(recording: rec, track: nil, range: 0...20, level: 2)
        XCTAssertEqual(suggestions.count, 2)
        XCTAssertEqual(suggestions[0].start, 2 - AutoZoomPlanner.leadIn, accuracy: 0.001)
        XCTAssertEqual(suggestions[0].end, 3 + AutoZoomPlanner.tail, accuracy: 0.001)
        XCTAssertEqual(suggestions[1].center.x, 0.2, accuracy: 0.0001)
        XCTAssertEqual(suggestions[1].center.y, 0.2, accuracy: 0.0001)
    }

    func testWideClustersZoomLessAndRespectOccupiedRanges() {
        let rec = recording(clicks: [(2, 0.1, 0.1), (3, 0.9, 0.9)])
        let wide = AutoZoomPlanner.suggestions(recording: rec, track: nil, range: 0...20, level: 2.5)
        XCTAssertEqual(wide.first?.level ?? 0, 1.25, accuracy: 0.001)
        XCTAssertTrue(AutoZoomPlanner.suggestions(recording: rec, track: nil, range: 0...20, level: 2,
                                                  avoiding: [1...5]).isEmpty)
        XCTAssertTrue(AutoZoomPlanner.suggestions(recording: rec, track: nil, range: 10...20, level: 2).isEmpty)
    }
}

final class VideoSceneGeometryTests: XCTestCase {
    private let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    func testWithoutFrameCanvasIsTheEvenContentSize() throws {
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 1001, height: 601),
                                                             crop: full, frame: VideoFrameStyle()))
        XCTAssertEqual(layout.canvasSize, CGSize(width: 1000, height: 600))
        XCTAssertEqual(layout.videoRect, CGRect(origin: .zero, size: layout.canvasSize))
        XCTAssertEqual(layout.cornerRadius, 0)
    }

    func testFramePaddingCentersTheRecording() throws {
        var frame = VideoFrameStyle()
        frame.enabled = true
        frame.padding = 0.1
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 1920, height: 1080),
                                                             crop: full, frame: frame))
        XCTAssertEqual(layout.canvasSize, CGSize(width: 2136, height: 1296))
        XCTAssertEqual(layout.videoRect.midX, layout.canvasSize.width / 2, accuracy: 0.5)
        XCTAssertEqual(layout.videoRect.midY, layout.canvasSize.height / 2, accuracy: 0.5)
        XCTAssertEqual(layout.contentScale, 1, accuracy: 0.001)
        XCTAssertGreaterThan(layout.cornerRadius, 0)
    }

    func testFixedAspectRatiosProduceThatShapeAndFitTheRecording() throws {
        for aspect in VideoAspectRatio.allCases where aspect != .auto {
            var frame = VideoFrameStyle()
            frame.aspect = aspect
            let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 1920, height: 1080),
                                                                 crop: full, frame: frame))
            XCTAssertEqual(layout.canvasSize.width / layout.canvasSize.height, aspect.ratio!, accuracy: 0.01)
            XCTAssertTrue(CGRect(origin: .zero, size: layout.canvasSize).insetBy(dx: -1, dy: -1).contains(layout.videoRect))
            XCTAssertLessThanOrEqual(max(layout.canvasSize.width, layout.canvasSize.height), VideoSceneGeometry.maxDimension)
        }
    }

    func testCropAndInverseMappingRoundTrip() throws {
        var frame = VideoFrameStyle()
        frame.enabled = true
        let crop = CGRect(x: 0.2, y: 0.1, width: 0.5, height: 0.6)
        let layout = try XCTUnwrap(VideoSceneGeometry.layout(contentSize: CGSize(width: 1000, height: 800),
                                                             crop: crop, frame: frame, scale: 0.5))
        for p in [CGPoint(x: 0.2, y: 0.1), CGPoint(x: 0.45, y: 0.4), CGPoint(x: 0.7, y: 0.7)] {
            let back = layout.contentNormalized(forScene: layout.sceneNormalized(forContent: p))
            XCTAssertEqual(back.x, p.x, accuracy: 0.0001)
            XCTAssertEqual(back.y, p.y, accuracy: 0.0001)
        }
        let corner = layout.canvasPoint(forContent: CGPoint(x: 0.2, y: 0.1))
        XCTAssertEqual(corner.x, layout.videoRect.minX, accuracy: 0.001)
        XCTAssertEqual(corner.y, layout.videoRect.minY, accuracy: 0.001)
    }

    func testRejectsDegenerateInput() {
        XCTAssertNil(VideoSceneGeometry.layout(contentSize: CGSize(width: 0, height: 10), crop: full, frame: VideoFrameStyle()))
        XCTAssertNil(VideoSceneGeometry.layout(contentSize: CGSize(width: CGFloat.nan, height: 10), crop: full,
                                               frame: VideoFrameStyle()))
    }

    func testCameraTransformKeepsFocusCentered() {
        let state = CameraState(zoom: 2, focus: CGPoint(x: 0.25, y: 0.25))
        let size = CGSize(width: 1000, height: 500)
        let mapped = CGPoint(x: 250, y: 125).applying(state.transform(canvasSize: size))
        XCTAssertEqual(mapped.x, 500, accuracy: 0.001)
        XCTAssertEqual(mapped.y, 250, accuracy: 0.001)
        // Flipping to Core Image coordinates maps the same point consistently.
        let ci = VideoSceneRenderer.coreImageTransform(state.transform(canvasSize: size), height: 500)
        let p = CGPoint(x: 250, y: 500 - 125).applying(ci)
        XCTAssertEqual(p.x, 500, accuracy: 0.001)
        XCTAssertEqual(p.y, 250, accuracy: 0.001)
    }
}

final class KeystrokeAndCaptionTimelineTests: XCTestCase {
    private func key(_ t: Double, _ c: String, _ mods: UInt32 = 0) -> CursorRecording.Key {
        CursorRecording.Key(time: t, keyCode: 0, modifiers: mods, characters: c)
    }

    func testShortcutsStandAloneAndTypingAccumulates() {
        let labels = KeystrokeTimeline.labels(from: [key(0, "h"), key(0.2, "i"), key(0.4, "Space"), key(0.6, "x"),
                                                     key(1, "s", KeystrokeTimeline.commandMask | KeystrokeTimeline.shiftMask)],
                                              shortcutsOnly: false)
        XCTAssertEqual(labels.map(\.text), ["h", "hi", "hi ", "hi x", "⇧ ⌘ S"], "typing grows key by key")
        XCTAssertEqual(labels[0].start, 0, accuracy: 0.0001)
        XCTAssertEqual(labels[3].end, 1, accuracy: 0.0001, "a new label replaces the previous one")
    }

    func testShortcutsOnlyHidesTyping() {
        let labels = KeystrokeTimeline.labels(from: [key(0, "h"), key(1, "↩"), key(2, "c", KeystrokeTimeline.commandMask)],
                                              shortcutsOnly: true)
        XCTAssertEqual(labels.map(\.text), ["⌘ C"])
    }

    func testCharactersTypedWithOptionAreTyping() {
        // An e-mail address typed on a German layout (⌥L is "@"), then a
        // word jump and a ⌥Space launcher. Takes recorded with All
        // Keystrokes, or by older builds, hold such presses.
        let option = KeystrokeTimeline.optionMask
        let keys = [key(0, "a"), key(0.2, "@", option), key(0.4, "b"), key(1, "←", option), key(2, "Space", option)]
        XCTAssertEqual(KeystrokeTimeline.labels(from: keys, shortcutsOnly: false).map(\.text),
                       ["a", "a@", "a@b", "⌥ ←", "⌥ Space"])
        XCTAssertEqual(KeystrokeTimeline.labels(from: keys, shortcutsOnly: true).map(\.text), ["⌥ ←", "⌥ Space"],
                       "Shortcuts only must hide what was typed with ⌥")
    }

    func testActiveLabelFades() {
        let labels = [KeystrokeTimeline.Label(start: 1, end: 2, text: "⌘ C")]
        XCTAssertNil(KeystrokeTimeline.active(at: 0.5, in: labels))
        XCTAssertEqual(KeystrokeTimeline.active(at: 1.5, in: labels)?.1 ?? 0, 1)
        XCTAssertLessThan(KeystrokeTimeline.active(at: 1.95, in: labels)?.1 ?? 1, 1)
    }

    func testCaptionSegmentationAndSubRip() {
        let words = ["Hello", "there.", "This", "is", "a", "long", "caption", "line"].enumerated().map { i, w in
            CaptionTimeline.Word(text: w, start: Double(i) * 0.4, end: Double(i) * 0.4 + 0.3)
        }
        let segments = CaptionTimeline.segments(from: words, maxWords: 4)
        XCTAssertEqual(segments.map(\.text), ["Hello there.", "This is a long", "caption line"])
        let srt = CaptionTimeline.srt(segments) { $0 }
        XCTAssertTrue(srt.hasPrefix("1\n00:00:00,000 --> 00:00:00,700\nHello there.\n"))
        XCTAssertTrue(srt.contains("3\n"))
    }
}

final class VideoProjectPersistenceTests: XCTestCase {
    func testRoundTripKeepsSegmentsAndLook() throws {
        var look = VideoLook()
        look.frame.enabled = true
        look.frame.aspect = .square
        look.cursor.size = 2
        let project = VideoProject(sourceDuration: 30, look: look)
        project.trimStart = 1
        project.zooms = [VideoZoomSegment(startTime: 2, endTime: 5, zoomLevel: 2.5, followsCursor: true, isAutomatic: true)]
        project.cuts = [VideoCutSegment(startTime: 8, endTime: 9)]
        project.texts = [VideoTextSegment(startTime: 3, endTime: 4, text: "Hi")]
        project.captions = [VideoCaptionSegment(startTime: 1, endTime: 2, text: "Hello")]
        let copy = try XCTUnwrap(project.copy())
        XCTAssertEqual(copy.encoded(), project.encoded())
        XCTAssertTrue(copy.zooms[0].followsCursor)
        XCTAssertEqual(copy.look, look)
        XCTAssertTrue(copy.hasEdits)
    }

    func testMissingKeysAndCorruptSegmentsDecodeLeniently() throws {
        let json = """
        {"sourceDuration": 20, "trimEnd": 50, "look": {"frame": {"padding": 9, "aspect": "nonsense"}},
         "zooms": [{"startTime": 1, "endTime": 3, "zoomLevel": 99}, "garbage", {"startTime": 30, "endTime": 40}],
         "cuts": [{"id": "not-a-uuid", "startTime": 4, "endTime": 5}]}
        """
        let project = try XCTUnwrap(VideoProject.decode(Data(json.utf8)))
        XCTAssertEqual(project.trimEnd, 20)
        XCTAssertEqual(project.look.frame.padding, VideoFrameStyle.paddingRange.upperBound)
        XCTAssertEqual(project.look.frame.aspect, .auto)
        XCTAssertEqual(project.zooms.count, 1, "the corrupt entry and the out-of-range zoom are dropped")
        XCTAssertEqual(project.zooms[0].zoomLevel, VideoZoomSegment.maxZoom)
        XCTAssertFalse(project.zooms[0].followsCursor)
        XCTAssertEqual(project.cuts.count, 1)
        XCTAssertNil(VideoProject.decode(Data("{}".utf8)), "a project without a source duration is unusable")
    }

    func testRememberedLookRoundTrips() {
        withDefaults([VideoLook.defaultsKey: nil]) {
            XCTAssertNil(VideoLook.remembered())
            var look = VideoLook.recordingDefault
            look.zoom.defaultLevel = 2.2
            look.remember()
            XCTAssertEqual(VideoLook.remembered(), look)
        }
    }

    func testUntouchedProjectHasNoEdits() {
        XCTAssertFalse(VideoProject(sourceDuration: 10, look: VideoLook()).hasEdits)
        XCTAssertTrue(VideoProject(sourceDuration: 10, look: VideoLook.recordingDefault).hasEdits)
    }
}

final class PointerSamplerTests: XCTestCase {
    func testStationaryPollsWriteNothingAndPausesGetAHoldSample() {
        var sampler = PointerSampler()
        let up = [false, false, false]
        XCTAssertEqual(sampler.sample(time: 0, x: 0.1, y: 0.1, buttons: up), [.move(time: 0, x: 0.1, y: 0.1)])
        XCTAssertEqual(sampler.sample(time: 0.008, x: 0.1, y: 0.1, buttons: up), [], "stationary poll")
        // Moving again ten seconds later first records where it rested.
        let resumed = sampler.sample(time: 10, x: 0.5, y: 0.5, buttons: up)
        XCTAssertEqual(resumed, [.move(time: 10 - PointerSampler.sampleInterval, x: 0.1, y: 0.1),
                                 .move(time: 10, x: 0.5, y: 0.5)])
        // Continuous motion needs no extra samples.
        XCTAssertEqual(sampler.sample(time: 10.008, x: 0.6, y: 0.5, buttons: up), [.move(time: 10.008, x: 0.6, y: 0.5)])
        let pressed = sampler.sample(time: 10.016, x: 0.6, y: 0.5, buttons: [true, false, false])
        XCTAssertEqual(pressed, [.button(time: 10.016, button: .left, down: true, x: 0.6, y: 0.5)])
    }

    /// The take leaves the recording bar out, so a click on it is none to
    /// whoever watches, and Studio must not zoom in on it.
    func testAPressOnSomethingHiddenIsNoClick() {
        var sampler = PointerSampler()
        let up = [false, false, false], down = [true, false, false]
        var events = sampler.sample(time: 0, x: 0.1, y: 0.1, buttons: up, pressCounts: [1, 0])
        // Pressed on it and released beside it. Then a tap on it between two polls.
        events += sampler.sample(time: 0.008, x: 0.2, y: 0.1, isHidden: true, buttons: down, pressCounts: [2, 0])
        events += sampler.sample(time: 0.016, x: 0.3, y: 0.1, buttons: up, pressCounts: [2, 0])
        events += sampler.sample(time: 0.024, x: 0.2, y: 0.1, isHidden: true, buttons: up, pressCounts: [3, 0]) { _ in 0.003 }
        XCTAssertEqual(events, [.move(time: 0, x: 0.1, y: 0.1), .move(time: 0.008, x: 0.2, y: 0.1),
                                .move(time: 0.016, x: 0.3, y: 0.1), .move(time: 0.024, x: 0.2, y: 0.1)], "the pointer is still there")

        // A drag that only ends there stays whole.
        events = sampler.sample(time: 0.032, x: 0.5, y: 0.5, buttons: down, pressCounts: [4, 0])
        events += sampler.sample(time: 0.040, x: 0.2, y: 0.1, isHidden: true, buttons: up, pressCounts: [4, 0])
        XCTAssertEqual(events, [.button(time: 0.032, button: .left, down: true, x: 0.5, y: 0.5),
                                .button(time: 0.040, button: .left, down: false, x: 0.2, y: 0.1)])
    }

    func testHoldSamplesKeepThePointerStillAndIdleHidingWorking() {
        var sampler = PointerSampler()
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        for t in stride(from: 0.0, through: 1, by: 0.008) { events += sampler.sample(time: t, x: Float(t) * 0.2, y: 0.5, buttons: [false, false, false]) }
        for t in stride(from: 1.008, through: 11, by: 0.008) { events += sampler.sample(time: t, x: 0.2, y: 0.5, buttons: [false, false, false]) }
        events += sampler.sample(time: 11.008, x: 0.8, y: 0.5, buttons: [false, false, false])
        let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 100, height: 100), pixelSize: CGSize(width: 100, height: 100),
                                            frameRate: 30, cursorHiddenInVideo: true, overlaysInTelemetry: true)
        let track = CursorMotion.buildTrack(from: CursorRecording(header: header, events: events), smoothing: 0)
        XCTAssertEqual(track.position(at: 6)?.x ?? 0, 0.2, accuracy: 0.001, "no drift while resting")
        XCTAssertEqual(track.idleOpacity(at: 8, delay: 2), 0, "idle hiding sees the pause")
    }
}

/// A trackpad tap posts its press and release almost together, usually both
/// between two 8 ms polls of the button state. The window server's press
/// count still counts it.
final class PointerSamplerTapTests: XCTestCase {
    private let up = [false, false, false]
    private let leftDown = [true, false, false]
    private let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 100, height: 100),
                                                pixelSize: CGSize(width: 200, height: 200), frameRate: 60,
                                                cursorHiddenInVideo: true, overlaysInTelemetry: true)

    private func changes(_ events: [CursorTelemetry.Event]) -> [(time: Double, button: CursorTelemetry.Button, down: Bool)] {
        events.compactMap { event in
            guard case let .button(time, button, down, _, _) = event else { return nil }
            return (time, button, down)
        }
    }

    private func assertIncreasing(_ times: [Double], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(times, times.sorted(), "changes out of order: \(times)", file: file, line: line)
    }

    func testATapBetweenTwoPollsBecomesAClick() throws {
        var sampler = PointerSampler()
        var events: [CursorTelemetry.Event] = [.start(time: 1)]
        events += sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 7])
        // The states never changed, but the left press count advanced.
        events += sampler.sample(time: 1.008, x: 0.5, y: 0.5, buttons: up, pressCounts: [41, 7]) { _ in 0.003 }
        let tap = changes(events)
        XCTAssertEqual(tap.map(\.down), [true, false])
        XCTAssertEqual(tap.map(\.button), [.left, .left])
        XCTAssertEqual(tap[0].time, 1.005, accuracy: 1e-9, "pressed when the window server saw it")
        XCTAssertGreaterThan(tap[1].time, tap[0].time)
        XCTAssertLessThanOrEqual(tap[1].time, 1.008)
        // Studio gets a click to ripple and zoom on.
        let recording = CursorRecording(header: header, events: events)
        XCTAssertEqual(recording.clicks.count, 1)
        XCTAssertEqual(recording.clicks[0].time, 0.005, accuracy: 1e-9)
        XCTAssertNotNil(recording.clicks[0].upTime)
        XCTAssertNotNil(CursorClickEffect.activeClick(at: 0.2, clicks: recording.clicks))
        XCTAssertEqual(AutoZoomPlanner.suggestions(recording: recording, track: nil, range: 0...10, level: 2).count, 1)
    }

    func testATwoFingerTapIsARightClick() {
        var sampler = PointerSampler()
        _ = sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 7])
        let tap = changes(sampler.sample(time: 1.008, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 8]) { _ in 0.002 })
        XCTAssertEqual(tap.map(\.button), [.right, .right])
        XCTAssertEqual(tap.map(\.down), [true, false])
    }

    func testEveryCountedTapBecomesItsOwnClick() {
        var sampler = PointerSampler()
        _ = sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 7])
        // A stalled timer let two taps pass between polls.
        let taps = changes(sampler.sample(time: 1.2, x: 0.5, y: 0.5, buttons: up, pressCounts: [42, 7]) { _ in 0.05 })
        XCTAssertEqual(taps.map(\.down), [true, false, true, false])
        assertIncreasing(taps.map(\.time))
        XCTAssertGreaterThan(taps[0].time, 1)
        XCTAssertEqual(taps[2].time, 1.15, accuracy: 1e-9, "the latest press keeps its real time")
        XCTAssertLessThanOrEqual(taps[3].time, 1.2)
    }

    func testAHeldPressIsOneClick() {
        var sampler = PointerSampler()
        _ = sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 7])
        let press = changes(sampler.sample(time: 1.008, x: 0.5, y: 0.5, buttons: leftDown, pressCounts: [41, 7]))
        XCTAssertEqual(press.map(\.down), [true])
        XCTAssertEqual(press[0].time, 1.008, "an ordinary press is stamped when the poll saw it")
        XCTAssertTrue(changes(sampler.sample(time: 1.016, x: 0.5, y: 0.5, buttons: leftDown, pressCounts: [41, 7])).isEmpty)
        let release = changes(sampler.sample(time: 1.3, x: 0.5, y: 0.5, buttons: up, pressCounts: [41, 7]))
        XCTAssertEqual(release.map(\.down), [false])
        XCTAssertEqual(release[0].time, 1.3)
    }

    func testACountArrivingAfterTheStateAddsNoClick() {
        // The count was read just before the press, the state just after.
        var sampler = PointerSampler()
        _ = sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 7])
        XCTAssertEqual(changes(sampler.sample(time: 1.008, x: 0.5, y: 0.5, buttons: leftDown, pressCounts: [40, 7]))
            .map(\.down), [true])
        XCTAssertTrue(changes(sampler.sample(time: 1.016, x: 0.5, y: 0.5, buttons: leftDown, pressCounts: [41, 7])).isEmpty)
        XCTAssertEqual(changes(sampler.sample(time: 1.3, x: 0.5, y: 0.5, buttons: up, pressCounts: [41, 7])).map(\.down), [false])
    }

    func testAReleaseAndATapInOnePollStayInOrder() {
        var sampler = PointerSampler()
        var events: [CursorTelemetry.Event] = [.start(time: 1)]
        events += sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 7])
        events += sampler.sample(time: 1.008, x: 0.5, y: 0.5, buttons: leftDown, pressCounts: [41, 7])
        // Released, then tapped again, all before the next poll.
        let later = sampler.sample(time: 1.1, x: 0.5, y: 0.5, buttons: up, pressCounts: [42, 7]) { _ in 0.03 }
        events += later
        XCTAssertEqual(changes(later).map(\.down), [false, true, false])
        assertIncreasing(changes(later).map(\.time))
        let recording = CursorRecording(header: header, events: events)
        XCTAssertEqual(recording.clicks.count, 2)
        XCTAssertTrue(recording.clicks.allSatisfy { $0.upTime != nil }, "both clicks end")
    }

    func testCounterJumpsAndWrapsAreHandled() {
        var sampler = PointerSampler()
        _ = sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 7])
        XCTAssertTrue(changes(sampler.sample(time: 1.008, x: 0.5, y: 0.5, buttons: up, pressCounts: [4000, 7])).isEmpty,
                      "a jump is a reset, not thousands of clicks")
        XCTAssertEqual(changes(sampler.sample(time: 1.016, x: 0.5, y: 0.5, buttons: up, pressCounts: [4001, 7])).count, 2,
                       "counting continues from the new value")
        var wrapping = PointerSampler()
        _ = wrapping.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [UInt32.max, 7])
        XCTAssertEqual(changes(wrapping.sample(time: 1.008, x: 0.5, y: 0.5, buttons: up, pressCounts: [0, 7])).count, 2)
    }

    func testPressesWhilePausedAreNotClicks() {
        var sampler = PointerSampler()
        _ = sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up, pressCounts: [40, 7])
        sampler.forgetPresses()
        XCTAssertTrue(changes(sampler.sample(time: 9, x: 0.5, y: 0.5, buttons: up, pressCounts: [45, 9])).isEmpty)
        XCTAssertEqual(changes(sampler.sample(time: 9.008, x: 0.5, y: 0.5, buttons: up, pressCounts: [46, 9])).count, 2)
    }

    func testWithoutPressCountsOnlyStatesProduceClicks() {
        var sampler = PointerSampler()
        _ = sampler.sample(time: 1, x: 0.5, y: 0.5, buttons: up)
        XCTAssertTrue(changes(sampler.sample(time: 1.008, x: 0.5, y: 0.5, buttons: up)).isEmpty)
        XCTAssertEqual(changes(sampler.sample(time: 1.016, x: 0.5, y: 0.5, buttons: leftDown)).map(\.down), [true])
    }

    func testARecoveredTapAfterARestFollowsTheHoldSample() {
        var sampler = PointerSampler()
        _ = sampler.sample(time: 0, x: 0.2, y: 0.5, buttons: up, pressCounts: [40, 7])
        _ = sampler.sample(time: 5, x: 0.2, y: 0.5, buttons: up, pressCounts: [40, 7])
        // A slow poll after a rest: the tap happened well before it.
        let events = sampler.sample(time: 5.1, x: 0.2, y: 0.5, buttons: up, pressCounts: [41, 7]) { _ in 0.09 }
        guard case let .move(holdTime, holdX, _)? = events.first else { return XCTFail("no hold sample first: \(events)") }
        XCTAssertEqual(holdX, 0.2)
        let taps = changes(events)
        XCTAssertEqual(taps.map(\.down), [true, false])
        XCTAssertLessThan(holdTime, taps[0].time, "the resting position is recorded before the tap")
        XCTAssertEqual(taps[0].time, 5.01, accuracy: 1e-9)
    }

    func testTransitionsBetweenTwoPolls() {
        XCTAssertEqual(PointerSampler.transitions(wasDown: false, isDown: false, presses: 0), [])
        XCTAssertEqual(PointerSampler.transitions(wasDown: false, isDown: false, presses: 1), [true, false])
        XCTAssertEqual(PointerSampler.transitions(wasDown: false, isDown: true, presses: 1), [true])
        XCTAssertEqual(PointerSampler.transitions(wasDown: false, isDown: true, presses: 2), [true, false, true])
        XCTAssertEqual(PointerSampler.transitions(wasDown: true, isDown: false, presses: 0), [false])
        XCTAssertEqual(PointerSampler.transitions(wasDown: true, isDown: false, presses: 1), [false, true, false])
        XCTAssertEqual(PointerSampler.transitions(wasDown: true, isDown: true, presses: 0), [])
        XCTAssertEqual(PointerSampler.transitions(wasDown: true, isDown: true, presses: 1), [false, true])
    }

    func testAnImplausiblePressTimeStaysBetweenThePolls() {
        for latest in [-100.0, 0.5, 2, .nan] {
            let times = PointerSampler.times(for: [true, false], after: 1, until: 1.008, latestPress: latest)
            XCTAssertEqual(times.count, 2)
            XCTAssertTrue(times.allSatisfy { $0 > 1 && $0 <= 1.008 }, "\(latest): \(times)")
            assertIncreasing(times)
        }
    }
}

final class CaptionOrderingTests: XCTestCase {
    func testActiveCaptionIgnoresArrayOrder() {
        let late = VideoCaptionSegment(startTime: 5, endTime: 7, text: "late")
        let early = VideoCaptionSegment(startTime: 1, endTime: 3, text: "early")
        XCTAssertEqual(CaptionTimeline.active(at: 2, in: [early, late])?.0.text, "early")
        XCTAssertEqual(CaptionTimeline.active(at: 6, in: [late, early].sorted { $0.startTime < $1.startTime })?.0.text, "late")
        let srt = CaptionTimeline.srt([late, early]) { $0 }
        XCTAssertLessThan(srt.range(of: "early")!.lowerBound, srt.range(of: "late")!.lowerBound)
    }
}

final class KeystrokeFadeTests: XCTestCase {
    func testTypingContinuationsDoNotFlicker() {
        let labels = [KeystrokeTimeline.Label(start: 0, end: 0.2, text: "h"),
                      KeystrokeTimeline.Label(start: 0.2, end: 1.6, text: "hi")]
        XCTAssertEqual(KeystrokeTimeline.active(at: 0.21, in: labels)?.1 ?? 0, 1, "continuation shows at full opacity")
        XCTAssertLessThan(KeystrokeTimeline.active(at: 0.02, in: labels)?.1 ?? 1, 1, "the first label still fades in")
    }
}

final class CursorSwayTests: XCTestCase {
    func testPointerTiltsAgainstItsMotionAndRestsUpright() {
        let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 100, height: 100), pixelSize: CGSize(width: 100, height: 100),
                                            frameRate: 30, cursorHiddenInVideo: true, overlaysInTelemetry: true)
        var events: [CursorTelemetry.Event] = [.start(time: 0)]
        for i in 0...60 { events.append(.move(time: Double(i) / 60, x: Float(i) / 60, y: 0.5)) }
        events.append(.move(time: 3, x: 1, y: 0.5))
        let track = CursorMotion.buildTrack(from: CursorRecording(header: header, events: events), smoothing: 0)
        let moving = CursorSway.angle(at: 0.5, track: track, amount: 1, aspect: 1)
        XCTAssertLessThan(moving, -0.05, "moving right tilts clockwise")
        XCTAssertGreaterThanOrEqual(moving, -CursorSway.maxAngle)
        XCTAssertEqual(CursorSway.angle(at: 2.5, track: track, amount: 1, aspect: 1), 0, accuracy: 0.001, "upright at rest")
        XCTAssertEqual(CursorSway.angle(at: 0.5, track: track, amount: 0, aspect: 1), 0, "off by default")
    }
}
