import Carbon.HIToolbox
import CoreGraphics
import XCTest

/// Shortcuts Only takes must never store what was typed: not as text, and
/// not as key codes a keyboard layout could turn back into text.
final class KeystrokeCapturePolicyTests: XCTestCase {
    private let command = KeystrokeTimeline.commandMask
    private let control = KeystrokeTimeline.controlMask
    private let option = KeystrokeTimeline.optionMask
    private let shift = KeystrokeTimeline.shiftMask

    private func shortcutsOnly(_ keyCode: Int, _ modifiers: UInt32, _ text: String) -> KeystrokeCapturePolicy.RecordedKey? {
        KeystrokeCapturePolicy.recordable(keyCode: UInt16(keyCode), modifiers: modifiers, text: text, allKeys: false)
    }

    func testShortcutsOnlyKeepsTypingAsTimingOnly() {
        let typing: [(Int, UInt32, String)] = [
            (kVK_ANSI_H, 0, "h"), (kVK_ANSI_A, shift, "A"), (kVK_ANSI_1, shift, "!"), (kVK_ANSI_2, 0, "2"),
            (kVK_Space, 0, "Space"), (kVK_ANSI_Period, 0, "."), (kVK_ANSI_E, 0, "é"),
        ]
        for (code, mods, text) in typing {
            let key = shortcutsOnly(code, mods, text)
            XCTAssertEqual(key, .timingOnly, "\(text) kept more than its timing")
            XCTAssertEqual(key?.isTimingOnly, true)
        }
    }

    func testTimingOnlyPressesCarryNothingThatRebuildsTheText() {
        // The key code plus Shift alone would let the layout rebuild "A".
        let key = shortcutsOnly(kVK_ANSI_A, shift, "A")
        XCTAssertEqual(key?.keyCode, 0)
        XCTAssertEqual(key?.modifiers, 0)
        XCTAssertEqual(key?.characters, "")
        XCTAssertEqual(shortcutsOnly(kVK_ANSI_Z, 0, "z"), shortcutsOnly(kVK_ANSI_Q, shift, "Q"),
                       "every typed key must look the same")
    }

    func testShortcutsOnlyKeepsKeyCombinations() {
        for (code, mods, text) in [(kVK_ANSI_C, command, "c"), (kVK_ANSI_A, control, "A"),
                                   (kVK_ANSI_V, option | command, "v"), (kVK_ANSI_4, command | shift, "$"),
                                   (kVK_ANSI_L, option | control, "L"), (kVK_LeftArrow, option, "←"),
                                   (kVK_Delete, option, "⌫"), (kVK_Space, option, "Space"),
                                   (kVK_RightArrow, option | shift, "→")] {
            let key = shortcutsOnly(code, mods, text)
            XCTAssertEqual(key, KeystrokeCapturePolicy.RecordedKey(keyCode: UInt16(code), modifiers: mods, characters: text))
        }
    }

    func testShortcutsOnlyKeepsCharactersTypedWithOptionAsTimingOnly() {
        // ⌥ types ordinary characters on many layouts: an e-mail address or
        // a password on a German or Polish keyboard.
        let typing: [(Int, UInt32, String)] = [
            (kVK_ANSI_L, option, "@"), (kVK_ANSI_5, option, "["), (kVK_ANSI_8, option, "{"), (kVK_ANSI_7, option, "|"),
            (kVK_ANSI_A, option, "ą"), (kVK_ANSI_L, option, "ł"), (kVK_ANSI_Z, option | shift, "Ż"),
            (kVK_ANSI_Minus, option | shift, "—"), (kVK_ANSI_S, option, "ß"),
        ]
        for (code, mods, text) in typing {
            XCTAssertEqual(shortcutsOnly(code, mods, text), .timingOnly, "\(text) typed with ⌥ kept more than its timing")
        }
        // Only named keys make ⌥ a shortcut, not any text longer than one
        // character ("ß" uppercases to "SS").
        XCTAssertFalse(KeystrokeTimeline.isShortcut(modifiers: option, key: "SS"))
        XCTAssertTrue(KeystrokeTimeline.isShortcut(modifiers: option, key: "F5"))
    }

