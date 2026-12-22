import AVFoundation
import XCTest

/// Clips, pictures and cards between recorded moments, judged by the finished
/// file: which frame of which movie is on screen when, and what is heard.
@MainActor
final class VideoInsertExportTests: XCTestCase {
    private typealias Mark = InsertFixture.Mark
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// A stretch of the finished video, in frames at 30 fps: `count` frames of
    /// `mark`, numbered from `first` in steps of `step`. Written by hand, so
    /// nothing the app computes decides what is right.
    private struct Stretch {
        let mark: Mark, first: Int, step: Int, count: Int
        init(_ mark: Mark, _ first: Int, step: Int = 1, _ count: Int) { self.mark = mark; self.first = first; self.step = step; self.count = count }
    }

    private func check(_ shots: [InsertFixture.Shot], _ timeline: [Stretch], _ name: String, line: UInt = #line) {
        let expected = timeline.flatMap { s in (0..<s.count).map { (s.mark, s.first + $0 * s.step) } }
        var wrong: [String] = []
        for shot in shots {
            let frame = Int((shot.time * 30).rounded())
            guard frame < expected.count else { wrong.append("\(frame): past the end"); continue }
            let (mark, number) = expected[frame]
            // Only a gray card has no number.
            let shown = (shot.mark(), mark == .gray ? 0 : shot.number())
            if shown.0 != mark || shown.1 != (mark == .gray ? 0 : number) {
                wrong.append("\(frame): \(shown.0?.rawValue ?? "\(shot.color(0.04, 0.92))") \(shown.1), not \(mark.rawValue) \(number)")
            }
        }
        XCTAssertEqual(wrong.count, 0, "\(name): " + wrong.prefix(12).joined(separator: "; "), line: line)
    }

    /// Everything at once: a trim, an intro and an outro, a picture where
    /// footage was cut, a clip after a freeze, a card inside a sped-up part.
    func testEveryFrameAndSoundIsWhereTheTimelineSays() async throws {
        let document = try await InsertFixture.document(in: directory)
        defer { document.saveNow(synchronously: true) }
        let intro = try await InsertFixture.clip(.init(mark: .red, tone: 3000), in: document, at: 0.5, for: 1, from: 0.5)
        let clip = try await InsertFixture.clip(.init(mark: .blue, tone: 5000), in: document, at: 2.2, for: 0.6)
        let outro = try await InsertFixture.clip(.init(mark: .yellow, frames: 21, tone: 4000), in: document, at: 3.5)
        XCTAssertEqual(outro.duration, 0.7, accuracy: 0.001)
        XCTAssertTrue(intro.hasAudio)
        let picture = try InsertFixture.still(.magenta, in: document, at: 1.75, for: 0.5, number: 77)
        document.edit([.timing, .segments, .render]) { project in
            project.trimStart = 0.5
            project.trimEnd = 3.5
            project.cuts = [VideoCutSegment(startTime: 1.5, endTime: 2)]
            project.freezes = [VideoFreezeSegment(atTime: 2.2, holdDuration: 0.3)]
            project.speeds = [VideoSpeedSegment(startTime: 2.4, endTime: 3.2, speedFactor: 2)]
            project.inserts = [outro, clip, intro, picture, InsertFixture.card(.gray, at: 1, for: 0.5), InsertFixture.card(.gray, at: 2.8, for: 0.4)]
        }
        let timeline = [
            Stretch(.red, 15, 30),
            Stretch(.recording, 15, 15), Stretch(.gray, 0, step: 0, 15), Stretch(.recording, 30, 15),
            Stretch(.magenta, 77, step: 0, 15),
            Stretch(.recording, 60, 6), Stretch(.recording, 66, step: 0, 9), Stretch(.blue, 0, 18), Stretch(.recording, 66, 6),
            Stretch(.recording, 72, step: 2, 6), Stretch(.gray, 0, step: 0, 12), Stretch(.recording, 84, step: 2, 6),
            Stretch(.recording, 96, 9), Stretch(.yellow, 0, 21),
        ]
        let frames = timeline.reduce(0) { $0 + $1.count }
        XCTAssertEqual(frames, 183)
        XCTAssertEqual(VideoRenderPlanner.outputDuration(project: document.project), Double(frames) / 30, accuracy: 0.001)
        for format in ["high", "medium", "low", "gif"] {
            let url = try await InsertFixture.export(document, format, to: directory)
            let shots = try InsertFixture.shots(url)
            check(shots, timeline, format)
            if format == "gif" { continue }
            XCTAssertEqual(shots.count, frames, format)
            XCTAssertEqual(AVURLAsset(url: url).duration.seconds, Double(frames) / 30, accuracy: 0.03, format)
            // Seconds into the file, clear of both edges of each stretch, and
            // what is heard there: the recording's microphone, or one clip.
            let tones: [Double] = [440, 3000, 5000, 4000]
            for (start, end, heard) in [(0.1, 0.9, 1), (1.05, 1.45, 0), (1.55, 1.95, nil), (2.05, 2.45, 0), (2.55, 2.95, nil), (3.05, 3.15, 0),
                                        (3.25, 3.45, nil), (3.55, 4.05, 2), (4.15, 4.25, 0), (4.55, 4.85, nil), (5.15, 5.35, 0), (5.45, 6.0, 3)] as [(Double, Double, Int?)] {
                let levels = try InsertFixture.tones(tones, in: url, from: start, to: end)
                for (index, level) in levels.enumerated() {
                    let name = "\(format) at \(start) s: \(tones[index]) Hz"
                    if index == heard { XCTAssertEqual(level, 0.3, accuracy: 0.1, name) } else { XCTAssertLessThan(level, 0.02, name) }
                }
            }
        }
    }

