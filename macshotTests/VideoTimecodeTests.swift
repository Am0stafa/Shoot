import XCTest

final class VideoTimecodeTests: XCTestCase {

    func testTimesAreReadAsPeopleTypeThem() {
        let expected: [String: Double] = [
            "7": 7, "83.5": 83.5, "0:07": 7, "1:23.5": 83.5, " 1:02:03 ": 3723, "1:02:03.25": 3723.25, "90:00": 5400,
            "12,5": 12.5, ".5": 0.5, "5.": 5, "٠:٠٧٫٥": 7.5,
        ]
        for (text, seconds) in expected {
            XCTAssertEqual(try XCTUnwrap(VideoTimecode.seconds(from: text), text), seconds, accuracy: 0.000_001, text)
        }
    }

    func testAnythingElseIsNoTime() {
        for text in ["", " ", ":", "1:", ":5", "1::2", "1:2:3:4", "1.5:20", "1:75", "1:60", "-3", "+3", "1e3", "nan", "inf", "0x10", "1.2.3", ".", "ten", "1:2a"] {
            XCTAssertNil(VideoTimecode.seconds(from: text), text)
        }
    }

    func testWhatTheEditorShowsCanBeTypedBackIn() {
        for seconds in [0, 0.03, 9.99, 59.99, 60, 754.2, 3599.99, 3600, 5025.07] {
            XCTAssertEqual(VideoTimecode.seconds(from: VideoTransportBar.format(seconds)) ?? -1, seconds, accuracy: 0.005)
        }
    }
}
