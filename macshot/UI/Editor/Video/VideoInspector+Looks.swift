import AppKit
import UniformTypeIdentifiers

/// The saved looks, at the top of the Background panel.
extension VideoInspectorView {

    /// The look in use, what to do with it, and what new recordings start with.
    func lookCard() -> NSView {
        let library = VideoLookPresets.standard, presets = library.all()
        let picker = VideoLookPopup { [weak self] id in
            guard let self, let preset = library.preset(id) else { return }
            self.document.applyLook(preset)
            self.rebuildSoon()
        }
        // Saved, renamed or deleted here or in another editor window.
        picker.onLibraryChange = { [weak self] in self?.rebuildSoon() }
        let refresh = { [weak self, weak picker] in
            guard let self else { return }
            let applied = self.document.appliedPreset(in: presets)
            picker?.show(presets, applied: applied, changed: applied.map(self.document.hasChangedLook(from:)) ?? false)
        }
        refresh()
        refreshers.append(refresh)
        let more = actionIcon("ellipsis.circle", L("Save and manage looks")) { [weak self] button in
            guard let self else { return }
            self.lookMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        }
        var rows: [NSView] = [inlineRow(L("Look"), picker, more)]
        if !presets.isEmpty {
            let starting = VideoLookStartPopup()
            starting.controlSize = .small
            rows.append(inlineRow(L("New recordings"), starting))
        }
        let autoZoom = InspectorSwitchRow(title: L("Auto Zoom new recordings"),
                                          subtitle: L("Place zooms automatically the first time a recording opens."),
                                          isOn: VideoEditorDocument.autoZoomsNewRecordings) { VideoEditorDocument.autoZoomsNewRecordings = $0 }
        // Settings has this switch too.
        refreshers.append { [weak autoZoom] in autoZoom?.toggle.state = VideoEditorDocument.autoZoomsNewRecordings ? .on : .off }
        rows.append(autoZoom)
        return InspectorCard(rows)
    }

