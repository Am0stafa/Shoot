import XCTest

@MainActor
final class ScrollCaptureLimitTests: XCTestCase {

    func testTheSettingLimitsTheCaptureUnlessMemoryDoesFirst() {
        let setting = ScrollCaptureLimit(setting: 30_000, breadth: 2400)
        XCTAssertEqual(setting.length, 30_000)
        XCTAssertTrue(setting.isSetting)
        // Unlimited, and more than an image can hold: memory decides.
        for wanted in [0, 5_000_000] {
            let memory = ScrollCaptureLimit(setting: wanted, breadth: 2400)
            XCTAssertFalse(memory.isSetting)
            XCTAssertLessThanOrEqual(memory.length * 2400 * 4, ScrollCaptureLimit.maximumBytes)
            XCTAssertGreaterThan(memory.length, 30_000, "enough for a very long page")
        }
    }

    /// The warning comes early enough to react to, and not on a capture that has barely begun.
    func testTheWarningComesBeforeTheEnd() {
        let limit = ScrollCaptureLimit(setting: 30_000, breadth: 2400)
        XCTAssertFalse(limit.isClose(at: 1600, screen: 1600))
        XCTAssertFalse(limit.isClose(at: 20_000, screen: 1600))
        XCTAssertTrue(limit.isClose(at: 27_000, screen: 1600))
        XCTAssertTrue(limit.isClose(at: 29_999, screen: 1600))
        XCTAssertFalse(limit.isClose(at: 30_000, screen: 1600), "that is the end, not close to it")
        XCTAssertTrue(limit.isReached(at: 30_000))
        let short = ScrollCaptureLimit(setting: 5000, breadth: 2400)
        XCTAssertFalse(short.isClose(at: 1800, screen: 1800))
        XCTAssertTrue(short.isClose(at: 3600, screen: 1800))
    }
}