    func testShortcutsOnlyKeepsSpecialKeys() {
        for (code, mods, text) in [(kVK_Return, 0, "↩"), (kVK_Tab, shift, "⇥"), (kVK_Delete, 0, "⌫"),
                                   (kVK_Escape, 0, "⎋"), (kVK_LeftArrow, 0, "←"), (kVK_F5, 0, "F5")] {
            XCTAssertEqual(shortcutsOnly(code, mods, text),
                           KeystrokeCapturePolicy.RecordedKey(keyCode: UInt16(code), modifiers: mods, characters: text))
        }
    }

    func testAllKeystrokesKeepsEverything() {
        let key = KeystrokeCapturePolicy.recordable(keyCode: UInt16(kVK_ANSI_A), modifiers: shift, text: "A", allKeys: true)
        XCTAssertEqual(key, KeystrokeCapturePolicy.RecordedKey(keyCode: UInt16(kVK_ANSI_A), modifiers: shift, characters: "A"))
        XCTAssertEqual(KeystrokeCapturePolicy.recordable(keyCode: UInt16(kVK_Space), modifiers: 0, text: "Space", allKeys: true)?
            .characters, "Space")
    }

    func testBareModifierPressesAreNeverRecorded() {
        XCTAssertNil(shortcutsOnly(kVK_Shift, shift, ""))
        XCTAssertNil(KeystrokeCapturePolicy.recordable(keyCode: UInt16(kVK_Command), modifiers: command, text: "", allKeys: true))
    }

    // MARK: Through the telemetry file into Studio

    private let secret = "hunter2 pass"

    /// `secret` typed, then ⌘S and Return, as the keystroke overlay sees them.
    private var presses: [(code: UInt16, modifiers: UInt32, text: String)] {
        var presses: [(code: UInt16, modifiers: UInt32, text: String)] = secret.map { character in
            (code: UInt16(kVK_ANSI_A), modifiers: 0, text: character == " " ? "Space" : String(character))
        }
        presses.append((code: UInt16(kVK_ANSI_S), modifiers: command, text: "s"))
        presses.append((code: UInt16(kVK_Return), modifiers: 0, text: "↩"))
        return presses
    }

