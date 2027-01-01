import Carbon
import XCTest

/// The shortcuts that act on a running take. A registered chord is taken from
/// every app, so macshot may hold these only while there is a take. Uses real
/// Carbon registration: a chord this process holds can't be registered again,
/// so trying tells whether HotkeyManager holds it.
final class TakeShortcutTests: XCTestCase {

    private typealias Slot = HotkeyManager.HotkeySlot
    private let slot = Slot.pauseResumeRecording
    private let keyCode = UInt32(kVK_F17)
    private let modifiers = UInt32(controlKey | optionKey | cmdKey)

    private func holdChord() -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x5445_5354), id: 97)
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
        return status == noErr ? ref : nil
    }

    private func macshotHoldsTheChord() -> Bool {
        guard let ref = holdChord() else { return true }
        UnregisterEventHotKey(ref)
        return false
    }

    private func withSlotBound(_ body: () -> Void) {
        let keys = Slot.allCases.flatMap { [$0.keyCodeKey, $0.modifiersKey, $0.disabledKey] }
        withDefaults(Dictionary(uniqueKeysWithValues: keys.map { ($0, nil as Any?) })) {
            HotkeyManager.saveHotkey(for: slot, keyCode: keyCode, modifiers: modifiers)
            defer {
                HotkeyManager.shared.releaseTakeHotkeys()
                HotkeyManager.shared.unregisterAll()
            }
            body()
        }
    }

    /// What AppDelegate does at launch and after every change in Settings.
    private func registerAll() {
        HotkeyManager.shared.registerAll(
            captureArea: {}, captureFullScreen: {}, recordArea: {}, recordScreen: {}, historyOverlay: {},
            captureOCR: {}, quickCapture: {}, scrollCapture: {}, openFromClipboard: {}, captureLastArea: {},
            pinFromClipboard: {}, clearHistory: {}, recordGIF: {}, editLastCapture: {}, captureActiveWindow: {},
            captureFullScreenInstant: {})
    }

    func testTheyAreUnassignedUntilTheUserChoosesOne() {
        for (takeSlot, _) in HotkeyManager.takeSlots {
            XCTAssertEqual(takeSlot.defaultKeyCode, 0, "\(takeSlot)")
        }
    }

    func testTheChordBelongsToOtherAppsExceptDuringATake() {
        withSlotBound {
            registerAll()
            XCTAssertFalse(macshotHoldsTheChord(), "no take: the app in front gets the key")

            HotkeyManager.shared.holdTakeHotkeys { _ in }
            XCTAssertTrue(macshotHoldsTheChord())

            HotkeyManager.shared.releaseTakeHotkeys()
            XCTAssertFalse(macshotHoldsTheChord(), "the take ended")

            HotkeyManager.shared.suspend()
            HotkeyManager.shared.resume()
            XCTAssertFalse(macshotHoldsTheChord(), "recording a shortcut in Settings doesn't bring it back")
        }
    }

    func testChangingSettingsDuringATakeKeepsThemWorking() {
        withSlotBound {
            HotkeyManager.shared.holdTakeHotkeys { _ in }
            registerAll()
            XCTAssertTrue(macshotHoldsTheChord())

            HotkeyManager.shared.suspend()
            XCTAssertFalse(macshotHoldsTheChord(), "Settings is recording a shortcut")
            HotkeyManager.shared.resume()
            XCTAssertTrue(macshotHoldsTheChord())
        }
    }

    /// Nobody opens Settings during a take: a chord macOS refuses has to be
    /// marked there before one starts.
    func testARefusedChordIsKnownBeforeATakeNeedsIt() {
        withSlotBound {
            let held = holdChord()
            registerAll()
            XCTAssertTrue(HotkeyManager.shared.failedSlots.contains(slot))
            if let held { UnregisterEventHotKey(held) }
            registerAll()
            XCTAssertFalse(HotkeyManager.shared.failedSlots.contains(slot))
        }
    }

    /// Recorded keystrokes leave these chords out. An unassigned slot reads
    /// as key 0, which is the letter A.
    func testOnlyTheChordsTheUserChoseAreTheTakesOwn() {
        withSlotBound {
            XCTAssertEqual(HotkeyManager.takeChords(), [[keyCode, modifiers]])
            let pressed = HotkeyManager.chord(keyCode: UInt16(kVK_F17), flags: [.control, .option, .command, .function])
            XCTAssertTrue(HotkeyManager.takeChords().contains(pressed))

            HotkeyManager.disableHotkey(for: slot)
            XCTAssertEqual(HotkeyManager.takeChords(), [])
            HotkeyManager.saveHotkey(for: .markMoment, keyCode: UInt32(kVK_F13), modifiers: 0)
            XCTAssertEqual(HotkeyManager.takeChords(), [[UInt32(kVK_F13), 0]], "a function key needs no modifier")
        }
    }

    func testEachShortcutAsksForItsOwnActionAfterTheKeyPress() async {
        let pressed = expectation(description: "every shortcut acted")
        pressed.expectedFulfillmentCount = HotkeyManager.takeSlots.count
        var asked: [TakeAction] = []
        HotkeyManager.shared.holdTakeHotkeys { action in
            asked.append(action)
            // Ends the take, as Discard does: the shortcuts go away.
            HotkeyManager.shared.releaseTakeHotkeys()
            pressed.fulfill()
        }
        let callbacks = HotkeyManager.takeSlots.compactMap { HotkeyManager.shared.callbacks[$0.key] }
        callbacks.forEach { $0() }
        XCTAssertEqual(asked, [], "not inside the Carbon handler")
        await fulfillment(of: [pressed], timeout: 5)
        XCTAssertEqual(asked, HotkeyManager.takeSlots.map(\.value))
        XCTAssertEqual(asked.count, Set(asked.map(\.urlAction)).count, "no two shortcuts do the same thing")
    }
}
