import Cocoa
import XCTest

/// Which microphone a take records. One that isn't connected used to fail the
/// take at its start; now the user decides, and nothing is switched silently.
@MainActor
final class TakeMicrophoneTests: XCTestCase {
    private let usb = TakeMicrophone.on(deviceID: "usb")
    private let builtIn = TakeMicrophone.DefaultInput(id: "built-in", name: "MacBook Pro Microphone")

    private func decide(_ setting: TakeMicrophone, earlier: TakeMicrophone? = nil, connected: Set<String>,
                        defaultInput: TakeMicrophone.DefaultInput?) -> TakeMicrophone.Decision {
        TakeMicrophone.decide(setting: setting, earlier: earlier, isConnected: { connected.contains($0) },
                              defaultInput: defaultInput)
    }

    func testTheSettingIsWhatRecordingSetupStored() {
        withDefaults(["recordMicAudio": false, "selectedMicDeviceUID": "usb"]) {
            XCTAssertEqual(TakeMicrophone.setting(), .off)
        }
        withDefaults(["recordMicAudio": true, "selectedMicDeviceUID": "usb"]) {
            XCTAssertEqual(TakeMicrophone.setting(), .on(deviceID: "usb"))
        }
        for id in [nil, "", "CADefaultDeviceAggregate-1-0"] as [String?] {
            withDefaults(["recordMicAudio": true, "selectedMicDeviceUID": id]) {
                XCTAssertEqual(TakeMicrophone.setting(), .on(deviceID: nil), "the Mac's default input")
            }
        }
    }

    func testAConnectedMicrophoneOrNoneNeverAsks() {
        XCTAssertEqual(decide(.off, connected: [], defaultInput: nil), .use(.off))
        XCTAssertEqual(decide(usb, connected: ["usb"], defaultInput: builtIn), .use(usb))
        XCTAssertEqual(decide(.on(deviceID: nil), connected: ["built-in"], defaultInput: builtIn), .use(.on(deviceID: nil)))
    }

    func testAMissingMicrophoneIsNeverReplacedWithoutAsking() {
        XCTAssertEqual(decide(usb, connected: ["built-in"], defaultInput: builtIn), .ask(builtIn))
        XCTAssertEqual(decide(usb, connected: [], defaultInput: nil), .ask(nil))
        XCTAssertEqual(decide(.on(deviceID: nil), connected: [], defaultInput: nil), .ask(nil), "a Mac without any input")
    }

    /// Restart records the same take again, so it keeps the answer it got.
    func testStartingOverKeepsTheAnswerWhileTheMicrophoneIsStillMissing() {
        for answer in [TakeMicrophone.off, .on(deviceID: "built-in")] {
            XCTAssertEqual(decide(usb, earlier: answer, connected: ["built-in"], defaultInput: builtIn), .use(answer))
            XCTAssertEqual(decide(usb, earlier: answer, connected: ["usb", "built-in"], defaultInput: builtIn), .use(usb),
                           "plugged in since: that is what the user wanted")
        }
        XCTAssertEqual(decide(usb, earlier: .on(deviceID: "built-in"), connected: [], defaultInput: nil), .ask(nil),
                       "the stand-in is gone too")
        XCTAssertEqual(decide(usb, earlier: usb, connected: ["built-in"], defaultInput: builtIn), .ask(builtIn),
                       "unplugged since the last take: nobody has answered for it")
    }

    // MARK: - The question

    func testTheAlertOffersTheDefaultInputNoMicrophoneAndCancel() {
        let question = MicrophoneQuestion(defaultInput: builtIn)
        let alert = question.makeAlert()
        XCTAssertEqual(alert.buttons.map(\.title), [String(format: L("Use %@"), "MacBook Pro Microphone"),
                                                    L("Record Without Microphone"), L("Cancel")])
        XCTAssertEqual(alert.buttons.last?.keyEquivalent, "\u{1b}")
        XCTAssertEqual(question.answer(to: .alertFirstButtonReturn), .on(deviceID: "built-in"))
        XCTAssertEqual(question.answer(to: .alertSecondButtonReturn), .off)
        XCTAssertNil(question.answer(to: .alertThirdButtonReturn))
    }

    func testAMacWithoutAnyInputIsOnlyOfferedToRecordWithoutOne() {
        let question = MicrophoneQuestion(defaultInput: nil)
        XCTAssertEqual(question.makeAlert().buttons.map(\.title), [L("Record Without Microphone"), L("Cancel")])
        XCTAssertEqual(question.answer(to: .alertFirstButtonReturn), .off)
        XCTAssertNil(question.answer(to: .alertSecondButtonReturn))
    }

    /// A macshot shortcut ends any alert that is up. That isn't an answer.
    func testAnAlertThatEndsWithoutAButtonCallsTheTakeOff() {
        for response in [NSApplication.ModalResponse.stop, .abort, .cancel, .alertThirdButtonReturn] {
            XCTAssertNil(MicrophoneQuestion(defaultInput: nil).answer(to: response), "\(response.rawValue)")
        }
    }

    func testTheTakeRecordsWhatWasSettledAndTheSettingStays() {
        withDefaults(["recordMicAudio": false, "selectedMicDeviceUID": "usb"]) {
            var asked = 0
            let microphone = TakeMicrophone.forTake { _ in asked += 1; return .abort }
            XCTAssertEqual(microphone, .off)
            XCTAssertEqual(asked, 0)
        }
        withDefaults(["recordMicAudio": true, "selectedMicDeviceUID": "a-microphone-that-does-not-exist"]) {
            XCTAssertNil(TakeMicrophone.forTake { _ in .abort })
            let without = TakeMicrophone.forTake { alert in
                let index = alert.buttons.firstIndex { $0.title == L("Record Without Microphone") } ?? 0
                return NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index)
            }
            XCTAssertEqual(without, .off)
            XCTAssertTrue(UserDefaults.standard.bool(forKey: "recordMicAudio"))
            XCTAssertEqual(UserDefaults.standard.string(forKey: "selectedMicDeviceUID"), "a-microphone-that-does-not-exist")
        }
    }
}
