import AppKit
import XCTest

/// ⌥ opens the magnifier, and it is also held for drags, chords and accented
/// letters. Only a tap of its own may count.
final class ModifierTapTests: XCTestCase {

    /// The modifiers held after each change, a tenth of a second apart, and
    /// the taps they made.
    private func taps(_ changes: NSEvent.ModifierFlags..., held: NSEvent.ModifierFlags = []) -> [NSEvent.ModifierFlags] {
        var tap = ModifierTap(held: held)
        return changes.enumerated().compactMap { tap.change(to: $1, at: 10 + Double($0) / 10) }
    }

    func testATapCountsWhenTheKeyComesUp() {
        XCTAssertEqual(taps(.option), [], "not on the way down")
        XCTAssertEqual(taps(.option, []), [.option])
        XCTAssertEqual(taps(.option, [], .option, []), [.option, .option])
        XCTAssertEqual(taps(.shift, [], .option, []), [.shift, .option])
    }

    func testAHoldIsNoTap() {
        var tap = ModifierTap()
        XCTAssertNil(tap.change(to: .option, at: 10))
        XCTAssertNil(tap.change(to: [], at: 10.6))
        XCTAssertNil(tap.change(to: .option, at: 11))
        XCTAssertEqual(tap.change(to: [], at: 11.1), .option, "the next tap counts again")
    }

    func testAKeyOrAClickInBetweenIsNoTap() {
        var tap = ModifierTap()
        XCTAssertNil(tap.change(to: .option, at: 10))
        tap.interrupt()
        XCTAssertNil(tap.change(to: [], at: 10.1))
    }

    func testAModifierOfADragIsNoTap() {
        var tap = ModifierTap()
        XCTAssertNil(tap.change(to: .option, at: 10, duringDrag: true))
        XCTAssertNil(tap.change(to: [], at: 10.1), "let go just after the drag ended")
        XCTAssertNil(tap.change(to: .option, at: 11))
        XCTAssertNil(tap.change(to: [], at: 11.1, duringDrag: true), "let go just after a drag began")
    }

    func testChordsAreNoTapInAnyOrder() {
        XCTAssertEqual(taps(.option, [.option, .shift], .shift, []), [])
        XCTAssertEqual(taps(.option, [.option, .shift], .option, []), [])
        XCTAssertEqual(taps([.option, .command], .option, []), [], "both pressed at once")
        XCTAssertEqual(taps(.option, .option, []), [], "both ⌥ keys")
    }

    /// The overlay comes up while the capture's own hotkey is still held.
    func testKeysHeldWhenItStartsAreNoTap() {
        XCTAssertEqual(taps(.option, [], held: [.option, .command]), [])
        XCTAssertEqual(taps([], held: .option), [])
        XCTAssertEqual(taps([], .option, [], held: .option), [.option])
    }

    func testCapsLockIsNotAHeldKey() {
        XCTAssertEqual(taps([.capsLock, .option], .capsLock, held: .capsLock), [.option])
        XCTAssertEqual(taps(.option, [.option, .capsLock], .capsLock), [], "pressed while ⌥ was down")
    }
}
