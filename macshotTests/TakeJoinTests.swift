import AVFoundation
import XCTest

/// Joining real files: after it, frame N of the second take is at the first
/// one's length plus N's time, and so is all that belongs to that moment.
@MainActor
final class TakeJoinTests: XCTestCase {
    private var directory: URL!
    private var library: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        library = directory.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func join(_ takes: [URL], name: String = "Joined") async throws -> (folder: URL, movie: AVURLAsset) {
        let folder = try await TakeJoiner.join(takes, filename: name, root: library)
        let movie = try XCTUnwrap(RecordingSessionStore.manifest(in: folder)?.mediaURL(in: folder))
        return (folder, AVURLAsset(url: movie))
    }

    private func time(_ frame: Int, _ fps: Int) -> CMTime { CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)) }

    private final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        nonisolated(unsafe) private var log: [Double] = []
        nonisolated init() {}
        nonisolated func add(_ value: Double) { lock.withLock { log.append(value) } }
        var values: [Double] { lock.withLock { log } }
    }

    // MARK: The movie

    func testTakesOfOneFormatAreCopiedFrameByFrame() async throws {
        let first = TakeFixture(frames: 50, microphoneBlips: [7, 49], systemBlips: [22])
        let second = TakeFixture(frames: 40, tint: 200, microphoneBlips: [0, 31], systemBlips: [1])
        let takes = [try await first.write(into: library), try await second.write(into: library)]
        let before = try takes.map(TakeFixture.contents(of:))
        let (folder, movie) = try await join(takes)

        XCTAssertEqual(try takes.map(TakeFixture.contents(of:)), before, "the takes stay as they were")
        let sources = takes.map { AVURLAsset(url: $0.appendingPathComponent("Take.mp4")) }
        let compressed = try sources.flatMap { try TakeFixture.compressedFrames(of: $0) }
        let copied = try TakeFixture.compressedFrames(of: movie)
        XCTAssertEqual(copied.count, 90)
        XCTAssertEqual(copied.map(\.data), compressed.map(\.data), "not one frame was encoded again")
        XCTAssertEqual(copied.map(\.time), (0..<90).map { time($0, 30) })

        let pictures = try TakeFixture.pictures(of: movie)
        XCTAssertEqual(pictures.map(\.time), (0..<90).map { time($0, 30) })
        XCTAssertEqual(pictures.map { $0.number() }, Array(0..<50) + Array(0..<40))
        XCTAssertEqual(movie.tracks(withMediaType: .video).first?.timeRange, CMTimeRange(start: .zero, duration: time(90, 30)))

        let sounds = movie.tracks(withMediaType: .audio)
        XCTAssertEqual(try sounds.map(AudioTones.channels(of:)), [1, 2], "the microphone first, as in a recording")
        let cut = 50.0 / 30
        for (track, expected) in zip(sounds, [[7.0 / 30, 49.0 / 30, cut + 31.0 / 30], [22.0 / 30, cut + 1.0 / 30]]) {
            // The tone at the end of the first take runs into the one at the start of the second.
            let heard = try TakeFixture.blips(in: movie, track: track)
            XCTAssertEqual(heard.count, expected.count, "\(heard)")
            for (a, b) in zip(heard, expected) { XCTAssertEqual(a, b, accuracy: 0.002) }
        }
        XCTAssertEqual(VideoFrameCadence.declaredDuration(in: movie.metadata), time(1, 30))

        let manifest = try XCTUnwrap(RecordingSessionStore.manifest(in: folder))
        XCTAssertEqual(manifest.status, RecordingSessionStore.Status.complete)
        XCTAssertEqual(manifest.filename, "Joined.mp4")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["Joined.mp4", RecordingSessionStore.manifestFilename].sorted())
    }

    /// Lengths that don't come out even at any common rate add up exactly.
    func testManyTakesDoNotDrift() async throws {
        let lengths = [(31, 30), (17, 24), (7, 30), (45, 60), (1, 30), (23, 30)]
        var takes: [URL] = []
        for (index, length) in lengths.enumerated() {
            takes.append(try await TakeFixture(frames: length.0, fps: length.1, tint: UInt8(40 + index * 30), systemAudio: false,
                                               microphoneBlips: [0]).write(into: library))
        }
        let steps = ProgressLog()
        let folder = try await TakeJoiner.join(takes, filename: "Joined", root: library) { steps.add($0) }
        let movie = AVURLAsset(url: folder.appendingPathComponent("Joined.mp4"))
        XCTAssertEqual(steps.values, steps.values.sorted(), "the bar never goes back")
        XCTAssertEqual(steps.values.last, 1)
        let pictures = try TakeFixture.pictures(of: movie)
        var expected: [(CMTime, Int)] = [], starts: [Double] = [], start = CMTime.zero
        for (frames, fps) in lengths {
            starts.append(start.seconds)
            expected += (0..<frames).map { (start + time($0, fps), $0) }
            start = start + time(frames, fps)
        }
        XCTAssertEqual(pictures.map(\.time), expected.map(\.0))
        XCTAssertEqual(pictures.map { $0.number() }, expected.map(\.1))
        XCTAssertEqual(movie.tracks(withMediaType: .video).first?.timeRange.duration, start)
        let heard = try TakeFixture.blips(in: movie, track: try XCTUnwrap(movie.tracks(withMediaType: .audio).first))
        // The take of a single frame is one tone, right up to the next one's.
        let apart = starts.enumerated().filter { $0.offset != 5 }.map(\.element)
        XCTAssertEqual(heard.count, apart.count, "\(heard)")
        for (a, b) in zip(heard, apart) { XCTAssertEqual(a, b, accuracy: 0.002) }
        XCTAssertEqual(VideoFrameCadence.declaredDuration(in: movie.metadata), time(1, 60), "the finest of them")
    }

    func testTakesOfAnotherSizeRateAndCodecAreFittedInTheFirst() async throws {
        let first = TakeFixture(frames: 30, tint: 200, microphoneBlips: [3], systemBlips: [])
        // A square one at 60 frames per second, smaller, and a large one in the other codec.
        let second = TakeFixture(frames: 40, fps: 60, size: CGSize(width: 128, height: 128), tint: 120, microphoneBlips: [30], systemBlips: [])
        let third = TakeFixture(frames: 20, size: CGSize(width: 640, height: 320), codec: .hevc, tint: 60)
        let takes = [try await first.write(into: library), try await second.write(into: library), try await third.write(into: library)]
        let (_, movie) = try await join(takes)
        let track = try XCTUnwrap(movie.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.naturalSize, first.size)
        XCTAssertEqual((track.formatDescriptions as? [CMFormatDescription])?.map { CMFormatDescriptionGetMediaSubType($0) }, [kCMVideoCodecType_H264])
        let expected = (0..<30).map { (time($0, 30), $0) } + (0..<40).map { (time(60 + $0, 60), $0) } + (0..<20).map { (time(50 + $0, 30), $0) }
        let pictures = try TakeFixture.pictures(of: movie)
        XCTAssertEqual(pictures.map(\.time), expected.map(\.0))
        XCTAssertEqual(track.timeRange.duration, time(70, 30))

        let boxes = [CGRect(x: 0, y: 0, width: 320, height: 192), CGRect(x: 64, y: 0, width: 192, height: 192), CGRect(x: 0, y: 16, width: 320, height: 160)]
        for (index, (picture, wanted)) in zip(pictures, expected).enumerated() {
            let take = index < 30 ? 0 : index < 70 ? 1 : 2
            XCTAssertEqual(picture.number(in: boxes[take]), wanted.1, "frame \(index)")
            let tint = picture.color(boxes[take].minX + 6, boxes[take].minY + 6)
            XCTAssertEqual(tint[0], [200, 120, 60][take], accuracy: 12, "frame \(index): \(tint)")
            XCTAssertEqual(tint[1], 20, accuracy: 12, "frame \(index): \(tint)")
        }
        XCTAssertTrue(pictures[50].color(20, 96).allSatisfy { $0 < 24 }, "black beside a narrower take")
        XCTAssertTrue(pictures[80].color(160, 4).allSatisfy { $0 < 24 }, "and above a flatter one")
        let heard = try TakeFixture.blips(in: movie, track: try XCTUnwrap(movie.tracks(withMediaType: .audio).first))
        XCTAssertEqual(heard.count, 2)
        for (a, b) in zip(heard, [3.0 / 30, 1.5]) { XCTAssertEqual(a, b, accuracy: 0.002) }
        XCTAssertEqual(VideoFrameCadence.declaredDuration(in: movie.metadata), time(1, 60))
    }

    /// Two HEVC takes are copied like H.264 ones, and an HEVC take first keeps
    /// the joined one HEVC.
    func testHEVCTakesStayHEVC() async throws {
        let size = CGSize(width: 640, height: 320)
        let one = TakeFixture(frames: 20, size: size, codec: .hevc), two = TakeFixture(frames: 15, size: size, codec: .hevc, tint: 180)
        let takes = [try await one.write(into: library), try await two.write(into: library)]
        let copied = try await join(takes).movie
        let sources = takes.map { AVURLAsset(url: $0.appendingPathComponent("Take.mp4")) }
        XCTAssertEqual(try TakeFixture.compressedFrames(of: copied).map(\.data),
                       try sources.flatMap { try TakeFixture.compressedFrames(of: $0) }.map(\.data))

        let other = try await TakeFixture(frames: 10).write(into: library)
        let mixed = try await join([takes[0], other]).movie
        let formats = mixed.tracks(withMediaType: .video).first?.formatDescriptions as? [CMFormatDescription]
        XCTAssertEqual(formats?.map { CMFormatDescriptionGetMediaSubType($0) }, [kCMVideoCodecType_HEVC])
        let area = CGRect(x: 53, y: 0, width: 533, height: 320)
        XCTAssertEqual(try TakeFixture.pictures(of: mixed).enumerated().map { $0.element.number(in: $0.offset < 20 ? nil : area) },
                       Array(0..<20) + Array(0..<10))
    }

    // MARK: Sound

    /// A take without a sound leaves silence, and the microphone never ends up
    /// in the system audio's track.
    func testEachSoundStaysInItsOwnTrack() async throws {
        let takes = [
            TakeFixture(frames: 30, microphone: false, systemAudio: false),
            TakeFixture(frames: 30, systemAudio: false, microphoneBlips: [10]),
            TakeFixture(frames: 30, microphone: false, systemBlips: [15]),
            TakeFixture(frames: 30, microphoneBlips: [20], systemBlips: [5]),
        ]
        var folders: [URL] = []
        for take in takes { folders.append(try await take.write(into: library)) }
        let (_, movie) = try await join(folders)
        let sounds = movie.tracks(withMediaType: .audio)
        XCTAssertEqual(try sounds.map(AudioTones.channels(of:)), [1, 2])
        XCTAssertEqual(sounds.map(\.isEnabled), [true, true], "Studio plays both")
        for (track, expected) in zip(sounds, [[1 + 10.0 / 30, 3 + 20.0 / 30], [2 + 15.0 / 30, 3 + 5.0 / 30]]) {
            let heard = try TakeFixture.blips(in: movie, track: track)
            XCTAssertEqual(heard.count, expected.count, "\(heard)")
            for (a, b) in zip(heard, expected) { XCTAssertEqual(a, b, accuracy: 0.002) }
            XCTAssertEqual(track.timeRange.start, .zero)
        }

        let silent = try await join([folders[0], folders[0]]).movie
        XCTAssertTrue(silent.tracks(withMediaType: .audio).isEmpty)
        let microphoneOnly = try await join([folders[0], folders[1]]).movie
        XCTAssertEqual(try microphoneOnly.tracks(withMediaType: .audio).map(AudioTones.channels(of:)), [1])
        let systemOnly = try await join([folders[2], folders[0]]).movie
        XCTAssertEqual(try systemOnly.tracks(withMediaType: .audio).map(AudioTones.channels(of:)), [2])
    }

    func testTheRecordersTrackOrderSaysWhichSoundIsTheMicrophone() {
        func roles(_ channels: [Int]) -> [Int?] { let r = TakeJoinClip.soundRoles(channels: channels); return [r.microphone] + r.system }
        XCTAssertEqual(roles([]), [nil])
        XCTAssertEqual(roles([1]), [0])
        XCTAssertEqual(roles([2]), [nil, 0])
        XCTAssertEqual(roles([1, 2]), [0, 1])
        XCTAssertEqual(roles([2, 2]), [0, 1], "a stereo microphone track is still the first")
    }

    // MARK: Webcam

    private func webcam(_ folder: URL) -> AVURLAsset { AVURLAsset(url: folder.appendingPathComponent(VideoCameraRecorder.filename)) }

    /// Frames with a number, on the clock of the movie: which one is shown when.
    private func shown(_ asset: AVURLAsset) throws -> [(CMTimeRange, Int)] {
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        let filled = track.segments.filter { !$0.isEmpty }.map(\.timeMapping.target)
        let pictures = try TakeFixture.pictures(of: asset).filter { picture in filled.contains { $0.containsTime(picture.time) } }
        return pictures.enumerated().map { index, picture in
            let stretch = filled.first { $0.containsTime(picture.time) }!
            let next = index + 1 < pictures.count ? pictures[index + 1].time : stretch.end
            return (CMTimeRange(start: picture.time, end: min(next, stretch.end)), picture.number())
        }
    }

    func testTheWebcamsMoveWithTheirTakes() async throws {
        // The first camera stops two frames early, the last one starts three
        // frames late; the take between them has none.
        let takes = [TakeFixture(frames: 30, webcam: .init(early: 2)), TakeFixture(frames: 20),
                     TakeFixture(frames: 30, webcam: .init(late: 3))]
        var folders: [URL] = []
        for take in takes { folders.append(try await take.write(into: library)) }
        let camera = webcam(try await join(folders).folder)
        let track = try XCTUnwrap(camera.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.segments.map(\.isEmpty), [false, true, false], "nothing to show while no camera was running")
        XCTAssertEqual(track.segments.map(\.timeMapping.target), [
            CMTimeRange(start: .zero, end: time(30, 30)), CMTimeRange(start: time(30, 30), end: time(50, 30)),
            CMTimeRange(start: time(50, 30), end: time(80, 30))])
        let frames = try shown(camera)
        XCTAssertEqual(frames.map(\.1), Array(0..<28) + Array(3..<30))
        // Held up to the cut, so the webcam doesn't blink there.
        XCTAssertEqual(frames[27].0, CMTimeRange(start: time(27, 30), end: time(30, 30)))
        XCTAssertEqual(frames[28].0, CMTimeRange(start: time(50, 30), end: time(54, 30)))
        XCTAssertEqual(frames[29].0, CMTimeRange(start: time(54, 30), end: time(55, 30)))
        // Copied, not encoded again.
        let sources = try [folders[0], folders[2]].flatMap { try TakeFixture.compressedFrames(of: webcam($0)) }
        XCTAssertEqual(try TakeFixture.compressedFrames(of: camera).map(\.data), sources.map(\.data))
    }

    /// Two cameras: the second is drawn into the first one's size, and the
    /// breaks stay breaks.
    func testAnotherCameraIsDrawnInTheSizeOfTheFirst() async throws {
        let takes = [TakeFixture(frames: 20), TakeFixture(frames: 30, webcam: .init(late: 12, tint: 200)), TakeFixture(frames: 20),
                     TakeFixture(frames: 30, webcam: .init(size: CGSize(width: 320, height: 180), early: 1, tint: 60))]
        var folders: [URL] = []
        for take in takes { folders.append(try await take.write(into: library)) }
        let camera = webcam(try await join(folders).folder)
        let track = try XCTUnwrap(camera.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.naturalSize, CGSize(width: 160, height: 120))
        XCTAssertEqual(track.segments.map(\.isEmpty), [true, false, true, false])
        XCTAssertEqual(track.segments.map(\.timeMapping.target), [
            CMTimeRange(start: .zero, end: time(32, 30)), CMTimeRange(start: time(32, 30), end: time(50, 30)),
            CMTimeRange(start: time(50, 30), end: time(70, 30)), CMTimeRange(start: time(70, 30), end: time(100, 30))])
        let pictures = try TakeFixture.pictures(of: camera)
        let first = pictures.filter { $0.time >= time(32, 30) && $0.time < time(50, 30) }, second = pictures.filter { $0.time >= time(70, 30) }
        XCTAssertEqual(first.map(\.time), (32..<50).map { time($0, 30) })
        XCTAssertEqual(first.map { $0.number() }, Array(12..<30), "a camera that came much later is not held back to the cut")
        XCTAssertEqual(second.map(\.time), (70..<99).map { time($0, 30) })
        // 320x180 with equal heights: 213 wide, cut off at both sides.
        let area = CGRect(x: -27, y: 0, width: 213, height: 120)
        XCTAssertEqual(second.map { $0.number(in: area) }, Array(0..<29))
        for (picture, take) in [(first[5], 1), (second[5], 3)] {
            let own = try TakeFixture.pictures(of: webcam(folders[take]))[5].color(3, 3)
            for (a, b) in zip(picture.color(3, 3), own) { XCTAssertEqual(a, b, accuracy: 8, "the colors of take \(take)") }
        }
    }

    func testTheMiddleOfAnotherCamerasPictureStaysAsItWas() {
        let canvas = CGSize(width: 1280, height: 720)
        XCTAssertEqual(TakeJoinCamera.box(for: canvas, in: canvas), CGRect(origin: .zero, size: canvas))
        XCTAssertEqual(TakeJoinCamera.box(for: CGSize(width: 640, height: 480), in: canvas), CGRect(x: 160, y: 0, width: 960, height: 720))
        XCTAssertEqual(TakeJoinCamera.box(for: CGSize(width: 720, height: 1280), in: canvas), CGRect(x: 280, y: -280, width: 720, height: 1280))
        XCTAssertEqual(TakeJoinCamera.box(for: CGSize(width: 1920, height: 1080), in: CGSize(width: 480, height: 640)), CGRect(x: -187, y: 80, width: 853, height: 480))
    }

    /// A joined take is an ordinary one, so it can be joined again. Its webcam
    /// file has a break in the middle, and its pointer data parts of its own.
    func testAJoinedTakeIsJoinedLikeAnyOther() async throws {
        func take(_ name: String, frames: Int, hidden: Bool?, webcam: TakeFixture.Webcam?, markers: [Double]) -> TakeFixture {
            var take = TakeFixture(name: name, frames: frames, webcam: webcam, markers: markers)
            if let hidden { take.pointer = (take.header(hidden: hidden), [.start(time: 0), .move(time: 0.1, x: 0.25, y: 0.5)]) }
            return take
        }
        let takes = [take("A", frames: 30, hidden: true, webcam: .init(placement: [(0, 0.2, 0.2, 0.3)]), markers: [0.5]),
                     take("B", frames: 20, hidden: nil, webcam: nil, markers: []),
                     take("C", frames: 30, hidden: false, webcam: .init(placement: [(0, 0.8, 0.8, 0.3)], tint: 200), markers: [0.2])]
        var folders: [URL] = []
        for take in takes { folders.append(try await take.write(into: library)) }
        let inner = try await join(folders, name: "Inner").folder
        // Another camera comes first, so the joined one is drawn into its size.
        let first = try await take("D", frames: 20, hidden: true, webcam: .init(size: CGSize(width: 320, height: 180)), markers: []).write(into: library)
        let (folder, movie) = try await join([first, inner], name: "Outer")

        let numbers = Array(0..<20) + Array(0..<30) + Array(0..<20) + Array(0..<30)
        let pictures = try TakeFixture.pictures(of: movie)
        XCTAssertEqual(pictures.map { $0.number() }, numbers)
        XCTAssertEqual(pictures.map(\.time), (0..<100).map { time($0, 30) })

        let camera = webcam(folder), track = try XCTUnwrap(camera.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.naturalSize, CGSize(width: 320, height: 180))
        XCTAssertEqual(track.segments.filter(\.isEmpty).map(\.timeMapping.target), [CMTimeRange(start: time(50, 30), end: time(70, 30))])
        let webcams = try TakeFixture.pictures(of: camera).filter { $0.time < time(50, 30) || $0.time >= time(70, 30) }
        XCTAssertEqual(webcams.map(\.time), (Array(0..<50) + Array(70..<100)).map { time($0, 30) })
        // 160x120 with equal heights: 240 wide, in the middle.
        let area = CGRect(x: 40, y: 0, width: 240, height: 180)
        XCTAssertEqual(webcams.map { $0.time < time(20, 30) ? $0.number() : $0.number(in: area) }, Array(0..<20) + Array(0..<30) + Array(0..<30))

        let recording = try XCTUnwrap(CursorRecording.load(url: folder.appendingPathComponent(CursorTelemetry.filename)))
        XCTAssertEqual(recording.stretches.map(\.cursorHiddenInVideo), [true, true, false, false])
        for (stretch, start) in zip(recording.stretches, [0, 20.0 / 30, 50.0 / 30, 70.0 / 30]) { XCTAssertEqual(stretch.start, start, accuracy: 0.0001) }
        XCTAssertEqual(recording.stretches.map(recording.hasPointer(in:)), [true, true, false, true])
        let markers = try XCTUnwrap(RecordingMarkers.load(forMovie: movie.url)).markers.map(\.time)
        XCTAssertEqual(markers.count, 2)
        for (marker, expected) in zip(markers, [20.0 / 30 + 0.5, 70.0 / 30 + 0.2]) { XCTAssertEqual(marker, expected, accuracy: 0.0001) }
        let placement = try XCTUnwrap(CameraPlacementTrack.load(url: folder.appendingPathComponent(CameraPlacementTrack.filename)))
        XCTAssertEqual(try XCTUnwrap(placement.sample(at: 20.0 / 30 + 0.5)).centerX, 0.2, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(placement.sample(at: 70.0 / 30 + 0.5)).centerX, 0.8, accuracy: 0.001)
    }

    // MARK: What goes wrong

    /// The scratch folder is shared by every test process that runs, so what
    /// belongs to this test has a name of its own.
    private let doomed = "Doomed \(UUID().uuidString)"

    /// Nothing in the library but the takes, and nothing left in the scratch folder.
    private func assertNothingWasLeft(_ takes: [URL], _ before: [[String: String]], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.path).sorted(), takes.map(\.lastPathComponent).sorted(), file: file, line: line)
        XCTAssertEqual(try takes.map(TakeFixture.contents(of:)), before, file: file, line: line)
        let scratch = TmpScratchDirectory.url, movie = doomed + ".mp4"
        let left = try FileManager.default.subpathsOfDirectory(atPath: scratch.path).filter { path in
            path.hasSuffix(movie) || path.hasSuffix(RecordingSessionStore.manifestFilename)
                && RecordingSessionStore.manifest(in: scratch.appendingPathComponent(path).deletingLastPathComponent())?.filename == movie
        }
        XCTAssertEqual(left, [], file: file, line: line)
    }

    func testCancelLeavesNothing() async throws {
        let takes = [try await TakeFixture(frames: 60, webcam: .init()).write(into: library),
                     try await TakeFixture(frames: 60, size: CGSize(width: 160, height: 160), webcam: .init()).write(into: library)]
        let before = try takes.map(TakeFixture.contents(of:))
        for moment in [0.0, 0.3, 0.85, 0.99] {
            let cancellation = MediaExportCancellation()
            let task = Task {
                try await TakeJoiner.join(takes, filename: doomed, root: library, cancellation: cancellation) { progress in
                    if progress >= moment { cancellation.cancel() }
                }
            }
            do {
                _ = try await task.value
                XCTFail("cancelled at \(moment)")
            } catch { XCTAssertTrue(error is CancellationError, "\(moment): \(error)") }
            try assertNothingWasLeft(takes, before)
        }
    }

    func testCancellingTheTaskStopsTheWriter() async throws {
        let takes = [try await TakeFixture(frames: 60).write(into: library), try await TakeFixture(frames: 60, fps: 60).write(into: library)]
        let before = try takes.map(TakeFixture.contents(of:))
        let task = Task { try await TakeJoiner.join(takes, filename: doomed, root: library) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("cancelled")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        try assertNothingWasLeft(takes, before)
    }

    func testAnUnreadableTakeStopsTheJoinAndIsNamed() async throws {
        let good = try await TakeFixture(frames: 10).write(into: library)
        let store = try RecordingSessionStore(filename: "Take", root: library)
        try Data("not a movie".utf8).write(to: store.mediaURL)
        store.close(status: RecordingSessionStore.Status.complete, error: nil)
        let takes = [good, store.directoryURL], before = try takes.map(TakeFixture.contents(of:))
        do {
            _ = try await TakeJoiner.join(takes, filename: doomed, root: library)
            XCTFail("one of them is no movie")
        } catch { XCTAssertEqual(error as? TakeJoiner.JoinError, .unreadable(store.directoryURL)) }
        try assertNothingWasLeft(takes, before)
    }

    /// The file with the pointer data has room for some hundred takes. That is
    /// said at once, not after minutes of writing.
    func testTooManyTakesAreRefusedBeforeAnythingIsWritten() async throws {
        // A joined take of 450 brings all of its parts along.
        var take = TakeFixture(frames: 30)
        var header = take.header()
        header.parts = (0..<450).map { .init(start: Double($0) / 500, cursorHiddenInVideo: true, overlaysInTelemetry: true) }
        take.pointer = (header, [.start(time: 0), .move(time: 0, x: 0.5, y: 0.5)])
        let takes = [try await take.write(into: library), try await take.write(into: library)]
        let before = try takes.map(TakeFixture.contents(of:))
        do {
            _ = try await TakeJoiner.join(takes, filename: doomed, root: library) { _ in XCTFail("it went on to the movie") }
            XCTFail("more than the file has room for")
        } catch { XCTAssertEqual(error as? TakeJoiner.JoinError, .tooManyTakes) }
        try assertNothingWasLeft(takes, before)
    }

    func testAFullDiskIsNoticedBeforeAnythingIsWritten() async throws {
        let takes = [try await TakeFixture(frames: 10).write(into: library), try await TakeFixture(frames: 10).write(into: library)]
        let before = try takes.map(TakeFixture.contents(of:))
        do {
            _ = try await TakeJoiner.join(takes, filename: doomed, root: library, freeBytes: { _ in 1_000_000 })
            XCTFail("a megabyte is not enough")
        } catch {
            guard case .noSpace(let needed)? = error as? TakeJoiner.JoinError else { return XCTFail("\(error)") }
            XCTAssertGreaterThan(needed, TakeJoiner.reserve)
        }
        try assertNothingWasLeft(takes, before)
        XCTAssertGreaterThan(try XCTUnwrap(TakeJoiner.freeBytes(at: library)), 0)
        // Copied: what is there. Drawn: at most what the encoder is asked for. Both are written twice.
        XCTAssertEqual(TakeJoiner.bytesNeeded(movies: [300, 200], cameras: [50], encodedAt: nil, duration: 10), 1100 + TakeJoiner.reserve)
        XCTAssertEqual(TakeJoiner.bytesNeeded(movies: [300, 200], cameras: [50], encodedAt: 7_616_000, duration: 10), 3100 + TakeJoiner.reserve)
        XCTAssertEqual(TakeJoiner.bytesNeeded(movies: [30_000_000], cameras: [50], encodedAt: 7_616_000, duration: 10), 20_000_100 + TakeJoiner.reserve)
    }

    func testALibraryThatCannotBeWrittenLeavesNothingBehind() async throws {
        let takes = [try await TakeFixture(frames: 10).write(into: library), try await TakeFixture(frames: 10).write(into: library)]
        let before = try takes.map(TakeFixture.contents(of:))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: library.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.path) }
        do {
            _ = try await TakeJoiner.join(takes, filename: doomed, root: library)
            XCTFail("nothing can be put there")
        } catch { XCTAssertEqual((error as? POSIXError)?.code, .EACCES) }
        try assertNothingWasLeft(takes, before)
    }
}