    /// What plays is what is saved: the preview's composition also holds the
    /// footage around the trim, but shows the same edit.
    func testThePreviewShowsTheSameFrames() async throws {
        let document = try await InsertFixture.document(in: directory)
        defer { document.saveNow(synchronously: true) }
        let intro = try await InsertFixture.clip(.init(mark: .red, frames: 15), in: document, at: 1)
        let clip = try await InsertFixture.clip(.init(mark: .blue, frames: 15), in: document, at: 2)
        let outro = try await InsertFixture.clip(.init(mark: .yellow, frames: 15), in: document, at: 3)
        document.edit([.timing, .segments, .render]) { project in
            project.trimStart = 1
            project.trimEnd = 3
            project.inserts = [intro, clip, outro]
        }
        let planner = VideoRenderPlanner(document: document)
        let processed = try planner.processed(project: document.project, from: 0, to: document.duration, includeAudio: true)
        let generator = AVAssetImageGenerator(asset: processed.composition)
        generator.videoComposition = try planner.videoComposition(project: document.project, processed: processed, options: .init())
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let timeline = [Stretch(.recording, 0, 30), Stretch(.red, 0, 15), Stretch(.recording, 30, 30), Stretch(.blue, 0, 15),
                        Stretch(.recording, 60, 30), Stretch(.yellow, 0, 15), Stretch(.recording, 90, 30)]
        var shots: [InsertFixture.Shot] = []
        // Around every change, and now and then in between.
        for frame in 0..<timeline.reduce(0, { $0 + $1.count }) where frame % 15 < 2 || frame % 15 == 14 || frame % 7 == 0 {
            let image = try generator.copyCGImage(at: CMTime(value: CMTimeValue(frame), timescale: 30), actualTime: nil)
            shots.append(try InsertFixture.Shot(image, at: Double(frame) / 30))
        }
        check(shots, timeline, "preview")
        let url = try await InsertFixture.export(document, "medium", to: directory)
        check(try InsertFixture.shots(url), Array(timeline.dropFirst().dropLast()), "export")
    }

    /// Subtitles saved beside the video are timed for the finished video.
    func testTheCaptionFileFollowsTheInserts() async throws {
        let document = try await InsertFixture.document(in: directory)
        defer { document.saveNow(synchronously: true) }
        document.edit([.timing, .segments, .render]) { p in
            p.captions = [VideoCaptionSegment(startTime: 0.5, endTime: 1, text: "One"), VideoCaptionSegment(startTime: 1.5, endTime: 2.5, text: "Two")]
            p.inserts = [InsertFixture.card(.gray, at: 0, for: 3), InsertFixture.card(.gray, at: 2, for: 1.25)]
        }
        // The second one is spoken around the card.
        XCTAssertEqual(VideoEditorExporter(document: document).captionsSRT(), """
            1
            00:00:03,500 --> 00:00:04,000
            One

            2
            00:00:04,500 --> 00:00:05,000
            Two

            3
            00:00:06,250 --> 00:00:06,750
            Two

            """)
    }

