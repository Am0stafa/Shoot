import AVFoundation
import XCTest

/// Moments marked while recording: where they land in the movie, and that
/// they are not lost with the app.
@MainActor
final class RecordingMarkersTests: XCTestCase {
    private var directory: URL!
    private var movie: URL { directory.appendingPathComponent("Take.mp4") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    /// The times in the file a take leaves behind, or nil when it leaves none.
    private func marked(_ take: (RecordingMarkerRecorder) -> Void) -> [Double]? {
        let recorder = RecordingMarkerRecorder(url: RecordingMarkers.url(forMovie: movie))
        take(recorder)
        recorder.finish()
        return RecordingMarkers.load(forMovie: movie)?.markers.map(\.time)
    }

    // MARK: - On the movie's clock

    /// The writer, the pointer data and the markers are told the same things
    /// about a take with two pauses. All three must agree on when it was.
    func testAMarkHasTheTimeOfTheFrameAndThePointerDataItWasMadeAt() async throws {
        let queue = DispatchQueue(label: "test.writer")
        let recorder = RecordingMarkerRecorder(url: RecordingMarkers.url(forMovie: movie))
        let firstFrame = Locked<Double?>(nil)
        let writer = try MP4WriterSession.make(queue: queue, url: movie, width: 64, height: 64, fps: 30,
            recordSystemAudio: false, recordMicAudio: false, onSessionStart: {
                recorder.markStart(hostTime: $0.seconds)
                firstFrame.value = $0.seconds
            })
        let pixels = try RecordingMediaFixture.pixels()
        func frame(at host: Double) async throws {
            let time = CMTime(seconds: host, preferredTimescale: 48_000)
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !queue.sync(execute: { writer.handleFrame(pixelBuffer: pixels, presentationTime: time) }) {
                guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("frame at \(host) refused") }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        var pointer: [CursorTelemetry.Event] = []
        func mark(at host: Double) {
            recorder.mark(hostTime: host)
            pointer.append(.key(time: host, down: true, keyCode: 0, modifiers: 0, characters: "m"))
        }
        func pause(at host: Double, for seconds: Double) {
            writer.pause(atSourceTime: CMTime(seconds: host, preferredTimescale: 48_000))
            recorder.pause(hostTime: host)
            pointer.append(.pause(time: host))
            writer.resume(addingPausedDuration: seconds)
            recorder.resume(pausedDuration: seconds)
            pointer.append(.resume(time: host + seconds, pausedDuration: seconds))
        }

        try await frame(at: 100)
        try await frame(at: 100.5)
        mark(at: 100.5)
        pause(at: 101, for: 7.25)
        try await frame(at: 109)
        mark(at: 109)
        pause(at: 109.5, for: 3600)
        try await frame(at: 3711)
        mark(at: 3711)
        writer.requestStop(atSourceTime: CMTime(value: 3712, timescale: 1))
        try await writer.finish()
        recorder.finish()

        let times = try XCTUnwrap(RecordingMarkers.load(forMovie: movie)).markers.map(\.time)
        XCTAssertEqual(times.count, 3)
        for (time, expected) in zip(times, [0.5, 1.75, 3.75]) { XCTAssertEqual(time, expected, accuracy: 0.000_1) }

        let frames = try frameTimes(movie)
        for time in times {
            XCTAssertTrue(frames.contains { abs($0 - time) < 0.001 }, "no frame at \(time) in \(frames)")
        }
        let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 64, height: 64), pixelSize: CGSize(width: 64, height: 64),
                                            frameRate: 30, cursorHiddenInVideo: true, overlaysInTelemetry: true)
        let started = try XCTUnwrap(firstFrame.value)
        XCTAssertEqual(CursorRecording(header: header, events: [.start(time: started)] + pointer).keys.map(\.time), times)
    }

