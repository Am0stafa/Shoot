import Carbon
import XCTest

/// A global hotkey is a Carbon registration: it takes its chord away from every
/// app, macshot's own windows included, before any of them sees the key. The
/// defaults therefore stay off chords people use all day (#115), and off the
/// commands of macshot's own editors.
final class HotkeyDefaultsTests: XCTestCase {

    private typealias Slot = HotkeyManager.HotkeySlot

    private func withCleanHotkeys(_ slots: [Slot] = Slot.allCases, _ body: () -> Void) {
        let keys = slots.flatMap { [$0.keyCodeKey, $0.modifiersKey, $0.disabledKey] }
        withDefaults(Dictionary(uniqueKeysWithValues: keys.map { ($0, nil as Any?) }), body)
    }

    private static let commandShift = UInt32(cmdKey | shiftKey)
    private static let controlShiftCommand = UInt32(controlKey | shiftKey | cmdKey)

    /// Chords a default must never take, with what they do. macshot's own
    /// commands first: a default on one of them makes the command dead while
    /// macshot is running.
    private static let reservedChords: [(keyCode: Int, modifiers: Int, use: String)] = [
        (kVK_ANSI_S, cmdKey, "Save"),
        (kVK_ANSI_S, cmdKey | shiftKey, "Save Project (editor), Save As (video editor)"),
        (kVK_ANSI_S, cmdKey | shiftKey | optionKey, "Save Project As"),
        (kVK_ANSI_C, cmdKey, "Copy"),
        (kVK_ANSI_V, cmdKey, "Paste"),
        (kVK_ANSI_X, cmdKey, "Cut"),
        (kVK_ANSI_A, cmdKey, "Select All"),
        (kVK_ANSI_Z, cmdKey, "Undo"),
        (kVK_ANSI_Z, cmdKey | shiftKey, "Redo"),
        (kVK_ANSI_Y, cmdKey, "Redo"),
        (kVK_ANSI_W, cmdKey, "Close Window"),
        (kVK_ANSI_O, cmdKey, "Open"),
        (kVK_ANSI_Q, cmdKey, "Quit"),
        (kVK_ANSI_E, cmdKey, "Export (video editor)"),
        (kVK_ANSI_T, cmdKey | shiftKey, "reopen closed tab"),
        (kVK_ANSI_R, cmdKey | shiftKey, "hard reload, Safari Reader"),
        (kVK_ANSI_F, cmdKey | shiftKey, "find in files"),
        (kVK_ANSI_H, cmdKey | shiftKey, "Finder's Home"),
        (kVK_ANSI_3, cmdKey | shiftKey, "macOS screenshot"),
        (kVK_ANSI_4, cmdKey | shiftKey, "macOS screenshot"),
        (kVK_ANSI_5, cmdKey | shiftKey, "Screenshot app"),
        (kVK_ANSI_3, controlKey | shiftKey | cmdKey, "macOS screenshot to the clipboard"),
        (kVK_ANSI_4, controlKey | shiftKey | cmdKey, "macOS screenshot to the clipboard"),
        (kVK_ANSI_F, controlKey | cmdKey, "full screen"),
        (kVK_ANSI_Q, controlKey | cmdKey, "Lock Screen"),
        (kVK_Space, cmdKey, "Spotlight"),
    ]

    func testTheDocumentedDefaults() {
        let expected: [(Slot, Int, UInt32)] = [
            (.captureArea, kVK_ANSI_X, Self.commandShift),
            (.captureFullScreen, kVK_ANSI_F, Self.controlShiftCommand),
            (.recordArea, kVK_ANSI_R, Self.controlShiftCommand),
            (.historyOverlay, kVK_ANSI_H, Self.controlShiftCommand),
            (.captureOCR, kVK_ANSI_T, Self.controlShiftCommand),
            (.quickCapture, kVK_ANSI_S, Self.controlShiftCommand),
        ]
        withCleanHotkeys {
            for (slot, keyCode, modifiers) in expected {
                XCTAssertEqual(slot.defaultKeyCode, UInt32(keyCode), "default key for \(slot)")
                XCTAssertEqual(slot.defaultModifiers, modifiers, "default modifiers for \(slot)")
                let bound = HotkeyManager.readHotkey(for: slot)
                XCTAssertEqual(bound.keyCode, UInt32(keyCode), "an unset \(slot) uses its default")
                XCTAssertEqual(bound.modifiers, modifiers, "an unset \(slot) uses its default")
            }
        }
    }

    func testASlotWithoutADefaultKeyHasNoDefaultModifiers() {
        // keyCode 0 is the A key: modifiers on a slot without a default key
        // would register ⇧⌘A (or ⌃⇧⌘A) behind the user's back.
        for slot in Slot.allCases where slot.defaultKeyCode == 0 {
            XCTAssertEqual(slot.defaultModifiers, 0, "\(slot) has no default key, so it must have no default modifiers")
        }
        withCleanHotkeys {
            for slot in Slot.allCases where slot.defaultKeyCode == 0 {
                XCTAssertEqual(HotkeyManager.displayString(for: slot), L("None"), "\(slot) is unbound by default")
                XCTAssertNil(HotkeyManager.menuKeyEquivalent(for: slot), "\(slot) shows no chord in the menu")
            }
        }
    }

