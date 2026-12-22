import XCTest

/// Which second of a voice-over belongs to which second of the edit.
final class VoiceoverTimingTests: XCTestCase {
    /// The preview reaches 12.5 s, where the voice-over starts, at host time
    /// 1000.4; the file starts at 1000.
    private func timing(offsets: [Double] = [-987.9]) -> VoiceoverTiming {
        var timing = VoiceoverTiming(start: 12.5)
        timing.fileStart = 1_000
        for (index, offset) in offsets.enumerated() {
            let host = 1_000.45 + Double(index) / 30
            timing.note(preview: host + offset, atHost: host)
        }
        return timing
    }

    func testTheHeadIsWhatWasHeardBeforeThePreviewRan() throws {
        XCTAssertEqual(try XCTUnwrap(timing().head), 0.4, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(timing().hostStart), 1_000.4, accuracy: 1e-6)
    }

    func testAPlayerThatIsStillSettlingDoesNotCount() throws {
        // The first readings are 80 ms off, one later one is far off.
        let offsets = [-987.98, -987.98, -987.95] + [Double](repeating: -987.9, count: 20) + [-900] + [Double](repeating: -987.9, count: 5)
        XCTAssertEqual(try XCTUnwrap(timing(offsets: offsets).head), 0.4, accuracy: 1e-6)
    }

    func testWithoutAReadingThereIsNoPlace() {
        XCTAssertNil(timing(offsets: []).head)
        XCTAssertEqual(timing(offsets: []).length(fileLength: 5, stop: nil, end: 40), 0)
        var broken = VoiceoverTiming(start: 1)
        broken.note(preview: .nan, atHost: 3)
        broken.note(preview: 3, atHost: .infinity)
        XCTAssertNil(broken.hostStart)
    }

    func testItsLength() {
        let timing = timing()
        // Until the file ends, less what was heard before the start.
        XCTAssertEqual(timing.length(fileLength: 6, stop: nil, end: 40), 5.6, accuracy: 1e-6)
        // Until the edit does.
        XCTAssertEqual(timing.length(fileLength: 6, stop: nil, end: 14.5), 2, accuracy: 1e-6)
        // Until the key that stopped it, without the sound of it.
        XCTAssertEqual(timing.length(fileLength: 6, stop: 1_003.4, end: 40), 3 - VoiceoverTiming.stopNoise, accuracy: 1e-6)
        XCTAssertEqual(timing.length(fileLength: 6, stop: 1_000.41, end: 40), 0)
    }

    func testAMicrophoneThatWasLateLeavesNoHead() {
        var timing = timing()
        timing.fileStart = 1_000.9
        XCTAssertEqual(timing.head, 0)
    }
}
