import Foundation
import XCTest

/// A take keeps the display awake while it records, so it never freezes on a
/// dimmed or locked screen, but lets it sleep while paused.
final class RecordingPowerActivityTests: XCTestCase {
    func testRecordingKeepsTheDisplayAndTheMacAwake() {
        let options = RecordingPowerActivity.recordingOptions
        XCTAssertTrue(options.contains(.idleDisplaySleepDisabled))
        XCTAssertTrue(options.contains(.idleSystemSleepDisabled))
        XCTAssertTrue(options.contains(.userInitiated))
    }

    func testPausedTakesOnlyHoldOffSystemSleep() {
        let options = RecordingPowerActivity.pausedOptions
        XCTAssertFalse(options.contains(.idleDisplaySleepDisabled), "a paused take must let the screen lock")
        XCTAssertTrue(options.contains(.idleSystemSleepDisabled))
    }

    func testTheActivityFollowsTheTake() {
        let power = RecordingPowerActivity()
        power.setPaused(true)
        XCTAssertNil(power.options, "nothing is held before the take starts")
        power.begin()
        XCTAssertEqual(power.options, RecordingPowerActivity.recordingOptions)
        power.setPaused(true)
        XCTAssertEqual(power.options, RecordingPowerActivity.pausedOptions)
        power.setPaused(true)
        XCTAssertEqual(power.options, RecordingPowerActivity.pausedOptions)
        power.setPaused(false)
        XCTAssertEqual(power.options, RecordingPowerActivity.recordingOptions)
        power.end()
        XCTAssertNil(power.options)
        power.end()
        power.setPaused(false)
        XCTAssertNil(power.options, "a finished take holds nothing")
    }
}