    // MARK: Sound

    /// "Mute recording" is about the recording: an inserted clip keeps its
    /// sound, by its own volume.
    func testAMutedRecordingLeavesTheClipsTheirSound() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let loud = try await InsertFixture.clip(.init(mark: .blue, frames: 30, tone: 5000), in: document, at: 0.5)
        let quiet = try await InsertFixture.clip(.init(mark: .red, frames: 30, tone: 3000, rate: 44_100), in: document, at: 1)
        quiet.volume = 0.25
        document.edit([.timing, .segments, .render]) { $0.inserts = [loud, quiet]; $0.muted = true }
        for format in ["high", "medium"] {
            let url = try await InsertFixture.export(document, format, to: directory)
            let first = try InsertFixture.tones([440, 5000, 3000], in: url, from: 0.6, to: 1.4)
            let second = try InsertFixture.tones([440, 5000, 3000], in: url, from: 2.1, to: 2.9)
            for (level, expected) in zip(first + second, [0, 0.3, 0, 0, 0, 0.075]) {
                XCTAssertEqual(level, expected, accuracy: expected == 0 ? 0.01 : expected * 0.3, format)
            }
        }
    }

    // MARK: Dissolves

    func testDissolvesBlendWithWhatPlaysAround() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        defer { document.saveNow(synchronously: true) }
        let intro = InsertFixture.card(.yellow, at: 0, for: 1), card = InsertFixture.card(.red, at: 1, for: 1)
        let next = InsertFixture.card(.blue, at: 1, for: 1), outro = InsertFixture.card(.yellow, at: 2, for: 1)
        for insert in [intro, card, next, outro] { insert.transition = 0.4 }
        document.edit([.timing, .segments, .render]) { $0.inserts = [intro, card, next, outro] }
        let url = try await InsertFixture.export(document, "medium", to: directory)
        let shots = try InsertFixture.shots(url)
        XCTAssertEqual(shots.count, 180)
        func color(_ frame: Int) -> [Int] { shots[frame].color(0.04, 0.92) }
        func isBetween(_ frame: Int, _ a: Mark, _ b: Mark) -> Bool {
            zip(color(frame), zip(a.rgb, b.rgb)).allSatisfy { value, pair in
                abs(pair.0 - pair.1) < 40 || (value > min(pair.0, pair.1) + 12 && value < max(pair.0, pair.1) - 12)
            }
        }
        XCTAssertEqual(Mark(color(0)), .yellow, "an intro doesn't fade from a frame that isn't part of the edit")
        XCTAssertTrue(isBetween(24, .yellow, .recording), "\(color(24))")
        XCTAssertEqual(Mark(color(30)), .recording)
        XCTAssertEqual(Mark(color(60)), .recording, "a dissolve starts from the recording")
        XCTAssertTrue(isBetween(66, .recording, .red), "halfway in: \(color(66))")
        XCTAssertEqual(Mark(color(75)), .red)
        XCTAssertEqual(Mark(color(89)), .red, "the next insert takes over, so this one stays")
        XCTAssertTrue(isBetween(96, .red, .blue), "one insert dissolves into the next: \(color(96))")
        XCTAssertEqual(Mark(color(105)), .blue)
        XCTAssertTrue(isBetween(114, .blue, .recording), "halfway out: \(color(114))")
        XCTAssertEqual(Mark(color(120)), .recording)
        XCTAssertTrue(isBetween(156, .recording, .yellow), "\(color(156))")
        XCTAssertEqual(Mark(color(179)), .yellow, "an outro stays to the end")
    }

    /// A clip that dissolves over another one shows that one's last picture
    /// under it, though both are movies and the first has ended.
    func testAClipDissolvesOverTheClipBeforeIt() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let first = try await InsertFixture.clip(.init(mark: .red, frames: 30), in: document, at: 0.5)
        let second = try await InsertFixture.clip(.init(mark: .blue, frames: 30), in: document, at: 0.5)
        second.transition = 0.4
        document.edit([.timing, .segments, .render]) { $0.inserts = [first, second] }
        let shots = try InsertFixture.shots(try await InsertFixture.export(document, "medium", to: directory))
        XCTAssertEqual(shots.count, 90)
        XCTAssertEqual(shots[44].mark(), .red)
        XCTAssertEqual(shots[45].mark(), .red, "a dissolve starts from what was there")
        XCTAssertEqual(shots[45].number(), 29, "held on its last frame")
        XCTAssertNil(shots[51].mark(), "halfway from one to the other")
        XCTAssertGreaterThan(shots[51].color(0.04, 0.92)[0], 60, "no recording and no black in between")
        XCTAssertGreaterThan(shots[51].color(0.04, 0.92)[2], 90)
        XCTAssertEqual(shots[60].mark(), .blue)
        XCTAssertEqual(shots[60].number(), 15, "the second clip runs on meanwhile")
    }

    /// A dissolve longer than half the insert would never show it whole.
    func testATransitionIsAtMostHalfTheInsert() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 30)
        defer { document.saveNow(synchronously: true) }
        let card = InsertFixture.card(.red, at: 0.5, for: 1)
        card.transition = 2
        document.edit([.timing, .segments, .render]) { $0.inserts = [card] }
        let shots = try InsertFixture.shots(try await InsertFixture.export(document, "medium", to: directory))
        XCTAssertEqual(shots.count, 60)
        XCTAssertEqual(shots[30].mark(), .red, "whole in its middle")
    }

    // MARK: Files that can't be shown

    func testAMissingOrDamagedFileLeavesTheHeldFrameAndTheLength() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 60)
        defer { document.saveNow(synchronously: true) }
        let gone = try await InsertFixture.clip(.init(mark: .red, frames: 15, tone: 3000), in: document, at: 0.5)
        let short = try await InsertFixture.clip(.init(mark: .blue, frames: 15, tone: 5000), in: document, at: 1, extension: "mp4")
        let noise = try InsertFixture.still(.magenta, in: document, at: 1.5, for: 0.5)
        document.edit([.timing, .segments, .render]) { $0.inserts = [gone, short, noise] }
        try FileManager.default.removeItem(at: try XCTUnwrap(document.projectMediaURL(gone.fileName)))
        try Data("not a picture".utf8).write(to: try XCTUnwrap(document.projectMediaURL(noise.fileName)))
        // Cut short with its index still there, as an interrupted copy leaves it.
        let url = try XCTUnwrap(document.projectMediaURL(short.fileName))
        try await Self.moveIndexToTheFront(of: url, in: directory)
        let whole = try Data(contentsOf: url)
        try whole.prefix(whole.count * 2 / 3).write(to: url)
        XCTAssertFalse(AVURLAsset(url: url).tracks(withMediaType: .video).isEmpty, "it still opens")

        let library = VideoInsertLibrary(document: document)
        for insert in [gone, short, noise] { XCTAssertFalse(library.isReadable(insert), insert.fileName) }
        let timeline = [Stretch(.recording, 0, 15), Stretch(.recording, 15, step: 0, 15), Stretch(.recording, 15, 15), Stretch(.recording, 30, step: 0, 15),
                        Stretch(.recording, 30, 15), Stretch(.recording, 45, step: 0, 15), Stretch(.recording, 45, 15)]
        for format in ["high", "medium", "gif"] {
            let url = try await InsertFixture.export(document, format, to: directory)
            let shots = try InsertFixture.shots(url)
            check(shots, timeline, format)
            if format != "gif" { XCTAssertEqual(shots.count, 105, format) }
        }
    }

    private static func moveIndexToTheFront(of url: URL, in directory: URL) async throws {
        let session = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: url), presetName: AVAssetExportPresetPassthrough))
        session.outputURL = directory.appendingPathComponent(UUID().uuidString + ".mp4")
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        await session.export()
        XCTAssertEqual(session.status, .completed)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: try XCTUnwrap(session.outputURL), to: url)
    }
}
