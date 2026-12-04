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
                                   (kVK_ANSI_L, option, "@")] {
            let key = shortcutsOnly(code, mods, text)
            XCTAssertEqual(key, KeystrokeCapturePolicy.RecordedKey(keyCode: UInt16(code), modifiers: mods, characters: text))
        }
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

    func testStudioShowsAShortcutsOnlyTakeWithoutTyping() {
        // Studio starts the take with shortcuts only; even with that turned
        // off nothing typed can appear.
        var look = VideoLook.recordingDefault
        look.keystrokes.adopt(recordedMode: .shortcutsOnly)
        XCTAssertTrue(look.keystrokes.shortcutsOnly)
        let keys = keys(mode: .shortcutsOnly)
        XCTAssertEqual(KeystrokeTimeline.labels(from: keys, shortcutsOnly: true).map(\.text), ["⌘ S"])
        XCTAssertEqual(KeystrokeTimeline.labels(from: keys, shortcutsOnly: false).map(\.text), ["⌘ S", "↩"])
    }

    func testAllKeystrokesTakeStillRecordsAndShowsTyping() throws {
        let (stored, recording) = try recordTake(mode: .allKeystrokes)
        XCTAssertTrue(recording.header.keystrokesIncludeTyping)
        XCTAssertEqual(stored.map(\.characters), presses.map(\.text))
        XCTAssertEqual(stored.map(\.keyCode), presses.map(\.code))
        var look = VideoLook.recordingDefault
        look.keystrokes.shortcutsOnly = true
        look.keystrokes.adopt(recordedMode: recording.header.keystrokeMode)
        XCTAssertFalse(look.keystrokes.shortcutsOnly, "Studio shows the typing the live overlay showed")
        let labels = KeystrokeTimeline.labels(from: keys(mode: .allKeystrokes), shortcutsOnly: false).map(\.text)
        XCTAssertTrue(labels.contains("hunter2 pass"), "typing is shown: \(labels)")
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
