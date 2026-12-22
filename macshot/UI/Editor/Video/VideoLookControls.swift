import AppKit

/// The saved looks, with the one this video has selected. A look changed since
/// says so, and picking it again brings the saved one back.
final class VideoLookPopup: NSPopUpButton {
    var onLibraryChange: (() -> Void)?
    private var shown: String?
    private let pick: (UUID) -> Void

    init(pick: @escaping (UUID) -> Void) {
        self.pick = pick
        super.init(frame: .zero, pullsDown: false)
        controlSize = .small
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(L("Look"))
        target = self
        action = #selector(picked)
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged), name: .videoLooksDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ presets: [VideoLookPreset], applied: VideoLookPreset?, changed: Bool) {
        let state = (applied?.id.uuidString ?? "") + (changed ? "*" : "")
        guard state != shown else { return }
        shown = state
        menu?.removeAllItems()
        if presets.isEmpty {
            addLook(L("No saved looks"), nil)
        } else if applied == nil || changed {
            addLook(applied.map { String(format: L("%@ (changed)"), $0.name) } ?? L("Custom"), nil)
            menu?.addItem(.separator())
        }
        for preset in presets { addLook(preset.name, preset.id) }
        isEnabled = !presets.isEmpty
        selectLook(changed ? nil : applied?.id)
    }

    @objc private func picked() { if let id = selectedLook { pick(id) } }
    @objc private func libraryChanged() { onLibraryChange?() }
}

/// The look new recordings start with: the one used last, or a saved one.
final class VideoLookStartPopup: NSPopUpButton {
    init() {
        super.init(frame: .zero, pullsDown: false)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(L("Look of new recordings"))
        target = self
        action = #selector(picked)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        let library = VideoLookPresets.standard
        menu?.removeAllItems()
        addLook(L("Last used look"), nil)
        for preset in library.all() { addLook(preset.name, preset.id) }
        selectLook(library.starting?.id)
    }

    @objc private func picked() { VideoLookPresets.standard.starting = VideoLookPresets.standard.preset(selectedLook) }
}

private extension NSPopUpButton {
    /// `addItem(withTitle:)` would drop another item of the same name.
    func addLook(_ title: String, _ id: UUID?) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = id
        menu?.addItem(item)
    }

    /// The first item stands for no look, or for one that isn't saved.
    func selectLook(_ id: UUID?) {
        selectItem(at: id.flatMap { id in itemArray.firstIndex { $0.representedObject as? UUID == id } } ?? 0)
    }

    var selectedLook: UUID? { selectedItem?.representedObject as? UUID }
}