    func testEveryDefaultKeyHasACommandOrControlModifier() {
        for slot in Slot.allCases where slot.defaultKeyCode != 0 {
            let modifiers = slot.defaultModifiers
            XCTAssertTrue(modifiers & UInt32(cmdKey | controlKey) != 0,
                          "\(slot)'s default \(HotkeyManager.modifierString(from: modifiers)) would take a plain typing chord")
        }
    }

    func testNoDefaultTakesAChordMacshotOrOtherAppsUse() {
        for slot in Slot.allCases where slot.defaultKeyCode != 0 {
            for chord in Self.reservedChords
            where UInt32(chord.keyCode) == slot.defaultKeyCode && UInt32(chord.modifiers) == slot.defaultModifiers {
                XCTFail("\(slot)'s default is the chord for \(chord.use)")
            }
        }
    }

    func testNoTwoDefaultsShareAChord() {
        var seen: [[UInt32]: Slot] = [:]
        for slot in Slot.allCases where slot.defaultKeyCode != 0 {
            let chord = [slot.defaultKeyCode, slot.defaultModifiers]
            if let other = seen[chord] {
                XCTFail("\(other) and \(slot) have the same default; one of them could never register")
            }
            seen[chord] = slot
        }
    }

    // MARK: - Upgrading

    func testAShortcutSavedUnderTheOldDefaultsIsKept() {
        // "Reset to default" in an older build stored ⇧⌘F explicitly; that is
        // the user's binding now, not a default to move.
        withCleanHotkeys {
            HotkeyManager.saveHotkey(for: .captureFullScreen, keyCode: UInt32(kVK_ANSI_F), modifiers: Self.commandShift)
            HotkeyManager.resolveDuplicateHotkeys()
            let bound = HotkeyManager.readHotkey(for: .captureFullScreen)
            XCTAssertEqual(bound.keyCode, UInt32(kVK_ANSI_F))
            XCTAssertEqual(bound.modifiers, Self.commandShift)
        }
    }

    func testANewDefaultNeverTakesAChordTheUserGaveAnotherSlot() {
        // Someone bound Scroll Capture to ⌃⇧⌘S before Quick Capture's default
        // moved there. Their shortcut stays; Quick Capture shows "None".
        withCleanHotkeys {
            HotkeyManager.saveHotkey(for: .scrollCapture, keyCode: UInt32(kVK_ANSI_S), modifiers: Self.controlShiftCommand)
            XCTAssertTrue(HotkeyManager.hasChosenHotkey(for: .scrollCapture))
            XCTAssertFalse(HotkeyManager.hasChosenHotkey(for: .quickCapture))

            HotkeyManager.resolveDuplicateHotkeys()

            let scroll = HotkeyManager.readHotkey(for: .scrollCapture)
            XCTAssertEqual(scroll.keyCode, UInt32(kVK_ANSI_S), "the chord the user chose is kept")
            XCTAssertEqual(scroll.modifiers, Self.controlShiftCommand)
            let quick = HotkeyManager.readHotkey(for: .quickCapture)
            XCTAssertEqual(quick.keyCode, 0, "the default that collides with it is cleared")
            XCTAssertEqual(quick.modifiers, 0)
        }
    }

    func testBetweenTwoChosenChordsTheFirstSlotStillWins() {
        withCleanHotkeys {
            let chord = (UInt32(kVK_F17), UInt32(cmdKey | optionKey))
            HotkeyManager.saveHotkey(for: .recordGIF, keyCode: chord.0, modifiers: chord.1)
            HotkeyManager.saveHotkey(for: .captureLastArea, keyCode: chord.0, modifiers: chord.1)
            HotkeyManager.resolveDuplicateHotkeys()
            XCTAssertEqual(HotkeyManager.readHotkey(for: .captureLastArea).keyCode, chord.0, "earlier in allCases")
            XCTAssertEqual(HotkeyManager.readHotkey(for: .recordGIF).keyCode, 0)
        }
    }

    func testADisabledOrUnsetSlotIsNotAChosenHotkey() {
        withCleanHotkeys {
            XCTAssertFalse(HotkeyManager.hasChosenHotkey(for: .captureArea), "unset: bound through its default")
            HotkeyManager.saveHotkey(for: .captureArea, keyCode: UInt32(kVK_ANSI_X), modifiers: Self.commandShift)
            XCTAssertTrue(HotkeyManager.hasChosenHotkey(for: .captureArea))
            HotkeyManager.disableHotkey(for: .captureArea)
            XCTAssertFalse(HotkeyManager.hasChosenHotkey(for: .captureArea), "None is not a chord")
        }
    }
}
