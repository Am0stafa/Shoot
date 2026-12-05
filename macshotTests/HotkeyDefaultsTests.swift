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
        // moved there. Their shortcut stays, and Quick Capture keeps the ⇧⌘S
        // it had before the update rather than ending up with none.
        withCleanHotkeys {
            HotkeyManager.saveHotkey(for: .scrollCapture, keyCode: UInt32(kVK_ANSI_S), modifiers: Self.controlShiftCommand)
            XCTAssertTrue(HotkeyManager.hasChosenHotkey(for: .scrollCapture))
            XCTAssertFalse(HotkeyManager.hasChosenHotkey(for: .quickCapture))

            HotkeyManager.resolveDuplicateHotkeys()

            let scroll = HotkeyManager.readHotkey(for: .scrollCapture)
            XCTAssertEqual(scroll.keyCode, UInt32(kVK_ANSI_S), "the chord the user chose is kept")
            XCTAssertEqual(scroll.modifiers, Self.controlShiftCommand)
            let quick = HotkeyManager.readHotkey(for: .quickCapture)
            XCTAssertEqual(quick.keyCode, UInt32(kVK_ANSI_S), "the colliding default falls back to its old chord")
            XCTAssertEqual(quick.modifiers, Self.commandShift)
            XCTAssertTrue(HotkeyManager.hasChosenHotkey(for: .quickCapture), "stored, so it stays put on later launches")

            HotkeyManager.resolveDuplicateHotkeys()
            XCTAssertEqual(HotkeyManager.readHotkey(for: .quickCapture).modifiers, Self.commandShift, "settled")
            XCTAssertEqual(HotkeyManager.readHotkey(for: .scrollCapture).modifiers, Self.controlShiftCommand)
        }
    }

    func testRecordAreaKeepsItsOldShortcutNextToARecordScreenOnTheNewOne() {
        // The natural pairing before the update: Record Area on its default
        // ⇧⌘R, Record Screen set to ⌃⇧⌘R. Neither may lose its shortcut.
        withCleanHotkeys {
            HotkeyManager.saveHotkey(for: .recordScreen, keyCode: UInt32(kVK_ANSI_R), modifiers: Self.controlShiftCommand)
            HotkeyManager.resolveDuplicateHotkeys()

            XCTAssertEqual(HotkeyManager.displayString(for: .recordArea), HotkeyManager.modifierString(from: Self.commandShift)
                + HotkeyManager.keyString(from: UInt32(kVK_ANSI_R)))
            XCTAssertEqual(HotkeyManager.readHotkey(for: .recordScreen).modifiers, Self.controlShiftCommand)
            XCTAssertFalse(UserDefaults.standard.bool(forKey: Slot.recordArea.disabledKey))
        }
    }

    /// The status menu is built at launch before registration resolves
    /// colliding chords, and was rebuilt only when a slot was refused: it
    /// went on showing Record Area on the chord Record Screen now owns.
    func testResolvingAChordChangesWhatTheMenuWouldShow() {
        withCleanHotkeys {
            HotkeyManager.saveHotkey(for: .recordScreen, keyCode: UInt32(kVK_ANSI_R), modifiers: Self.controlShiftCommand)
            let builtWith = HotkeyManager.chordSnapshot
            HotkeyManager.resolveDuplicateHotkeys()
            XCTAssertNotEqual(HotkeyManager.chordSnapshot, builtWith, "the menu must be rebuilt")
            let resolved = HotkeyManager.chordSnapshot
            HotkeyManager.resolveDuplicateHotkeys()
            XCTAssertEqual(HotkeyManager.chordSnapshot, resolved, "nothing to rebuild when nothing changed")
        }
    }

    func testADefaultWhoseOldChordIsTakenTooShowsNone() {
        withCleanHotkeys {
            HotkeyManager.saveHotkey(for: .recordScreen, keyCode: UInt32(kVK_ANSI_R), modifiers: Self.controlShiftCommand)
            HotkeyManager.saveHotkey(for: .scrollCapture, keyCode: UInt32(kVK_ANSI_R), modifiers: Self.commandShift)
            HotkeyManager.resolveDuplicateHotkeys()

            XCTAssertEqual(HotkeyManager.displayString(for: .recordArea), L("None"), "both of its chords are the user's")
            XCTAssertEqual(HotkeyManager.readHotkey(for: .recordScreen).modifiers, Self.controlShiftCommand)
            XCTAssertEqual(HotkeyManager.readHotkey(for: .scrollCapture).modifiers, Self.commandShift)
        }
    }

    func testCaptureAreaHasNoOlderChordToFallBackTo() {
        // Its default never moved, so a chosen ⇧⌘X elsewhere still wins.
        XCTAssertNil(Slot.captureArea.previousDefaultModifiers)
        withCleanHotkeys {
            HotkeyManager.saveHotkey(for: .scrollCapture, keyCode: UInt32(kVK_ANSI_X), modifiers: Self.commandShift)
            HotkeyManager.resolveDuplicateHotkeys()
            XCTAssertEqual(HotkeyManager.displayString(for: .captureArea), L("None"))
        }
    }

    func testOnlyTheMovedDefaultsHaveAnOlderChord() {
        let moved: Set<Slot> = [.captureFullScreen, .recordArea, .historyOverlay, .captureOCR, .quickCapture]
        for slot in Slot.allCases {
            guard let previous = slot.previousDefaultModifiers else {
                XCTAssertFalse(moved.contains(slot), "\(slot)'s default moved, so it needs its old chord")
                continue
            }
            XCTAssertTrue(moved.contains(slot), "\(slot)'s default never moved")
            XCTAssertEqual(previous, Self.commandShift, "the defaults before #115 were all ⇧⌘")
            XCTAssertNotEqual(previous, slot.defaultModifiers)
            for other in Slot.allCases where other.defaultKeyCode != 0 {
                XCTAssertFalse(other.defaultKeyCode == slot.defaultKeyCode && other.defaultModifiers == previous,
                               "\(slot)'s old chord is \(other)'s default")
            }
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

/// A chord macOS refuses to register never fires. The user hears about it once
/// and sees it in Settings, and the status menu doesn't advertise it. Uses real
/// Carbon registration: one process can't register a chord twice, the one
/// refusal a test can cause on demand. (A chord another app holds is not
/// refused: a non-exclusive registration succeeds and both apps get the key,
/// so macshot can't detect that case at all.)
final class HotkeyRegistrationFailureTests: XCTestCase {

    private typealias Slot = HotkeyManager.HotkeySlot
    private let slot = Slot.captureLastArea
    private let keyCode = UInt32(kVK_F18)
    private let modifiers = UInt32(controlKey | optionKey | cmdKey)

    /// Takes the chord first, in this process, so macshot's registration of it
    /// is refused.
    private func holdChord() -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x5445_5354), id: 98)
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
        XCTAssertEqual(status, noErr, "the test could not take the chord itself")
        return ref
    }

    private func withSlotBound(_ body: () -> Void) {
        let slots: [Slot] = [slot, .captureFullScreen]
        let keys = slots.flatMap { [$0.keyCodeKey, $0.modifiersKey, $0.disabledKey] }
        withDefaults(Dictionary(uniqueKeysWithValues: keys.map { ($0, nil as Any?) })) {
            HotkeyManager.saveHotkey(for: slot, keyCode: keyCode, modifiers: modifiers)
            defer { HotkeyManager.shared.unregisterAll() }
            body()
        }
    }

    func testAChordAlreadyTakenIsRecordedAsRefused() {
        withSlotBound {
            let held = holdChord()
            HotkeyManager.shared.register(slot: slot, callback: {})
            XCTAssertTrue(HotkeyManager.shared.failedSlots.contains(slot))
            XCTAssertEqual(HotkeyManager.shared.registrationFailures[slot], OSStatus(eventHotKeyExistsErr))

            if let held { UnregisterEventHotKey(held) }
            HotkeyManager.shared.register(slot: slot, callback: {})
            XCTAssertFalse(HotkeyManager.shared.failedSlots.contains(slot), "once the chord is free it registers")
        }
    }

    func testUnregisteringForgetsRefusals() {
        withSlotBound {
            let held = holdChord()
            defer { if let held { UnregisterEventHotKey(held) } }
            HotkeyManager.shared.register(slot: slot, callback: {})
            XCTAssertFalse(HotkeyManager.shared.failedSlots.isEmpty)
            HotkeyManager.shared.unregisterAll()
            XCTAssertTrue(HotkeyManager.shared.failedSlots.isEmpty, "nothing is registered, so nothing is refused")
        }
    }

    func testADisabledSlotIsNeverRefused() {
        withSlotBound {
            let held = holdChord()
            defer { if let held { UnregisterEventHotKey(held) } }
            HotkeyManager.shared.register(slot: slot, callback: {})
            HotkeyManager.disableHotkey(for: slot)
            HotkeyManager.shared.register(slot: slot, callback: {})
            XCTAssertFalse(HotkeyManager.shared.failedSlots.contains(slot), "None asks macOS for nothing")
        }
    }

    func testTheStatusMenuLeavesOutARefusedChord() {
        withSlotBound {
            let held = holdChord()
            HotkeyManager.shared.register(slot: slot, callback: {})
            let refusedItem = NSMenuItem(title: slot.label, action: nil, keyEquivalent: "")
            HotkeyManager.applyMenuShortcut(for: slot, to: refusedItem)
            XCTAssertEqual(refusedItem.keyEquivalent, "", "a refused chord would advertise a shortcut that does nothing")

            if let held { UnregisterEventHotKey(held) }
            HotkeyManager.shared.register(slot: slot, callback: {})
            let item = NSMenuItem(title: slot.label, action: nil, keyEquivalent: "")
            HotkeyManager.applyMenuShortcut(for: slot, to: item)
            XCTAssertEqual(item.keyEquivalent, "\u{F715}", "F18")
            XCTAssertEqual(item.keyEquivalentModifierMask, [.control, .option, .command])
        }
    }

    func testSettingsShowsARefusedChordInRedWithWhatToDo() {
        withSlotBound {
            let field = NSTextField()
            SettingsWindowController.showHotkey(for: slot, in: field, refused: true)
            XCTAssertEqual(field.stringValue, HotkeyManager.displayString(for: slot))
            XCTAssertEqual(field.textColor, .systemRed)
            XCTAssertEqual(field.toolTip, HotkeyManager.refusedShortcutHelp(for: slot))
            XCTAssertNotNil(field.toolTip)

            SettingsWindowController.showHotkey(for: slot, in: field, refused: false)
            XCTAssertEqual(field.textColor, .controlTextColor)
            XCTAssertNil(field.toolTip)
        }
    }

    // MARK: - While Settings records a shortcut

    func testARefusalOutlivesARegistrationWhileSuspended() {
        // Settings suspends the hotkeys to record one. Moving a capture-menu
        // item meanwhile re-registers (unregisterAll, then each slot) and
        // rebuilds the status menu. Nothing is asked of macOS then, so the
        // menu must keep leaving the refused chord out.
        withSlotBound {
            let held = holdChord()
            defer { if let held { UnregisterEventHotKey(held) } }
            let hotkeys = HotkeyManager.shared
            hotkeys.register(slot: slot, callback: {})
            XCTAssertTrue(hotkeys.failedSlots.contains(slot))

            hotkeys.suspend()
            defer { if hotkeys.isSuspended { hotkeys.resume() } }
            hotkeys.unregisterAll()
            hotkeys.register(slot: slot, callback: {})
            XCTAssertTrue(hotkeys.failedSlots.contains(slot), "nothing was registered, so the last answer stands")
            let item = NSMenuItem(title: slot.label, action: nil, keyEquivalent: "")
            HotkeyManager.applyMenuShortcut(for: slot, to: item)
            XCTAssertEqual(item.keyEquivalent, "", "a menu rebuilt now still leaves the refused chord out")

            hotkeys.resume()
            XCTAssertTrue(hotkeys.failedSlots.contains(slot), "resume() asked again, and it is still taken")
        }
    }

    func testResumingTellsWhoeverShowsTheRefusals() {
        // AppDelegate rebuilds the status menu and refreshes Settings from
        // here; Esc in the recorder resumes without registering anything else.
        withSlotBound {
            let hotkeys = HotkeyManager.shared
            var told = 0
            hotkeys.onDidRegister = { told += 1 }
            defer { hotkeys.onDidRegister = nil }

            hotkeys.register(slot: slot, callback: {})
            hotkeys.suspend()
            XCTAssertEqual(told, 0, "suspending changes nothing the menu shows")
            hotkeys.resume()
            XCTAssertEqual(told, 1)
            XCTAssertFalse(hotkeys.failedSlots.contains(slot), "nothing else holds the chord")
        }
    }

    func testAShortcutFieldBuiltAfterARefusalShowsIt() {
        // A settings import rebuilds the Shortcuts tab after the hotkeys have
        // registered again: the new fields must carry the marking themselves.
        withSlotBound {
            let held = holdChord()
            defer { if let held { UnregisterEventHotKey(held) } }
            HotkeyManager.shared.register(slot: slot, callback: {})

            let refusedField = SettingsWindowController.makeHotkeyField(for: slot)
            XCTAssertEqual(refusedField.stringValue, HotkeyManager.displayString(for: slot))
            XCTAssertEqual(refusedField.textColor, .systemRed)
            XCTAssertEqual(refusedField.toolTip, HotkeyManager.refusedShortcutHelp(for: slot))

            let workingField = SettingsWindowController.makeHotkeyField(for: .captureFullScreen)
            XCTAssertEqual(workingField.stringValue, HotkeyManager.displayString(for: .captureFullScreen))
            XCTAssertEqual(workingField.textColor, .controlTextColor)
            XCTAssertNil(workingField.toolTip)
        }
    }

    // MARK: - What to do about it

    private var addCommandOrControlHelp: String { L("macOS refused this shortcut. Choose one with ⌘ or ⌃.") }
    private var chooseAnotherHelp: String { L("macOS refused this shortcut. Choose a different one.") }

    private func toastLine(_ slots: [Slot]) -> String {
        slots.map { "\($0.label) (\(HotkeyManager.displayString(for: $0)))" }.joined(separator: ", ")
    }

    private func addCommandOrControlToast(_ slots: [Slot]) -> String {
        String(format: L("macOS refused the shortcut for %@. Choose one with ⌘ or ⌃ in Settings › Shortcuts."), toastLine(slots))
    }

    private func chooseAnotherToast(_ slots: [Slot]) -> String {
        String(format: L("macOS refused the shortcut for %@. Choose a different one in Settings › Shortcuts."), toastLine(slots))
    }

    func testARefusedChordThatHasCommandIsNotToldToAddCommand() {
        withSlotBound {
            HotkeyManager.saveHotkey(for: slot, keyCode: keyCode, modifiers: UInt32(shiftKey | cmdKey))
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x5445_5354), id: 97)
            XCTAssertEqual(RegisterEventHotKey(keyCode, UInt32(shiftKey | cmdKey), id, GetApplicationEventTarget(), 0, &ref), noErr)
            defer { if let ref { UnregisterEventHotKey(ref) } }

            HotkeyManager.shared.register(slot: slot, callback: {})
            XCTAssertTrue(HotkeyManager.shared.failedSlots.contains(slot), "⇧⌘F18 is taken, so it is refused")
            XCTAssertFalse(HotkeyManager.lacksCommandAndControl(slot))

            let message = HotkeyManager.failureMessage(for: [slot])
            XCTAssertEqual(message, chooseAnotherToast([slot]))
            XCTAssertFalse(message.contains(addCommandOrControlToast([slot])), "⇧⌘F18 already has ⌘")
            XCTAssertEqual(HotkeyManager.refusedShortcutHelp(for: slot), chooseAnotherHelp)
        }
    }

    func testARefusedChordWithoutCommandOrControlIsToldToAddOne() {
        withSlotBound {
            // What macOS 15.0 and 15.1 refuse: ⌥⇧ alone.
            HotkeyManager.saveHotkey(for: slot, keyCode: keyCode, modifiers: UInt32(optionKey | shiftKey))
            XCTAssertTrue(HotkeyManager.lacksCommandAndControl(slot))
            XCTAssertEqual(HotkeyManager.failureMessage(for: [slot]), addCommandOrControlToast([slot]))
            XCTAssertEqual(HotkeyManager.refusedShortcutHelp(for: slot), addCommandOrControlHelp)

            HotkeyManager.saveHotkey(for: slot, keyCode: keyCode, modifiers: UInt32(controlKey | optionKey))
            XCTAssertFalse(HotkeyManager.lacksCommandAndControl(slot), "⌃ counts as well as ⌘")
            XCTAssertEqual(HotkeyManager.refusedShortcutHelp(for: slot), chooseAnotherHelp)
        }
    }

    func testOneToastGivesEachRefusedChordItsOwnAdvice() {
        withSlotBound {
            HotkeyManager.saveHotkey(for: slot, keyCode: keyCode, modifiers: UInt32(optionKey | shiftKey))
            // Capture Screen keeps its default ⌃⇧⌘F.
            let message = HotkeyManager.failureMessage(for: [.captureFullScreen, slot])
            XCTAssertEqual(message, addCommandOrControlToast([slot]) + " " + chooseAnotherToast([.captureFullScreen]))
        }
    }

    func testEachRefusedChordIsReportedOnce() {
        withSlotBound {
            var reporter = HotkeyFailureReporter()
            XCTAssertEqual(reporter.slotsToReport(failed: [slot]), [slot], "the first refusal is news")
            XCTAssertEqual(reporter.slotsToReport(failed: [slot]), [], "registering again must not repeat it")

            HotkeyManager.saveHotkey(for: slot, keyCode: UInt32(kVK_F17), modifiers: modifiers)
            XCTAssertEqual(reporter.slotsToReport(failed: [slot]), [slot], "a different chord refused is news")

            XCTAssertEqual(reporter.slotsToReport(failed: []), [], "it registered")
            XCTAssertEqual(reporter.slotsToReport(failed: [slot]), [slot], "refused again after it worked")
        }
    }

    func testTheToastNamesEachSlotWithItsChordInSlotOrder() {
        withSlotBound {
            let message = HotkeyManager.failureMessage(for: [slot, .captureFullScreen])
            let screen = "\(Slot.captureFullScreen.label) (\(HotkeyManager.displayString(for: .captureFullScreen)))"
            let lastArea = "\(slot.label) (\(HotkeyManager.displayString(for: slot)))"
            let screenRange = message.range(of: screen)
            let lastAreaRange = message.range(of: lastArea)
            XCTAssertNotNil(screenRange, message)
            XCTAssertNotNil(lastAreaRange, message)
            if let screenRange, let lastAreaRange {
                XCTAssertLessThan(screenRange.lowerBound, lastAreaRange.lowerBound, "listed in Settings order")
            }
        }
    }
}