    /// Records the presses through the policy into a real telemetry file.
    /// Returns every key record the file holds and the take as Studio reads it.
    private func recordTake(mode: CursorTelemetry.KeystrokeMode) throws
        -> (stored: [CursorRecording.Key], recording: CursorRecording) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mstl")
        defer { try? FileManager.default.removeItem(at: url) }
        var config = try RecordingConfiguration(displayID: 1, rect: CGRect(x: 0, y: 0, width: 400, height: 300),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900), backingScale: 2, frameRate: 30,
            microphone: false, systemAudio: false, microphoneDeviceID: nil, excludedWindows: [], filename: "Take")
        config.hidesCursor = true
        config.overlaysInTelemetry = true
        config.keystrokeMode = mode
        let region = CGRect(x: 0, y: 600, width: 400, height: 300)
        let recorder = try CursorTelemetryRecorder(url: url, region: region,
                                                   header: config.telemetryHeader(pointerRegion: region))
        recorder.markStart(hostTime: CursorTelemetryRecorder.hostNow() - 1)
        for press in presses {
            guard let key = KeystrokeCapturePolicy.recordable(keyCode: press.code, modifiers: press.modifiers,
                                                              text: press.text, allKeys: mode.includesTyping) else { continue }
            recorder.recordKey(down: true, keyCode: key.keyCode, modifiers: key.modifiers, characters: key.characters)
        }
        recorder.stop()
        let decoded = try CursorTelemetry.decode(try Data(contentsOf: url))
        let stored = decoded.events.compactMap { event -> CursorRecording.Key? in
            guard case let .key(time, _, keyCode, modifiers, characters) = event else { return nil }
            return CursorRecording.Key(time: time, keyCode: keyCode, modifiers: modifiers, characters: characters)
        }
        return (stored, CursorRecording(header: decoded.header, events: decoded.events))
    }

    /// The same presses through the policy, a quarter second apart.
    private func keys(mode: CursorTelemetry.KeystrokeMode) -> [CursorRecording.Key] {
        presses.enumerated().compactMap { index, press in
            KeystrokeCapturePolicy.recordable(keyCode: press.code, modifiers: press.modifiers, text: press.text,
                                              allKeys: mode.includesTyping).map {
                CursorRecording.Key(time: Double(index) * 0.25, keyCode: $0.keyCode, modifiers: $0.modifiers,
                                    characters: $0.characters)
            }
        }
    }

    func testShortcutsOnlyTakeStoresNoTypedTextButKeepsEveryPressTime() throws {
        let (stored, recording) = try recordTake(mode: .shortcutsOnly)
        XCTAssertEqual(recording.header.keystrokeMode, .shortcutsOnly)
        XCTAssertFalse(recording.header.keystrokesIncludeTyping)
        XCTAssertEqual(stored.count, presses.count, "every press keeps its time")
        XCTAssertEqual(stored.map(\.characters).filter { !$0.isEmpty }, ["s", "↩"], "the file holds typed text")
        let typed = stored.filter { $0.characters.isEmpty }
        XCTAssertEqual(typed.count, secret.count)
        XCTAssertTrue(typed.allSatisfy { $0.keyCode == 0 && $0.modifiers == 0 }, "a layout could rebuild the text")
        XCTAssertEqual(recording.keys.count, presses.count, "Studio sees every press")
    }

    /// The look Studio gives a new project for `recording`, over `remembered`.
    private func newProjectLook(for recording: CursorRecording, remembered: VideoLook?) -> VideoLook {
        VideoEditorDocument.initialLook(sessionOwned: true, remembered: remembered,
                                        keystrokeMode: recording.header.keystrokeMode, hasCameraPlacement: false)
    }

    func testStudioShowsAShortcutsOnlyTakeWithoutTyping() throws {
        // Studio starts the take with shortcuts only, over a remembered look
        // that shows typing; even with that turned off nothing typed appears.
        let (_, recording) = try recordTake(mode: .shortcutsOnly)
        var showsTyping = VideoLook.recordingDefault
        showsTyping.keystrokes.shortcutsOnly = false
        XCTAssertTrue(newProjectLook(for: recording, remembered: showsTyping).keystrokes.shortcutsOnly)
        XCTAssertEqual(KeystrokeTimeline.labels(from: recording.keys, shortcutsOnly: true).map(\.text), ["⌘ S"])
        XCTAssertEqual(KeystrokeTimeline.labels(from: keys(mode: .shortcutsOnly), shortcutsOnly: false).map(\.text),
                       ["⌘ S", "↩"])
    }

    func testAllKeystrokesTakeStillRecordsAndShowsTyping() throws {
        let (stored, recording) = try recordTake(mode: .allKeystrokes)
        XCTAssertTrue(recording.header.keystrokesIncludeTyping)
        XCTAssertEqual(stored.map(\.characters), presses.map(\.text))
        XCTAssertEqual(stored.map(\.keyCode), presses.map(\.code))
        XCTAssertFalse(newProjectLook(for: recording, remembered: nil).keystrokes.shortcutsOnly,
                       "a first take shows the typing recorded on purpose")
        let labels = KeystrokeTimeline.labels(from: keys(mode: .allKeystrokes), shortcutsOnly: false).map(\.text)
        XCTAssertTrue(labels.contains("hunter2 pass"), "typing is shown: \(labels)")
        // Turning "Shortcuts only" on in Studio is remembered and keeps the
        // typing of later All Keystrokes takes out of their exports.
        var hidesTyping = VideoLook.recordingDefault
        hidesTyping.keystrokes.shortcutsOnly = true
        XCTAssertTrue(newProjectLook(for: recording, remembered: hidesTyping).keystrokes.shortcutsOnly)
        XCTAssertEqual(KeystrokeTimeline.labels(from: keys(mode: .allKeystrokes), shortcutsOnly: true).map(\.text), ["⌘ S"])
    }

    func testTimingOnlyTypingStillDrivesTypingFeatures() {
        // Auto zoom finds the typing burst and the pointer hides while typing,
        // although no press has text.
        let header = CursorTelemetry.Header(sourcePointSize: CGSize(width: 100, height: 100),
                                            pixelSize: CGSize(width: 200, height: 200), frameRate: 30,
                                            cursorHiddenInVideo: true, overlaysInTelemetry: true,
                                            keystrokeMode: .shortcutsOnly)
        var events: [CursorTelemetry.Event] = [.start(time: 0), .move(time: 0, x: 0.5, y: 0.5),
                                               .move(time: 0.1, x: 0.4, y: 0.4)]
        for i in 0..<10 {
            guard let key = KeystrokeCapturePolicy.recordable(keyCode: UInt16(kVK_ANSI_X), modifiers: 0, text: "x",
                                                              allKeys: false) else { return XCTFail("typing dropped") }
            events.append(.key(time: 2 + Double(i) * 0.15, down: true, keyCode: key.keyCode, modifiers: key.modifiers,
                               characters: key.characters))
        }
        let recording = CursorRecording(header: header, events: events)
        let suggestions = AutoZoomPlanner.suggestions(recording: recording, track: nil, range: 0...10, level: 2)
        XCTAssertEqual(suggestions.count, 1)
        XCTAssertEqual(suggestions.first?.start ?? 0, 2 - AutoZoomPlanner.leadIn, accuracy: 0.001)
        let track = CursorMotion.buildTrack(from: recording, smoothing: 0)
        let keyTimes = recording.keys.map(\.time)
        XCTAssertEqual(CursorMotion.typingOpacity(at: 1, keyTimes: keyTimes, track: track), 1)
        XCTAssertEqual(CursorMotion.typingOpacity(at: 4, keyTimes: keyTimes, track: track), 0, "hidden after typing")
        XCTAssertTrue(KeystrokeTimeline.labels(from: recording.keys, shortcutsOnly: false).isEmpty)
    }
}

