import CoreGraphics
import XCTest

final class RecordingConfigurationTests: XCTestCase {
    private func make(rect: CGRect = CGRect(x: 20, y: 100, width: 321, height: 213),
                      display: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080),
                      scale: CGFloat = 1, fps: Int = 30) throws -> RecordingConfiguration {
        try RecordingConfiguration(displayID: 42, rect: rect, displayBounds: display,
            backingScale: scale, frameRate: fps, microphone: true, systemAudio: true,
            microphoneDeviceID: "selected-device", excludedWindows: [123], filename: "Test recording")
    }

    func testPixelDimensionsAreEvenAndTheCropMatchesThemOneToOne() throws {
        // An odd side drops its last pixel, keeping the top-left corner, so
        // the crop is exactly the output size and nothing gets resampled.
        let config = try make()
        XCTAssertEqual(config.pixelWidth, 320)
        XCTAssertEqual(config.pixelHeight, 212)
        XCTAssertEqual(config.sourceRect, CGRect(x: 20, y: 767, width: 320, height: 212))
        XCTAssertEqual(config.capturedRect, CGRect(x: 20, y: 101, width: 320, height: 212))
        let retina = try make(scale: 2)
        XCTAssertEqual(retina.pixelWidth, 642)
        XCTAssertEqual(retina.pixelHeight, 426)
        XCTAssertEqual(retina.sourceRect, CGRect(x: 20, y: 767, width: 321, height: 213))
    }

    func testFractionalSelectionSnapsToWholePixels() throws {
        let config = try make(rect: CGRect(x: 20.4, y: 100.3, width: 300.6, height: 200.2))
        XCTAssertEqual(config.pixelWidth, 300)
        XCTAssertEqual(config.pixelHeight, 200)
        for v in [config.sourceRect.minX, config.sourceRect.minY, config.sourceRect.width, config.sourceRect.height] {
            XCTAssertEqual(v, v.rounded(), "crop edge off the pixel grid: \(config.sourceRect)")
        }
        XCTAssertEqual(config.sourceRect.width, CGFloat(config.pixelWidth))
        XCTAssertEqual(config.sourceRect.height, CGFloat(config.pixelHeight))
    }

    func testSnappedAreaStaysOnTheDisplay() throws {
        let config = try make(rect: CGRect(x: 1619.6, y: 0, width: 300.4, height: 1080))
        XCTAssertLessThanOrEqual(config.capturedRect.maxX, 1920)
        XCTAssertGreaterThanOrEqual(config.capturedRect.minY, 0)
        XCTAssertEqual(config.sourceRect.width, CGFloat(config.pixelWidth))
    }

    func testRetinaHalfPointSelectionCropsWholeDevicePixels() throws {
        // A freehand drag on a 2x display often starts or ends on a half
        // point, giving odd device-pixel sides and an origin off the grid.
        let config = try make(rect: CGRect(x: 20.25, y: 100.75, width: 300.5, height: 200.5), scale: 2)
        for edge in [config.sourceRect.minX, config.sourceRect.minY, config.sourceRect.maxX, config.sourceRect.maxY] {
            XCTAssertEqual(edge * 2, (edge * 2).rounded(), "crop edge off the device-pixel grid: \(config.sourceRect)")
        }
        XCTAssertEqual(config.sourceRect.width * 2, CGFloat(config.pixelWidth), "crop and output differ: resampled")
        XCTAssertEqual(config.sourceRect.height * 2, CGFloat(config.pixelHeight), "crop and output differ: resampled")
        XCTAssertEqual(config.pixelWidth, 600)
        XCTAssertEqual(config.pixelHeight, 400)
        XCTAssertEqual(config.capturedRect, CGRect(x: 20.5, y: 101.5, width: 300, height: 200))
        XCTAssertEqual(config.sourceRect, CGRect(x: 20.5, y: 778.5, width: 300, height: 200))
        // Pointer data is normalized to the captured area, so one point of
        // pointer travel is exactly two video pixels.
        let region = CursorTelemetryRecorder.globalRegion(forAppKitRect: config.capturedRect)
        XCTAssertEqual(region.size, config.capturedRect.size)
        XCTAssertEqual(CGFloat(config.pixelWidth) / region.width, 2)
        XCTAssertEqual(CGFloat(config.pixelHeight) / region.height, 2)
    }

    func testOverlaysAndTheTakeUseTheSameStableArea() throws {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let rects = [CGRect(x: 20.25, y: 100.75, width: 300.5, height: 200.5),
                     CGRect(x: 1619.6, y: 0, width: 300.4, height: 1080),
                     CGRect(x: 0.3, y: 0.7, width: 1919.4, height: 1079.2),
                     display]
        for scale: CGFloat in [1, 2] {
            for rect in rects {
                let snapped = try XCTUnwrap(RecordingConfiguration.capturedRect(for: rect, displayBounds: display,
                                                                                backingScale: scale))
                XCTAssertEqual(try make(rect: rect, display: display, scale: scale).capturedRect, snapped)
                XCTAssertTrue(display.contains(snapped), "\(rect) at \(scale)x left the display: \(snapped)")
                // beginRecording hands the snapped area to the engine, which
                // snaps it again: that must not move it.
                XCTAssertEqual(RecordingConfiguration.capturedRect(for: snapped, displayBounds: display,
                                                                   backingScale: scale), snapped)
            }
        }
        XCTAssertEqual(RecordingConfiguration.capturedRect(for: display, displayBounds: display, backingScale: 2), display,
                       "a full-screen take is already on the grid")
        XCTAssertNil(RecordingConfiguration.capturedRect(for: CGRect(x: 1900, y: 0, width: 100, height: 100),
                                                         displayBounds: display, backingScale: 2))
    }

    func testSecondaryDisplayGeometryIsDisplayLocal() throws {
        let config = try make(rect: CGRect(x: -1400, y: 800, width: 200, height: 100),
                              display: CGRect(x: -1440, y: 0, width: 1440, height: 900))
        XCTAssertEqual(config.displayID, 42)
        XCTAssertEqual(config.sourceRect, CGRect(x: 40, y: 0, width: 200, height: 100))
    }

    func testInvalidRegionsAndNonFiniteValuesFailBeforeAnEncoderIsCreated() {
        for rect in [CGRect.zero, CGRect(x: -10, y: 0, width: 100, height: 100),
                     CGRect(x: 1900, y: 0, width: 100, height: 100),
                     CGRect(x: 0, y: 0, width: 1, height: 100),
                     CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100),
                     CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100)] {
            XCTAssertThrowsError(try make(rect: rect))
        }
        for scale: CGFloat in [0, -1, .nan, .infinity, .greatestFiniteMagnitude] {
            XCTAssertThrowsError(try make(scale: scale))
        }
    }

    func testFrameRateCannotOverflowCMTimeScaleOrRequestAnUnsupportedRate() {
        for fps in [0, -1, 121, Int.max, Int.min] { XCTAssertThrowsError(try make(fps: fps)) }
        for fps in [1, 15, 24, 30, 60, 120] { XCTAssertNoThrow(try make(fps: fps)) }
    }

    func testDeviceAndAudioChoicesTravelWithTheConfiguration() throws {
        let config = try make()
        XCTAssertTrue(config.microphone)
        XCTAssertTrue(config.systemAudio)
        XCTAssertEqual(config.microphoneDeviceID, "selected-device")
        XCTAssertEqual(config.excludedWindows, [123])
        XCTAssertEqual(config.filename, "Test recording")
    }

    func testPointerDataHeaderDescribesTheTake() throws {
        var config = try make(rect: CGRect(x: 20.25, y: 100.75, width: 300.5, height: 200.5), scale: 2, fps: 60)
        XCTAssertEqual(config.keystrokeMode, .shortcutsOnly, "typing stays out unless the take asks for it")
        config.hidesCursor = true
        config.overlaysInTelemetry = true
        config.keystrokeMode = .allKeystrokes
        let region = CursorTelemetryRecorder.globalRegion(forAppKitRect: config.capturedRect)
        let created = Date(timeIntervalSince1970: 5)
        XCTAssertEqual(config.telemetryHeader(pointerRegion: region, createdAt: created),
                       CursorTelemetry.Header(sourcePointSize: CGSize(width: 300, height: 200),
                                              pixelSize: CGSize(width: 600, height: 400), frameRate: 60, createdAt: created,
                                              cursorHiddenInVideo: true, overlaysInTelemetry: true,
                                              keystrokeMode: .allKeystrokes))
    }
}