    private func frameTimes(_ url: URL) throws -> [Double] {
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(asset.tracks(withMediaType: .video).first), outputSettings: nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 { times.append(sample.presentationTimeStamp.seconds) }
        }
        return times
    }

    /// The movie stands still during a pause, so it has one moment for all of it.
    func testAMarkDuringAPauseIsWhereTheTakeGoesOn() {
        let times = marked {
            $0.markStart(hostTime: 100)
            $0.pause(hostTime: 104)
            $0.mark(hostTime: 110)
            $0.mark(hostTime: 150)
            $0.resume(pausedDuration: 100)
            $0.mark(hostTime: 206)
        }
        XCTAssertEqual(times, [4, 6])
    }

    func testAPauseBeforeTheFirstFrameIsNotInTheMovie() {
        var clock = RecordingMediaClock()
        clock.pause(at: 90)
        clock.resume(pausedDuration: 5)
        XCTAssertNil(clock.mediaTime(at: 99), "the movie hasn't started")
        clock.start(at: 100)
        XCTAssertEqual(clock.mediaTime(at: 101), 1)
        clock.start(at: 200)
        XCTAssertEqual(clock.mediaTime(at: 101), 1, "only one frame is the first")
    }

    func testPressingTwiceMarksOneMoment() {
        let times = marked {
            $0.markStart(hostTime: 100)
            for host in [101, 101.1, 101.2, 103] { $0.mark(hostTime: host) }
        }
        XCTAssertEqual(times, [1, 3])
    }

    // MARK: - The file

    func testATakeWithoutMarksLeavesNoFile() {
        let nothing: [(RecordingMarkerRecorder) -> Void] = [
            { $0.markStart(hostTime: 100); $0.pause(hostTime: 101); $0.resume(pausedDuration: 1) },
            { $0.mark(hostTime: 99); $0.markStart(hostTime: 100) },
        ]
        for take in nothing {
            XCTAssertNil(marked(take))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("markers.json").path))
        }
    }

    /// A crash or a power loss must not cost the marks made so far.
    func testEveryMarkIsOnDiskWhileTheTakeGoesOn() async throws {
        let recorder = RecordingMarkerRecorder(url: RecordingMarkers.url(forMovie: movie))
        recorder.markStart(hostTime: 100)
        for count in 1...3 {
            recorder.mark(hostTime: 100 + Double(count))
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while RecordingMarkers.load(forMovie: movie)?.markers.count != count {
                guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("mark \(count) is not on disk") }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
    }

    func testAMarkThatCouldNotBeWrittenIsNotLost() throws {
        let recorder = RecordingMarkerRecorder(url: RecordingMarkers.url(forMovie: movie))
        recorder.markStart(hostTime: 100)
        try FileManager.default.removeItem(at: directory)
        recorder.mark(hostTime: 101)
        recorder.finish()
        XCTAssertNil(RecordingMarkers.load(forMovie: movie))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        recorder.finish()
        XCTAssertEqual(RecordingMarkers.load(forMovie: movie)?.markers, [.init(time: 1)])
    }

    /// The editor also opens what a later version wrote, or a disk damaged.
    func testABadEntryCostsOnlyItself() throws {
        let file = RecordingMarkers.url(forMovie: movie)
        XCTAssertEqual(file.path, directory.appendingPathComponent("markers.json").path, "in the take's folder")
        XCTAssertNil(RecordingMarkers.load(forMovie: movie), "no file")

        try Data("""
            {"version": 7, "later": {"x": 1}, "markers": [
             {"time": 12.5, "label": "added later"}, {"time": "soon"}, {}, null, 3, [1], {"time": -1}, {"time": 0}, {"time": 4}]}
            """.utf8).write(to: file)
        let loaded = try XCTUnwrap(RecordingMarkers.load(forMovie: movie))
        XCTAssertEqual(loaded.markers.map(\.time), [0, 4, 12.5])
        XCTAssertEqual(loaded.version, 7)

        try Data("{}".utf8).write(to: file)
        XCTAssertEqual(RecordingMarkers.load(forMovie: movie), RecordingMarkers())
        for unreadable in ["", "{\"markers\": [{\"time\": 1}", "[1]"] {
            try Data(unreadable.utf8).write(to: file)
            XCTAssertNil(RecordingMarkers.load(forMovie: movie), unreadable)
        }
        XCTAssertEqual(RecordingMarkers(markers: [.nan, 3, .infinity, -0.1, 2].map { .init(time: $0) }).markers.map(\.time), [2, 3])
    }
}
