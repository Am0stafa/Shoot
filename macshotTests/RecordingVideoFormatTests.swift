import AVFoundation
import XCTest

/// How a take is recorded, as set in Settings.
@MainActor
final class RecordingVideoFormatTests: XCTestCase {

    // MARK: Codec

    func testTakesAreH264UnlessTheUserChoseHEVC() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "video-format")
        defer { ScratchDefaults.discard(name) }
        XCTAssertEqual(RecordingVideoFormat.codec(in: defaults), .h264)
        for codec in [VideoCodec.hevc, .h264] {
            RecordingVideoFormat.store(codec, in: defaults)
            XCTAssertEqual(RecordingVideoFormat.codec(in: defaults), codec)
        }
        defaults.set("av1", forKey: RecordingVideoFormat.codecKey)
        XCTAssertEqual(RecordingVideoFormat.codec(in: defaults), .h264, "a choice of a later version")
    }

    func testTheSettingChoosesTheCodecAndMovesToAnotherMac() throws {
        try withDefaults([RecordingVideoFormat.codecKey: nil]) {
            let popup = RecordingCodecPopup()
            XCTAssertEqual(popup.indexOfSelectedItem, 0)
            popup.selectItem(at: 1)
            XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
            XCTAssertEqual(RecordingVideoFormat.codec(), .hevc)
            XCTAssertEqual(RecordingCodecPopup().indexOfSelectedItem, 1)

            let file = try SettingsPortability.exportData().data
            RecordingVideoFormat.store(.h264)
            try SettingsPortability.importData(file)
            XCTAssertEqual(RecordingVideoFormat.codec(), .hevc)
        }
    }

    private func today(_ width: Int = 3024, _ height: Int = 1964, fps: Int = 60) -> NSDictionary {
        VideoEncodingSettings.outputSettings(width: width, height: height, fps: fps, codec: .h264, quality: .high) as NSDictionary
    }

    func testH264TakesKeepTheirSettingsAndAskNoEncoder() {
        let encoding = RecordingVideoFormat.encoding(preferring: .h264, width: 3024, height: 1964, fps: 60) { _ in
            XCTFail("there is nothing to choose")
            return false
        }
        XCTAssertEqual(encoding.codec, .h264)
        XCTAssertEqual(encoding.settings as NSDictionary, today())
    }

    func testARefusedHEVCTakeIsRecordedAsBefore() throws {
        var asked: [[String: Any]] = []
        let encoding = RecordingVideoFormat.encoding(preferring: .hevc, width: 3024, height: 1964, fps: 60) {
            asked.append($0)
            return false
        }
        XCTAssertEqual(encoding.codec, .h264)
        XCTAssertEqual(encoding.settings as NSDictionary, today())
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?[AVVideoCodecKey] as? AVVideoCodecType, .hevc, "the encoder has to know what it is asked for")
    }

    func testHEVCTakesKeepAQualityInsteadOfABitrate() throws {
        let encoding = RecordingVideoFormat.encoding(preferring: .hevc, width: 3024, height: 1964, fps: 60) { _ in true }
        XCTAssertEqual(encoding.codec, .hevc)
        XCTAssertEqual(encoding.settings[AVVideoCodecKey] as? AVVideoCodecType, .hevc)
        // The same picture in the same colors.
        for key in [AVVideoWidthKey, AVVideoHeightKey, AVVideoColorPropertiesKey] {
            XCTAssertEqual(encoding.settings[key] as? NSObject, today()[key] as? NSObject, key)
        }
        let compression = try XCTUnwrap(encoding.settings[AVVideoCompressionPropertiesKey] as? [String: Any])
        XCTAssertNotNil(compression[AVVideoQualityKey])
        XCTAssertNil(compression[AVVideoAverageBitRateKey], "a still screen would fill it")
        XCTAssertEqual(compression[AVVideoAllowFrameReorderingKey] as? Bool, false)
        XCTAssertLessThanOrEqual(try XCTUnwrap(compression[AVVideoMaxKeyFrameIntervalDurationKey] as? Double), 4)
        let still = RecordingVideoFormat.encoding(preferring: .hevc, width: 64, height: 64, fps: 0) { _ in true }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap((still.settings[AVVideoCompressionPropertiesKey] as? [String: Any])?[AVVideoMaxKeyFrameIntervalKey] as? Int), 1)
    }

    // MARK: Scale

    func testRetinaDisplaysAreRecordedAt1xOnlyWhenAsked() throws {
        try withDefaults([RecordingVideoFormat.recordsAt1xKey: nil]) {
            let checkbox = RecordRetinaAt1xCheckbox()
            XCTAssertEqual(checkbox.state, .off)
            XCTAssertEqual(RecordingVideoFormat.pixelsPerPoint(backingScale: 2), 2)

            checkbox.performClick(nil)
            XCTAssertEqual(RecordingVideoFormat.pixelsPerPoint(backingScale: 2), 1)
            XCTAssertEqual(RecordingVideoFormat.pixelsPerPoint(backingScale: 1), 1)
            XCTAssertEqual(RecordRetinaAt1xCheckbox().state, .on)

            let file = try SettingsPortability.exportData().data
            UserDefaults.standard.removeObject(forKey: RecordingVideoFormat.recordsAt1xKey)
            try SettingsPortability.importData(file)
            XCTAssertTrue(RecordingVideoFormat.recordsAt1x())
        }
    }

    /// A drag can start and end between two points of a Retina display. At 1x
    /// the video has no pixel there, and its sides still have to be even.
    func testATakeAt1xCropsWholePoints() throws {
        let take = try configuration(area: CGRect(x: 20.5, y: 100.5, width: 301.5, height: 200.5), pixelsPerPoint: 1)
        XCTAssertEqual([take.pixelWidth, take.pixelHeight], [302, 200])
        XCTAssertEqual(take.sourceRect.size, CGSize(width: 302, height: 200), "else ScreenCaptureKit resamples every frame")
        XCTAssertEqual(take.sourceRect.origin.x, take.sourceRect.origin.x.rounded())
        XCTAssertEqual(take.sourceRect.origin.y, take.sourceRect.origin.y.rounded())
    }

    /// The same area of a Retina display, recorded at both sizes: the pointer,
    /// the camera and a GIF come out alike, whatever the movie's size.
    func testATakeAt1xFitsWhateverIsMeasuredAgainstTheArea() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let area = CGRect(x: 200, y: 300, width: 160, height: 120), pointer = CGPoint(x: 240, y: 330)
        let camera = CGRect(x: 320, y: 300, width: 40, height: 40)

        for (pixelsPerPoint, pixels) in [(CGFloat(2), CGSize(width: 320, height: 240)), (1, CGSize(width: 160, height: 120))] {
            let take = try configuration(area: area, pixelsPerPoint: pixelsPerPoint)
            XCTAssertEqual(CGSize(width: take.pixelWidth, height: take.pixelHeight), pixels)
            XCTAssertEqual(take.capturedRect, area, "the border and the camera are placed by it")

            let library = directory.appendingPathComponent("\(pixelsPerPoint)x"), folder = library.appendingPathComponent("take")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let movie = folder.appendingPathComponent("Recording.mp4")
            try FileManager.default.moveItem(at: try await RecordingMediaFixture.mixedMovie(in: directory, size: pixels), to: movie)
            let region = CursorTelemetryRecorder.globalRegion(forAppKitRect: take.capturedRect)
            let place = CursorTelemetryRecorder.normalized(CGPoint(x: region.minX + pointer.x - area.minX, y: region.minY + pointer.y - area.minY),
                                                           origin: region.origin, size: region.size)
            let data = try CursorTelemetryWriter(url: folder.appendingPathComponent(CursorTelemetry.filename),
                                                 header: take.telemetryHeader(pointerRegion: region))
            for event in [CursorTelemetry.Event.start(time: 0), .move(time: 0, x: place.0, y: place.1)] { data.append(event) }
            data.close()

            let snapshot = try VideoSourceSnapshot.prepare(url: movie, deleteOnClose: false,
                workspaceRoot: directory.appendingPathComponent("working"), recordingRoot: library,
                cleanupQueue: DispatchQueue(label: "macshot.tests.scale"))
            let prepared = try await PreparedVideoSource.load(snapshot)
            let document = VideoEditorDocument(prepared: prepared, asset: try XCTUnwrap(prepared.asset),
                                               externalProjectsRoot: directory.appendingPathComponent("projects"), recordingsRoot: library)
            // The editor draws the pointer this many times its size in points.
            XCTAssertEqual(document.pixelsPerPoint, pixelsPerPoint)
            let position = try XCTUnwrap(document.recording?.rawPosition(at: 1))
            XCTAssertEqual(position.x, 0.25, accuracy: 1e-6)
            XCTAssertEqual(position.y, 0.25, accuracy: 1e-6)
            let bubble = try XCTUnwrap(CameraPlacementTrack.Sample.normalized(frame: camera, in: take.capturedRect, time: 0))
            XCTAssertEqual([bubble.centerX, bubble.centerY, bubble.size], [0.875, 1 - 20.0 / 120, 40.0 / 120])

            let onScreen = VideoExportResolutionMenu.choice(for: .pointSize, canvas: pixels, pixelsPerPoint: document.pixelsPerPoint,
                                                            offersPointSize: true)
            XCTAssertEqual(pixels.width * onScreen.scale, area.width, "the editor's GIF")
            let gif = directory.appendingPathComponent("\(pixelsPerPoint).gif")
            try await RecordingGIFConverter.convert(source: movie, to: gif, fps: 5, scale: 1 / max(1, pixelsPerPoint),
                                                    cancellation: MediaExportCancellation(), progress: { _ in })
            XCTAssertEqual(try GIFTestMedia.decode(gif).size, area.size, "Record GIF")
        }
    }

    private func configuration(area: CGRect, pixelsPerPoint: CGFloat) throws -> RecordingConfiguration {
        try RecordingConfiguration(displayID: 1, rect: area, displayBounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                   backingScale: pixelsPerPoint, frameRate: 30, microphone: false, systemAudio: false,
                                   microphoneDeviceID: nil, excludedWindows: [], filename: "Take")
    }
}