@MainActor
final class RecordingStartupCancellationTests: XCTestCase {
    func testImmediateStopAndRepeatedStartsDoNotInvokeCaptureOrCompleteTwice() async throws {
        // The fake display is never queried: every stop happens synchronously
        // before setup's first turn, including microphone permission work.
        let config = try RecordingConfiguration(displayID: UInt32.max,
            rect: CGRect(x: 0, y: 0, width: 100, height: 100),
            displayBounds: CGRect(x: 0, y: 0, width: 100, height: 100),
            backingScale: 1, frameRate: 30, microphone: true, systemAudio: false,
            microphoneDeviceID: nil, excludedWindows: [], filename: "unused")
        let engine = RecordingEngine()
        let completed = expectation(description: "50 cancelled sessions complete once each")
        completed.expectedFulfillmentCount = 50
        completed.assertForOverFulfill = true
        var count = 0
        engine.onCompletion = { url, error in
            XCTAssertNil(url)
            XCTAssertNotNil(error)
            XCTAssertEqual(engine.state, .idle)
            count += 1
            completed.fulfill()
            if count < 50 {
                engine.startRecording(configuration: config)
                XCTAssertEqual(engine.state, .preparing)
                engine.pauseRecording()
                XCTAssertEqual(engine.state, .preparing)
                engine.stopRecording()
                engine.stopRecording()
            }
        }
        engine.startRecording(configuration: config)
        engine.stopRecording()
        engine.stopRecording()
        await fulfillment(of: [completed], timeout: 5)
        engine.onCompletion = nil
        XCTAssertEqual(count, 50)
        XCTAssertEqual(engine.state, .idle)
    }
}
