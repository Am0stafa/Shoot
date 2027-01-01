import AVFoundation
import Cocoa

/// The microphone a take records.
nonisolated enum TakeMicrophone: Equatable, Sendable {
    case off
    /// By device ID, nil for the Mac's default input.
    case on(deviceID: String?)

    var isOn: Bool { self != .off }
    var deviceID: String? {
        if case .on(let id) = self { return id }
        return nil
    }

    /// What recording setup is set to.
    static func setting(in defaults: UserDefaults = .standard) -> Self {
        guard defaults.bool(forKey: "recordMicAudio") else { return .off }
        return .on(deviceID: MicrophoneDeviceSelection.persistentDeviceID(defaults.string(forKey: "selectedMicDeviceUID")))
    }

    // MARK: - When it isn't connected

    /// The Mac's default input, offered in place of a microphone that isn't
    /// connected.
    struct DefaultInput: Equatable, Sendable {
        var id: String
        var name: String
    }

    enum Decision: Equatable, Sendable {
        case use(TakeMicrophone)
        /// Only the user may decide: recording another microphone, or none,
        /// is never done silently.
        case ask(DefaultInput?)
    }

    /// - Parameter earlier: What the take before this one recorded, for a
    ///   take that starts over. If the user picked it because the chosen
    ///   microphone wasn't connected, that answer still counts.
    static func decide(setting: TakeMicrophone, earlier: TakeMicrophone? = nil,
                       isConnected: (String) -> Bool, defaultInput: DefaultInput?) -> Decision {
        func canRecord(_ microphone: TakeMicrophone) -> Bool {
            switch microphone {
            case .off: return true
            case .on(let id): return id.map(isConnected) ?? (defaultInput != nil)
            }
        }
        if canRecord(setting) { return .use(setting) }
        if let earlier, earlier != setting, canRecord(earlier) { return .use(earlier) }
        return .ask(defaultInput)
    }

    /// The microphone for a take that is about to start. When the chosen one
    /// isn't connected the user is asked, with `run` showing the alert where
    /// it can be seen. Nil when the user calls the take off. The answer is
    /// for this take only and changes no setting.
    @MainActor
    static func forTake(after earlier: TakeMicrophone? = nil,
                        run: (NSAlert) -> NSApplication.ModalResponse) -> TakeMicrophone? {
        let decision = decide(
            setting: setting(), earlier: earlier,
            isConnected: { MicrophoneDeviceSelection.captureDevice(savedID: $0)?.isConnected == true },
            defaultInput: MicrophoneDeviceSelection.captureDevice(savedID: nil).map { DefaultInput(id: $0.uniqueID, name: $0.localizedName) })
        switch decision {
        case .use(let microphone):
            return microphone
        case .ask(let defaultInput):
            let question = MicrophoneQuestion(defaultInput: defaultInput)
            return question.answer(to: run(question.makeAlert()))
        }
    }
}

/// Asked before a take whose microphone isn't connected.
@MainActor
struct MicrophoneQuestion {
    let defaultInput: TakeMicrophone.DefaultInput?

    /// The buttons in order, each with what the take then records. Nil calls
    /// the take off.
    var choices: [(title: String, microphone: TakeMicrophone?)] {
        var choices: [(title: String, microphone: TakeMicrophone?)] = [
            (L("Record Without Microphone"), .off), (L("Cancel"), nil),
        ]
        if let defaultInput {
            // First, so that Return doesn't lose the narration.
            choices.insert((String(format: L("Use %@"), defaultInput.name), .on(deviceID: defaultInput.id)), at: 0)
        }
        return choices
    }

    func makeAlert() -> NSAlert {
        let alert = NSAlert()
        // The default input is missing only when there is none at all.
        alert.messageText = defaultInput == nil ? L("No microphone is connected.") : L("The selected microphone isn't connected.")
        alert.informativeText = L("Your choice is for this recording only.")
        alert.alertStyle = .warning
        for choice in choices {
            let button = alert.addButton(withTitle: choice.title)
            if choice.microphone == nil { button.keyEquivalent = "\u{1b}" }
        }
        return alert
    }

    /// Anything but a button of the alert calls the take off: a shortcut can
    /// end the alert without an answer.
    func answer(to response: NSApplication.ModalResponse) -> TakeMicrophone? {
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return choices.indices.contains(index) ? choices[index].microphone : nil
    }
}
