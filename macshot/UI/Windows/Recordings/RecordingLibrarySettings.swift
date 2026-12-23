import AppKit

/// The controls of the Settings window for the recordings macshot keeps
/// (Recording tab): the window that lists them, and the optional clean-up.
/// Settings places them; they read and write their own keys.
@MainActor
final class RecordingLibrarySettings: NSObject {
    /// Asks before recordings are moved, and gets whether to go on.
    typealias Question = (_ title: String, _ details: String, _ answer: @escaping (Bool) -> Void) -> Void

    let libraryButton = NSButton(title: L("Recordings..."), target: nil, action: nil)
    let cleanupCheckbox = NSButton(checkboxWithTitle: L("Move old recordings to the Trash"), target: nil, action: nil)
    let daysPopup = NSPopUpButton()
    let editedCheckbox = NSButton(checkboxWithTitle: L("Also move recordings with edits"), target: nil, action: nil)
    /// What the clean-up would move at this moment.
    let statusLabel = NSTextField(wrappingLabelWithString: "")

    private let runner: RecordingCleanupRunner
    private let defaults: UserDefaults
    private let question: Question?

    init(runner: RecordingCleanupRunner? = nil, defaults: UserDefaults = .standard, question: Question? = nil) {
        self.runner = runner ?? .shared
        self.defaults = defaults
        self.question = question
        super.init()
        libraryButton.bezelStyle = .rounded
        (libraryButton.target, libraryButton.action) = (self, #selector(showLibrary))
        for days in RecordingCleanup.Settings.dayChoices {
            daysPopup.addItem(withTitle: Self.title(forDays: days))
            daysPopup.lastItem?.tag = days
        }
        for control in [cleanupCheckbox, daysPopup, editedCheckbox] as [NSControl] {
            (control.target, control.action) = (self, #selector(changed))
        }
        show(.stored(in: defaults))
    }

    static func title(forDays days: Int) -> String { String(format: L("%d days"), days) }

    var libraryNote: String { L("Every recording is kept here, also after you save or copy it.") }

    var cleanupNote: String {
        L("macshot looks once a day. Old recordings only go to the Trash, nothing is deleted. Recordings you named, recordings that were cut off and recordings in use always stay. The days count from the last edit.")
            + " " + L("A recording that was moved this way stays after you put it back.")
    }

    /// Shows what is stored, and what it would move now.
    func load() {
        show(.stored(in: defaults))
        Task { await updateStatus() }
    }

    private func show(_ settings: RecordingCleanup.Settings) {
        cleanupCheckbox.state = settings.isOn ? .on : .off
        editedCheckbox.state = settings.includesEdited ? .on : .off
        // A number of days that isn't on the menu, written by hand.
        if daysPopup.indexOfItem(withTag: settings.days) < 0 {
            daysPopup.addItem(withTitle: Self.title(forDays: settings.days))
            daysPopup.lastItem?.tag = settings.days
        }
        daysPopup.selectItem(withTag: settings.days)
    }

    /// What the controls say.
    private var chosen: RecordingCleanup.Settings {
        .init(isOn: cleanupCheckbox.state == .on, days: daysPopup.selectedTag(), includesEdited: editedCheckbox.state == .on)
    }

    @objc private func showLibrary() { RecordingsWindowController.show() }

    @objc private func changed() { Task { await apply() } }

    /// Stores what the controls say. When that moves recordings right away, it
    /// asks first, and Cancel puts the controls back.
    func apply() async {
        let settings = chosen
        guard settings.isOn else {
            settings.store(in: defaults)
            return await updateStatus()
        }
        let takes = await runner.preview(settings)
        // Changed again meanwhile: that change asks for itself.
        guard settings == chosen else { return }
        if !takes.isEmpty, !(await confirm(takes, settings)) {
            show(.stored(in: defaults))
            return await updateStatus()
        }
        settings.store(in: defaults)
        await runner.run()
        await updateStatus()
    }

    private func confirm(_ takes: [RecordedTake], _ settings: RecordingCleanup.Settings) async -> Bool {
        let title = String(format: L("Move %@ to the Trash now?"), RecordingTexts.count(takes.count))
        let details = String(format: L("Older than %1$@, %2$@. macshot will also move other recordings once they are that old. You can put them back from the Trash."),
                             Self.title(forDays: settings.days), RecordingTexts.bytes(takes.reduce(0) { $0 + $1.byteCount }))
        return await withCheckedContinuation { continuation in
            (question ?? ask)(title, details) { continuation.resume(returning: $0) }
        }
    }

    private func ask(_ title: String, _ details: String, _ answer: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        alert.addButton(withTitle: L("Move to Trash"))
        alert.addButton(withTitle: L("Cancel"))
        guard let window = cleanupCheckbox.window else { return answer(false) }
        alert.beginSheetModal(for: window) { answer($0 == .alertFirstButtonReturn) }
    }

    private func updateStatus() async {
        var settings = chosen
        settings.isOn = true
        let takes = await runner.preview(settings)
        statusLabel.stringValue = takes.isEmpty ? L("No recording is old enough to be moved now.")
            : String(format: L("Old enough to be moved now: %1$@, %2$@"), RecordingTexts.count(takes.count),
                     RecordingTexts.bytes(takes.reduce(0) { $0 + $1.byteCount }))
    }
}

extension RecordingTexts {
    /// What a clean-up did, for its notice.
    static func cleanup(_ outcome: RecordingCleanup.Outcome) -> String {
        var parts: [String] = []
        if outcome.moved > 0 {
            parts.append(String(format: L("Old recordings moved to the Trash: %1$d (%2$@)"), outcome.moved, bytes(outcome.byteCount)))
        }
        if outcome.failed > 0 {
            parts.append(String(format: L("Old recordings that could not be moved to the Trash: %1$d. %2$@"), outcome.failed, outcome.problem ?? ""))
        }
        return parts.joined(separator: "\n")
    }
}