/// The keystroke overlay's event tap, from a real key-down event to what the
/// take records and what the live pill shows. Synthesized events need no
/// Input Monitoring permission.
final class KeystrokeTapEventTests: XCTestCase {
    private typealias RecordedKey = KeystrokeCapturePolicy.RecordedKey

    /// A key-down event as the tap receives it: the key, the modifiers held
    /// and the text the keyboard layout typed.
    private func keyDown(_ keyCode: Int, _ flags: CGEventFlags = [], typing text: String? = nil,
                         autorepeat: Bool = false) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true))
        event.flags = flags
        if let text {
            let units = Array(text.utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        if autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return event
    }

    private func press(_ event: CGEvent, _ mode: CursorTelemetry.KeystrokeMode,
                       pillShowsAll: Bool) -> (recorded: RecordedKey?, pill: String?) {
        KeystrokeOverlay.press(from: event, mode: mode, pillShowsAll: pillShowsAll)
    }

    func testShortcutsOnlyRecordsTypingAsTimingOnlyAndShowsNoPill() throws {
        for (code, flags, text) in [(kVK_ANSI_H, CGEventFlags(), "h"), (kVK_ANSI_A, .maskShift, "A"),
                                    (kVK_ANSI_2, CGEventFlags(), "2")] {
            let result = press(try keyDown(code, flags, typing: text), .shortcutsOnly, pillShowsAll: false)
            XCTAssertEqual(result.recorded, .timingOnly, "\(text) kept more than its timing")
            XCTAssertNil(result.pill, "\(text) shown as a shortcut")
        }
    }

    func testShortcutsAreRecordedAndShown() throws {
        let save = press(try keyDown(kVK_ANSI_S, .maskCommand, typing: "s"), .shortcutsOnly, pillShowsAll: false)
        XCTAssertEqual(save.recorded, RecordedKey(keyCode: UInt16(kVK_ANSI_S), modifiers: KeystrokeTimeline.commandMask,
                                                  characters: "s"))
        XCTAssertEqual(save.pill, "⌘ S")
        let screenshot = press(try keyDown(kVK_ANSI_4, [.maskCommand, .maskShift], typing: "$"), .shortcutsOnly,
                               pillShowsAll: false)
        XCTAssertEqual(screenshot.recorded?.characters, "$")
        XCTAssertEqual(screenshot.recorded?.modifiers, KeystrokeTimeline.commandMask | KeystrokeTimeline.shiftMask)
        XCTAssertEqual(screenshot.pill, "⇧ ⌘ $")
    }

    func testSpecialKeysAreRecordedButShownOnlyWithAllKeystrokes() throws {
        let enter = try keyDown(kVK_Return, typing: "\r")
        let quiet = press(enter, .shortcutsOnly, pillShowsAll: false)
        XCTAssertEqual(quiet.recorded, RecordedKey(keyCode: UInt16(kVK_Return), modifiers: 0, characters: "↩"))
        XCTAssertNil(quiet.pill)
        XCTAssertEqual(press(enter, .shortcutsOnly, pillShowsAll: true).pill, "↩")
    }

    func testAllKeystrokesRecordsTheTypedText() throws {
        let result = press(try keyDown(kVK_ANSI_A, .maskShift, typing: "A"), .allKeystrokes, pillShowsAll: true)
        XCTAssertEqual(result.recorded, RecordedKey(keyCode: UInt16(kVK_ANSI_A), modifiers: KeystrokeTimeline.shiftMask,
                                                    characters: "A"))
        XCTAssertEqual(result.pill, "⇧ A")
        let space = press(try keyDown(kVK_Space, typing: " "), .allKeystrokes, pillShowsAll: true)
        XCTAssertEqual(space.recorded?.characters, "Space")
        XCTAssertEqual(space.pill, "Space")
    }

    func testTheTakesModeNotThePillSettingDecidesWhatIsRecorded() throws {
        let typed = try keyDown(kVK_ANSI_H, typing: "h")
        // All Keystrokes switched on after a Shortcuts Only take started.
        let shown = press(typed, .shortcutsOnly, pillShowsAll: true)
        XCTAssertEqual(shown.recorded, .timingOnly)
        XCTAssertEqual(shown.pill, "H")
        // And the other way around.
        let hidden = press(typed, .allKeystrokes, pillShowsAll: false)
        XCTAssertEqual(hidden.recorded, RecordedKey(keyCode: UInt16(kVK_ANSI_H), modifiers: 0, characters: "h"))
        XCTAssertNil(hidden.pill)
    }

    func testShortcutsOnlyNeitherRecordsNorShowsCharactersTypedWithOption() throws {
        // German ⌥L types "@", Polish Pro ⌥A types "ą", US ⌥⇧- types "—".
        let typing: [(Int, CGEventFlags, String)] = [(kVK_ANSI_L, .maskAlternate, "@"), (kVK_ANSI_A, .maskAlternate, "ą"),
                                                     (kVK_ANSI_Minus, [.maskAlternate, .maskShift], "—")]
        for (code, flags, text) in typing {
            let event = try keyDown(code, flags, typing: text)
            let result = press(event, .shortcutsOnly, pillShowsAll: false)
            XCTAssertEqual(result.recorded, .timingOnly, "\(text) kept more than its timing")
            // A take that doesn't open with an editable pointer keeps the
            // pill in its pixels.
            XCTAssertNil(result.pill, "\(text) shown as a shortcut")
            let all = press(event, .allKeystrokes, pillShowsAll: true)
            XCTAssertEqual(all.recorded, RecordedKey(keyCode: UInt16(code), modifiers: UInt32(flags.rawValue),
                                                     characters: text), "All Keystrokes keeps what was typed")
            XCTAssertNotNil(all.pill)
        }
    }

    func testOptionWithANamedKeyIsStillAShortcut() throws {
        // Word jumps and deletes, and ⌥Space launchers.
        for (code, typed, name) in [(kVK_LeftArrow, "\u{1C}", "←"), (kVK_Delete, "\u{8}", "⌫"),
                                    (kVK_Space, "\u{A0}", "Space")] {
            let result = press(try keyDown(code, .maskAlternate, typing: typed), .shortcutsOnly, pillShowsAll: false)
            XCTAssertEqual(result.recorded, RecordedKey(keyCode: UInt16(code), modifiers: KeystrokeTimeline.optionMask,
                                                        characters: name))
            XCTAssertEqual(result.pill, "⌥ \(name)")
        }
        let paste = press(try keyDown(kVK_ANSI_V, [.maskAlternate, .maskCommand], typing: "v"), .shortcutsOnly,
                          pillShowsAll: false)
        XCTAssertEqual(paste.recorded?.characters, "v")
        XCTAssertEqual(paste.pill, "⌥ ⌘ V")
    }

    func testControlCombinationsShowTheirKey() throws {
        // ⌃ turns the key into a control character: ⌃C types U+0003, ⌃R
        // U+0012, ⌃[ U+001B.
        for (code, typed, cap) in [(kVK_ANSI_C, "\u{3}", "C"), (kVK_ANSI_R, "\u{12}", "R"),
                                   (kVK_ANSI_LeftBracket, "\u{1B}", "[")] {
            let result = press(try keyDown(code, .maskControl, typing: typed), .shortcutsOnly, pillShowsAll: false)
            XCTAssertEqual(result.recorded, RecordedKey(keyCode: UInt16(code), modifiers: KeystrokeTimeline.controlMask,
                                                        characters: cap))
            XCTAssertEqual(result.pill, "⌃ \(cap)")
        }
        let recording = CursorRecording.Key(time: 0, keyCode: UInt16(kVK_ANSI_C), modifiers: KeystrokeTimeline.controlMask,
                                            characters: "C")
        XCTAssertEqual(KeystrokeTimeline.labels(from: [recording], shortcutsOnly: true).map(\.text), ["⌃ C"])
    }

    func testNamedKeysAreRecordedByName() throws {
        // Whatever text the layout gives them: Forward Delete types U+007F,
        // which isn't below U+0020, and keypad Enter, the function keys, Help
        // and keypad Clear type control characters (U+0003, U+0010, U+0005,
        // U+001B) that must never be recorded or shown.
        let keys: [(Int, String, String)] = [
            (kVK_ForwardDelete, "\u{7F}", "⌦"), (kVK_LeftArrow, "\u{F702}", "←"), (kVK_Home, "\u{1}", "↖"),
            (kVK_F5, "\u{10}", "F5"), (kVK_ANSI_KeypadEnter, "\u{3}", "⌤"), (kVK_F13, "\u{10}", "F13"),
            (kVK_F20, "\u{10}", "F20"), (kVK_Help, "\u{5}", "Help"), (kVK_ANSI_KeypadClear, "\u{1B}", "⌧"),
        ]
        for (code, typed, name) in keys {
            for mode in [CursorTelemetry.KeystrokeMode.shortcutsOnly, .allKeystrokes] {
                let result = press(try keyDown(code, typing: typed), mode, pillShowsAll: true)
                XCTAssertEqual(result.recorded, RecordedKey(keyCode: UInt16(code), modifiers: 0, characters: name),
                               "\(name) in \(mode)")
                XCTAssertEqual(result.pill, name)
            }
        }
    }

    func testControlKeepsTheNameOfKeysThatTypeControlCharacters() throws {
        // Keypad Enter types U+0003 like ⌃C, F13 U+0010 like ⌃P, Help U+0005
        // like ⌃E and keypad Clear U+001B like ⌃[; with ⌃ held they are still
        // those keys, not C, P, E or [.
        let keys: [(Int, String, String)] = [(kVK_ANSI_KeypadEnter, "\u{3}", "⌤"), (kVK_F13, "\u{10}", "F13"),
                                              (kVK_Help, "\u{5}", "Help"), (kVK_ANSI_KeypadClear, "\u{1B}", "⌧")]
        for (code, typed, name) in keys {
            let result = press(try keyDown(code, .maskControl, typing: typed), .shortcutsOnly, pillShowsAll: false)
            XCTAssertEqual(result.recorded, RecordedKey(keyCode: UInt16(code), modifiers: KeystrokeTimeline.controlMask,
                                                        characters: name))
            XCTAssertEqual(result.pill, "⌃ \(name)")
        }
        // Studio shows keypad Enter like Return.
        let enter = CursorRecording.Key(time: 0, keyCode: UInt16(kVK_ANSI_KeypadEnter), modifiers: 0, characters: "⌤")
        XCTAssertEqual(KeystrokeTimeline.labels(from: [enter], shortcutsOnly: false).map(\.text), ["⌤"])
    }

    func testControlCharactersWithoutAKeyCapAreNeitherRecordedNorShown() throws {
        // ⌃- types U+001F, ⌃6 U+001E and ⌃2 U+0000. 64 above them are "_",
        // "^" and "@", which aren't the keys pressed, and the key's own
        // character needs the keyboard layout (the tap passes it in; see the
        // next test): without it the pill shows ⌃ alone and the take records
        // nothing.
        let keys: [(Int, String)] = [(kVK_ANSI_Minus, "\u{1F}"), (kVK_ANSI_6, "\u{1E}"), (kVK_ANSI_2, "\u{0}")]
        for (code, typed) in keys {
            let event = try keyDown(code, .maskControl, typing: typed)
            for mode in [CursorTelemetry.KeystrokeMode.shortcutsOnly, .allKeystrokes] {
                let result = press(event, mode, pillShowsAll: true)
                XCTAssertNil(result.recorded, "key \(code) in \(mode)")
                XCTAssertEqual(result.pill, "⌃", "key \(code) in \(mode)")
            }
        }
        // Without ⌃, an unnamed key whose text holds a control character
        // shows and records nothing.
        for typed in ["\u{3}", "\u{10}", "\u{7F}", "Hi\nthere"] {
            let result = press(try keyDown(kVK_ANSI_A, typing: typed), .allKeystrokes, pillShowsAll: true)
            XCTAssertNil(result.recorded)
            XCTAssertNil(result.pill)
        }
    }

    /// The tap runs on the main run loop and passes the keyboard layout in:
    /// ⌃- (VS Code's Go Back) then shows and records the key pressed, "-",
    /// rather than nothing.
    func testAControlKeyWithoutACapIsNamedFromTheKeyboardLayout() throws {
        let layout: (UInt16) -> String? = { $0 == UInt16(kVK_ANSI_Minus) ? "-" : nil }
        let goBack = try keyDown(kVK_ANSI_Minus, .maskControl, typing: "\u{1F}")
        for mode in [CursorTelemetry.KeystrokeMode.shortcutsOnly, .allKeystrokes] {
            let result = KeystrokeOverlay.press(from: goBack, mode: mode, pillShowsAll: true, layoutCharacter: layout)
            XCTAssertEqual(result.pill, "⌃ -", "\(mode)")
            XCTAssertEqual(result.recorded?.characters, "-", "\(mode)")
        }
        // Only ⌃ turns a key into a control character: without it, a control
        // character still names nothing.
        let bare = try keyDown(kVK_ANSI_Minus, typing: "\u{1F}")
        XCTAssertNil(KeystrokeOverlay.press(from: bare, mode: .allKeystrokes, pillShowsAll: true,
                                            layoutCharacter: layout).recorded)
    }

    func testTextFromATextExpanderIsRecordedWhole() throws {
        // Espanso and TextExpander post up to 20 UTF-16 units with one
        // key-down, usually with key code 0 (kVK_ANSI_A).
        let expanded = "See you at 10:30 now"
        XCTAssertEqual(expanded.utf16.count, 20)
        let event = try keyDown(kVK_ANSI_A, typing: expanded)
        let typed = press(event, .allKeystrokes, pillShowsAll: true)
        XCTAssertEqual(typed.recorded, RecordedKey(keyCode: UInt16(kVK_ANSI_A), modifiers: 0, characters: expanded))
        XCTAssertEqual(typed.pill, expanded.uppercased(), "the pill shows key caps")
        XCTAssertNil(press(event, .allKeystrokes, pillShowsAll: false).pill)
        XCTAssertEqual(press(event, .shortcutsOnly, pillShowsAll: true).recorded, .timingOnly)
        // A character of two units stays whole.
        let thumbsUp = press(try keyDown(kVK_ANSI_A, typing: "👍"), .allKeystrokes, pillShowsAll: true)
        XCTAssertEqual(thumbsUp.recorded?.characters, "👍")
        XCTAssertEqual(thumbsUp.pill, "👍")
    }

    func testSharpSIsRecordedAndShownAsTyped() throws {
        // German "ß" uppercases to "SS"; the press is one character.
        let eszett = try keyDown(kVK_ANSI_Minus, typing: "ß")
        let typed = press(eszett, .allKeystrokes, pillShowsAll: true)
        XCTAssertEqual(typed.recorded?.characters, "ß")
        XCTAssertEqual(typed.pill, "ß")
        XCTAssertEqual(press(eszett, .shortcutsOnly, pillShowsAll: false).recorded, .timingOnly)
        // US ⌥S types it too, which is typing as well.
        let optionS = press(try keyDown(kVK_ANSI_S, .maskAlternate, typing: "ß"), .shortcutsOnly, pillShowsAll: false)
        XCTAssertEqual(optionS.recorded, .timingOnly)
        XCTAssertNil(optionS.pill)
    }

    func testAutorepeatLeavesNothing() throws {
        let held = try keyDown(kVK_ANSI_S, .maskCommand, typing: "s", autorepeat: true)
        for mode in [CursorTelemetry.KeystrokeMode.shortcutsOnly, .allKeystrokes] {
            let result = press(held, mode, pillShowsAll: true)
            XCTAssertNil(result.recorded)
            XCTAssertNil(result.pill)
        }
    }

    /// Marking a moment or pausing with a shortcut must not show in the video,
    /// at just that moment. The same key on its own is still the app's.
    func testTheTakesOwnShortcutsLeaveNothing() throws {
        let markMoment: CGEventFlags = [.maskControl, .maskShift, .maskCommand]
        let own: Set<[UInt32]> = [[UInt32(kVK_ANSI_M), UInt32(controlKey | shiftKey | cmdKey)]]
        for mode in [CursorTelemetry.KeystrokeMode.shortcutsOnly, .allKeystrokes] {
            for flags in [markMoment, markMoment.union(.maskAlphaShift)] {
                let mark = KeystrokeOverlay.press(from: try keyDown(kVK_ANSI_M, flags, typing: "m"), mode: mode,
                                                  pillShowsAll: true, ownChords: own)
                XCTAssertNil(mark.recorded)
                XCTAssertNil(mark.pill)
            }
            let others: [(Int, CGEventFlags)] = [(kVK_ANSI_M, .maskCommand), (kVK_ANSI_M, markMoment.union(.maskAlternate)),
                                                 (kVK_ANSI_N, markMoment)]
            for (code, flags) in others {
                let other = KeystrokeOverlay.press(from: try keyDown(code, flags, typing: "m"), mode: mode,
                                                   pillShowsAll: true, ownChords: own)
                XCTAssertNotNil(other.recorded)
                XCTAssertNotNil(other.pill)
            }
        }
    }

    /// What goes into the speaker notes is in no recording, not even as keys.
    func testKeysForAWindowNoRecordingShowsLeaveNothing() async throws {
        let overlay = KeystrokeOverlay(screen: try XCTUnwrap(NSScreen.screens.first))
        var recorded: [String] = []
        overlay.onKey = { _, _, text in recorded.append(text) }
        overlay.isPrivate = { $0 <= 100 }
        // The last one was made by another app, without a time: it is a key of now.
        for (text, seconds) in [("a", 99), ("b", 101), ("c", 0)] {
            let event = try keyDown(kVK_ANSI_A, typing: text)
            event.timestamp = CGEventTimestamp(seconds) * NSEC_PER_SEC
            overlay.handleCGEvent(type: .keyDown, event: event, mode: .allKeystrokes, ownChords: [])
        }
        let delivered = expectation(description: "keys delivered")
        DispatchQueue.main.async { delivered.fulfill() }
        await fulfillment(of: [delivered], timeout: 10)
        XCTAssertEqual(recorded, ["b", "c"])
    }

    func testBareModifierKeysAreNeverRecorded() throws {
        let result = press(try keyDown(kVK_Shift, .maskShift), .allKeystrokes, pillShowsAll: true)
        XCTAssertNil(result.recorded)
        XCTAssertEqual(result.pill, "⇧")
    }
}