    /// Everything that can be done with looks but picking one.
    func lookMenu() -> NSMenu {
        let presets = VideoLookPresets.standard.all()
        let menu = NSMenu()
        // Items without a use right now stay gray.
        menu.autoenablesItems = false
        func item(_ title: String, _ symbol: String?, enabled: Bool = true, _ run: @escaping () -> Void) -> NSMenuItem {
            let target = ClosureTarget(run)
            let item = NSMenuItem(title: title, action: #selector(ClosureTarget.run(_:)), keyEquivalent: "")
            item.target = target
            // Menu items don't retain their target.
            item.representedObject = target
            item.isEnabled = enabled
            if let symbol { item.image = VideoEditorStyle.symbol(symbol, size: 12) }
            return item
        }
        func each(_ title: String, _ symbol: String, _ run: @escaping (VideoLookPreset) -> Void) -> NSMenuItem {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            parent.image = VideoEditorStyle.symbol(symbol, size: 12)
            parent.isEnabled = !presets.isEmpty
            let choices = NSMenu()
            for preset in presets { choices.addItem(item(preset.name, nil) { run(preset) }) }
            parent.submenu = choices
            return parent
        }
        menu.addItem(item(L("Save as New Look…"), "plus") { [weak self] in self?.saveNewLook() })
        if let applied = document.appliedPreset(in: presets) {
            menu.addItem(item(String(format: L("Update “%@”"), applied.name), "arrow.triangle.2.circlepath",
                              enabled: document.hasChangedLook(from: applied)) { [weak self] in
                self?.changeLooks { try $0.document.updateLook(applied) }
            })
        }
        menu.addItem(.separator())
        menu.addItem(each(L("Rename"), "pencil") { [weak self] in self?.renameLook($0) })
        menu.addItem(each(L("Export"), "square.and.arrow.up") { [weak self] in self?.exportLook($0) })
        menu.addItem(each(L("Delete"), "trash") { [weak self] in self?.deleteLook($0) })
        menu.addItem(.separator())
        menu.addItem(item(L("Import Look…"), "square.and.arrow.down") { [weak self] in self?.importLook() })
        return menu
    }

    /// Runs a change of the saved looks and says when it failed.
    private func changeLooks(_ change: (VideoInspectorView) throws -> Void) {
        do { try change(self) } catch { reportLookFailure(error) }
    }

    private func reportLookFailure(_ error: Error) {
        controller?.showStatus((error as? VideoLookError)?.message ?? error.localizedDescription, isError: true)
    }

    // MARK: Sheets

    private func saveNewLook() {
        askForLookName(L("Save Look"), note: L("Keeps the background, frame, pointer, click sound, zoom, keystroke, camera and caption settings for other videos."),
                       button: L("Save")) { [weak self] name in
            guard let self else { return }
            guard let clean = VideoLookPresets.cleanName(name) else { throw VideoLookError.noName }
            guard let old = VideoLookPresets.standard.preset(named: clean) else { return try self.document.saveLook(named: clean) }
            self.confirmLook(String(format: L("Replace “%@”?"), old.name), L("The saved look with this name gets the settings of this video."),
                             button: L("Replace")) { try $0.document.saveLook(named: clean) }
        }
    }

    private func renameLook(_ preset: VideoLookPreset) {
        askForLookName(String(format: L("Rename “%@”"), preset.name), button: L("Rename"), name: preset.name) { name in
            try VideoLookPresets.standard.rename(preset.id, to: name)
        }
    }

    private func deleteLook(_ preset: VideoLookPreset) {
        confirmLook(String(format: L("Delete “%@”?"), preset.name), L("Videos that use this look keep it."),
                    button: L("Delete")) { _ in try VideoLookPresets.standard.delete(preset.id) }
    }

    /// Asks for a name until there is one that works, or none is wanted.
    private func askForLookName(_ title: String, note: String = "", button: String, name: String = "",
                                use: @escaping (String) throws -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = note
        let field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.placeholderString = L("Name")
        field.setAccessibilityLabel(L("Name"))
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            // The next sheet can only come once this one is gone.
            DispatchQueue.main.async {
                do { try use(field.stringValue) } catch let error as VideoLookError {
                    self?.askForLookName(title, note: error.message, button: button, name: field.stringValue, use: use)
                } catch { self?.reportLookFailure(error) }
            }
        }
    }

    private func confirmLook(_ title: String, _ note: String, button: String,
                             then change: @escaping (VideoInspectorView) throws -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = note
        alert.alertStyle = .warning
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: L("Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.changeLooks(change) }
        }
    }

    // MARK: Files

    private static let lookContentType = UTType(filenameExtension: VideoLookFile.fileExtension)

    private func exportLook(_ preset: VideoLookPreset) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.lookContentType ?? .json]
        panel.nameFieldStringValue = FilenameSanitizer.sanitize(preset.name) + "." + VideoLookFile.fileExtension
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.writeLook(preset, to: url)
        }
    }

    /// Reading and encoding a large picture would hold up the window.
    func writeLook(_ preset: VideoLookPreset, to url: URL) {
        let picture = VideoLookPresets.standard.pictureURL(of: preset)
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try VideoLookFile(name: preset.name, look: preset.look, picture: picture).encoded().write(to: url, options: .atomic)
                }.value
                self?.controller?.showStatus(String(format: L("Saved to %@"), url.lastPathComponent))
            } catch {
                self?.controller?.showStatus(L("Save failed") + ": " + error.localizedDescription, isError: true)
            }
        }
    }

    private func importLook() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.lookContentType, .json].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.readLook(from: url)
        }
    }

    func readLook(from url: URL) {
        Task { [weak self] in
            do {
                let file = try await Task.detached(priority: .userInitiated) { try VideoLookFile.read(url) }.value
                let preset = try VideoLookPresets.standard.add(file, fallbackName: url.deletingPathExtension().lastPathComponent)
                self?.controller?.showStatus(String(format: L("Imported “%@”. Choose it from the Look menu."), preset.name))
            } catch { self?.reportLookFailure(error) }
        }
    }
}
