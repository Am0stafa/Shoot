import AppKit
import Quartz

/// The Recordings window: every take in the recordings folder, to find, open,
/// name, join and tidy up.
@MainActor
final class RecordingsWindowController: NSObject, NSWindowDelegate, NSMenuItemValidation {
    private static var current: RecordingsWindowController?

    /// Opens the window, or brings it forward.
    static func show() {
        let controller = current ?? RecordingsWindowController(library: RecordingLibrary())
        current = controller
        controller.open()
    }

    let window: RecordingsWindow
    let view: RecordingsView
    private let library: RecordingLibrary
    private let loader: TakeFactsLoader
    private var search = TakeSearch("")
    /// What Quick Look shows for this window, nil while it doesn't.
    private var previewed: URL?
    private var joinSheet: JoinTakesSheet?
    /// Shows a question or a message, opens a movie and moves to the Trash.
    /// Tests answer in their place.
    lazy var present: (NSAlert, @escaping (NSApplication.ModalResponse) -> Void) -> Void = { [weak self] alert, answer in
        guard let window = self?.window else { return }
        alert.beginSheetModal(for: window, completionHandler: answer)
    }
    var openEditor: (URL) -> Void = { VideoEditorWindowController.open(url: $0, deleteOnClose: false) }
    var trash: TakeRemoval.Trash?
    /// A take that was just made, to be selected once it is listed.
    private var awaited: String?

    init(library: RecordingLibrary, loader: TakeFactsLoader? = nil) {
        self.library = library
        let loader = loader ?? TakeFactsLoader()
        self.loader = loader
        view = RecordingsView(loader: loader)
        window = RecordingsWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()
        window.title = L("Recordings")
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: view.smallestWidth, height: 330)
        window.delegate = self
        window.onFind = { [weak self] in
            guard let self else { return }
            self.window.makeFirstResponder(self.view.searchField)
        }
        window.initialFirstResponder = view.grid
        window.previewController = self
        window.onPreview = { [weak self] isOn in self?.previewed = isOn ? self?.movieToPreview : nil }
        window.autorecalculatesKeyViewLoop = true
        connect()
        library.onChange = { [weak self] in self?.update() }
        for change in [.NSCalendarDayChanged, .toolbarColorsDidChange] as [Notification.Name] {
            NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: change, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(recordingDidEnd), name: RecordingSessionStore.recordingDidEnd, object: nil)
    }

    /// A day can end on any thread.
    @objc private nonisolated func redraw() { DispatchQueue.main.async { [weak self] in self?.view.redraw() } }

    /// The folder alone may not tell: a full disk takes no more changes.
    @objc private nonisolated func recordingDidEnd() { DispatchQueue.main.async { [weak self] in self?.library.refresh() } }

    private func connect() {
        view.onSelect = { [weak self] in self?.updateActions() }
        view.onSearch = { [weak self] in
            guard let self else { return }
            self.search = TakeSearch(self.view.searchField.stringValue, locale: RecordingTexts.locale)
            self.update(animated: false)
        }
        view.grid.onOpen = { [weak self] in self?.openSelected(nil) }
        view.grid.onPreview = { [weak self] in self?.togglePreview(nil) }
        view.grid.onDelete = { [weak self] in self?.moveSelectedToTrash(alwaysAsks: true) }
        view.grid.onRename = { [weak self] in self?.renameSelected(nil) }
        view.grid.menuForSelection = { [weak self] in self?.menu() }
        for (button, action) in [(view.openButton, #selector(openSelected(_:))), (view.trashButton, #selector(trashSelected(_:))),
                                 (view.joinButton, #selector(joinSelected(_:))), (view.moreButton, #selector(showMenu(_:)))] {
            button.target = self
            button.action = action
        }
    }

    private func open() {
        if window.frameAutosaveName.isEmpty {
            window.center()
            window.setFrameAutosaveName("RecordingsWindow")
        }
        library.start()
        // Every time, not only for a new window (DockPresence).
        NSApp.setActivationPolicy(.regular)
        window.bringEditorForward()
        update()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        library.refresh()
        // Asks again for pictures that could not be made, such as on a full disk.
        view.redraw()
    }

    func windowWillClose(_ notification: Notification) {
        library.stop()
        if previewed != nil, QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) }
        if Self.current === self { Self.current = nil }
        (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
    }

    // MARK: What is shown

    private var shown: [RecordedTake] { library.takes.filter { search.matches(name: RecordingTexts.name(of: $0), date: $0.createdAt) } }
    private var selected: [RecordedTake] { view.selectedIDs.compactMap(library.take) }

    private func update(animated: Bool = true) {
        let shown = shown
        view.show(shown, summary: summary(shown), message: message(shown), animated: animated)
        if let awaited, shown.contains(where: { $0.id == awaited }) {
            self.awaited = nil
            view.select([awaited], scrolls: true)
        }
        updateActions()
    }

    private func summary(_ shown: [RecordedTake]) -> String {
        guard library.isLoaded, !library.takes.isEmpty else { return "" }
        guard search.isEmpty else {
            return String(format: L("%1$d of %2$@"), shown.count, RecordingTexts.count(library.takes.count))
        }
        return RecordingTexts.count(shown.count) + "  ·  " + RecordingTexts.bytes(library.byteCount)
    }

    private func message(_ shown: [RecordedTake]) -> String? {
        guard library.isLoaded, shown.isEmpty else { return nil }
        if let problem = library.problem { return String(format: L("The recordings folder can't be read: %@"), problem.localizedDescription) }
        return library.takes.isEmpty ? L("No recordings yet") : L("No recording with that name or date")
    }

    private func updateActions() {
        let takes = selected
        view.openButton.isEnabled = takes.contains(where: \.canOpen)
        view.trashButton.isEnabled = !takes.isEmpty
        view.joinButton.isEnabled = takes.count > 1
        view.moreButton.isEnabled = !takes.isEmpty
        view.setSelectionText(selectionText(takes))
        updatePreview()
    }

    private func selectionText(_ takes: [RecordedTake]) -> String {
        guard !takes.isEmpty else { return view.count > 1 ? L("Select several recordings to join them.") : "" }
        var parts = [takes.count == 1 ? RecordingTexts.name(of: takes[0]) : String(format: L("%d selected"), takes.count)]
        let facts = takes.compactMap(loader.facts(of:))
        if facts.count == takes.count { parts.append(RecordingTexts.length(facts.reduce(0) { $0 + $1.duration })) }
        parts.append(RecordingTexts.bytes(takes.reduce(0) { $0 + $1.byteCount }))
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Menu

    @objc private func showMenu(_ sender: NSButton) {
        menu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY + 6 : -6), in: sender)
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ symbol: String) {
            menu.addItem(ImageContextMenu.item(title: title, symbolName: symbol, action: action, target: self))
        }
        add(L("Open"), #selector(openSelected(_:)), "film")
        add(L("Quick Look"), #selector(togglePreview(_:)), "eye")
        add(L("Show in Finder"), #selector(revealSelected(_:)), "folder")
        menu.addItem(.separator())
        add(L("Rename..."), #selector(renameSelected(_:)), "pencil")
        add(L("Join into One..."), #selector(joinSelected(_:)), "arrow.triangle.merge")
        menu.addItem(.separator())
        add(L("Move to Trash"), #selector(trashSelected(_:)), "trash")
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let takes = selected
        switch item.action {
        case #selector(openSelected(_:)), #selector(togglePreview(_:)): return takes.contains(where: \.canOpen)
        case #selector(renameSelected(_:)): return takes.count == 1
        case #selector(joinSelected(_:)): return takes.count > 1
        default: return !takes.isEmpty
        }
    }

    // MARK: Open, show, preview

    @objc private func openSelected(_ sender: Any?) {
        let takes = selected.filter(\.canOpen)
        guard !takes.isEmpty else { return NSSound.beep() }
        // Each gets an editor of its own.
        guard takes.count <= 5 else {
            return ask(String(format: L("Open %d recordings?"), takes.count), L("Each one opens in a window of its own."), action: L("Open")) { [weak self] in
                self?.open(takes)
            }
        }
        open(takes)
    }

    private func open(_ takes: [RecordedTake]) {
        guard takes.contains(where: { $0.state == .doubtful }) else { return takes.forEach(openInEditor) }
        let isOne = takes.count == 1
        ask(isOne ? String(format: L("Open \"%@\"?"), RecordingTexts.name(of: takes[0])) : String(format: L("Open %d recordings?"), takes.count),
            isOne ? L("It may be damaged: its recording was cut off, or macshot quit while reading it. If macshot quits again when you open it, use another player. Show in Finder leads to the file.")
                : L("Some of them may be damaged: their recording was cut off, or macshot quit while reading them. If macshot quits again when you open them, use another player. Show in Finder leads to the files."),
            action: L("Open")) { [weak self] in takes.forEach { self?.openInEditor($0) } }
    }

    private func openInEditor(_ take: RecordedTake) {
        guard let movie = take.movieToOpen else { return }
        RecoveredRecordingsNotice.takeWasOpened(take.folder)
        openEditor(movie)
    }

    @objc private func revealSelected(_ sender: Any?) {
        let takes = selected
        guard !takes.isEmpty else { return }
        // Several are shown in one window: the folder they are all in.
        NSWorkspace.shared.activateFileViewerSelecting(takes.count == 1 ? [takes[0].movieToOpen ?? takes[0].folder] : takes.map(\.folder))
    }

    @objc private func togglePreview(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible { return panel.orderOut(nil) }
        guard movieToPreview != nil else { return NSSound.beep() }
        panel.makeKeyAndOrderFront(nil)
    }

    private var movieToPreview: URL? { selected.first(where: \.canOpen)?.movieToOpen }

    /// As in Finder, an open preview shows what is selected. It closes when
    /// there is nothing left to show, such as after a move to the Trash.
    private func updatePreview() {
        guard previewed != nil else { return }
        // A click deselects one take first, and then selects the other.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.previewed != nil, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else { return }
            guard let movie = self.movieToPreview else { return panel.orderOut(nil) }
            guard movie != self.previewed else { return }
            self.previewed = movie
            panel.reloadData()
        }
    }

    // MARK: Rename

    @objc private func renameSelected(_ sender: Any?) {
        guard let take = selected.first, selected.count == 1 else { return NSSound.beep() }
        let before = RecordingTexts.name(of: take), field = NSTextField(string: before)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(L("Name"))
        let alert = NSAlert()
        alert.messageText = L("Rename Recording")
        alert.informativeText = L("macshot suggests this name when you export. The recording's files keep their names. Leave it empty to go back to the file's name.")
        alert.accessoryView = field
        alert.addButton(withTitle: L("Rename"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        present(alert) { [weak self] response in
            // Left as it was, it is no name the user gave: the clean-up spares
            // takes with one.
            guard response == .alertFirstButtonReturn, field.stringValue != before else { return }
            self?.rename(take, to: field.stringValue)
        }
    }

    private func rename(_ take: RecordedTake, to name: String) {
        do {
            try RecordingSessionStore.setName(name, in: take.folder)
            VideoEditorWindowController.takeWasRenamed(in: take.folder)
        } catch {
            tell(L("The recording was not renamed"), error.localizedDescription)
        }
        library.refresh()
    }

    // MARK: Trash

    @objc private func trashSelected(_ sender: Any?) { moveSelectedToTrash(alwaysAsks: false) }

    private func moveSelectedToTrash(alwaysAsks: Bool) {
        let takes = selected
        guard !takes.isEmpty else { return NSSound.beep() }
        // Said before the question, not after the answer.
        if takes.count == 1, let use = TakeRemoval.use(of: takes[0].folder) { return tellNotMoved([(takes[0], RecordingTexts.reason(use))]) }
        guard let question = TrashQuestion(takes, isOnClipboard: { ClipboardFile.isIn($0.folder) }, alwaysAsks: alwaysAsks) else { return moveToTrash(takes) }
        ask(question.title, question.details, action: L("Move to Trash")) { [weak self] in self?.moveToTrash(takes) }
    }

    private func moveToTrash(_ takes: [RecordedTake]) {
        var left: [(RecordedTake, String)] = []
        for take in takes {
            do { try TakeRemoval.moveToTrash(take.folder, root: library.root, trash: trash) }
            catch let error as TakeRemoval.InUse { left.append((take, RecordingTexts.reason(error.use))) }
            catch { left.append((take, error.localizedDescription)) }
        }
        library.refresh()
        tellNotMoved(left)
    }

    private func tellNotMoved(_ takes: [(take: RecordedTake, reason: String)]) {
        guard let first = takes.first else { return }
        if takes.count == 1 {
            tell(String(format: L("\"%@\" was not moved to the Trash"), RecordingTexts.name(of: first.take)), first.reason)
        } else {
            tell(String(format: L("%d recordings were not moved to the Trash"), takes.count), list(takes))
        }
    }

    /// Takes with what is the matter with them, a line for each. A sheet has
    /// no room for hundreds.
    private func list(_ takes: [(take: RecordedTake, reason: String)]) -> String {
        let lines = takes.prefix(6).map { RecordingTexts.name(of: $0.take) + ": " + $0.reason }
        return (lines + (takes.count > lines.count ? ["…"] : [])).joined(separator: "\n")
    }

    // MARK: Join

    @objc private func joinSelected(_ sender: Any?) {
        let takes = selected
        guard takes.count > 1 else { return NSSound.beep() }
        // Joining reads their movies, so each has to be one that is known to open.
        let left = takes.compactMap { take in
            RecordingTexts.problem(of: take, movieFailed: loader.hasFailed(take)).map { (take: take, reason: $0) }
        }
        guard left.isEmpty else { return tell(L("These recordings can't be joined"), list(left)) }
        let sheet = JoinTakesSheet(takes.map { .init(take: $0, facts: loader.facts(of: $0)) }) { [weak self] ordered in
            self?.joinSheet = nil
            if let ordered { self?.join(ordered) }
        }
        joinSheet = sheet
        sheet.begin(on: window)
        // Those the user never scrolled to: their length and size are told, too.
        for take in takes where loader.facts(of: take)?.picture == nil {
            loader.load(take) { [weak sheet] in sheet?.learn($0, about: take) }
        }
    }

    private func join(_ takes: [RecordedTake]) {
        let job = TakeJoinJob.start(takes, root: library.root) { [weak self] result in
            let app = NSApp.delegate as? AppDelegate
            switch result {
            case .success(let folder):
                // The window may have been closed, and opened again, meanwhile.
                guard let controller = [self, Self.current].compactMap({ $0 }).first(where: \.window.isVisible) else {
                    app?.showNoticeToast { String(format: L("Joined %@ into one. It is in the list of recordings."), RecordingTexts.count(takes.count)) }
                    return
                }
                controller.reveal(folder)
            case .failure(let error) where error is CancellationError:
                app?.showNoticeToast { L("Joining was cancelled. The recordings are unchanged.") }
            case .failure(let error):
                app?.showFailureToast(TakeJoinJob.message(for: error, joining: takes))
            }
        }
        if let job { MediaExportProgressController.show(for: job, above: window) }
    }

    /// Selects a take that was just made, as soon as it is listed.
    func reveal(_ folder: URL) {
        // Whatever was searched for, this is what the user wants to see.
        view.searchField.stringValue = ""
        search = TakeSearch("")
        awaited = folder.lastPathComponent
        // It may be listed already: the folder is watched.
        update()
        library.refresh()
    }

    // MARK: Questions

    private func ask(_ title: String, _ details: String, action: String, then: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: L("Cancel"))
        present(alert) { if $0 == .alertFirstButtonReturn { then() } }
    }

    private func tell(_ title: String, _ details: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        present(alert) { _ in }
    }
}

/// What to ask before takes go to the Trash. A single plain take goes without
/// a question: it can be put back.
@MainActor
struct TrashQuestion: Equatable {
    let title: String
    let details: String

    init?(_ takes: [RecordedTake], isOnClipboard: (RecordedTake) -> Bool, alwaysAsks: Bool) {
        let edited = takes.filter(\.hasEdits).count, copied = takes.contains(where: isOnClipboard)
        guard alwaysAsks || takes.count > 1 || edited > 0 || copied else { return nil }
        title = takes.count == 1 ? String(format: L("Move \"%@\" to the Trash?"), RecordingTexts.name(of: takes[0]))
            : String(format: L("Move %d recordings to the Trash?"), takes.count)
        var details: [String] = []
        if takes.count == 1, edited == 1 {
            details.append(L("Its edits go with it."))
        } else if edited > 0 {
            details.append(edited == 1 ? L("One of them was edited. Its edits go with it.") : String(format: L("%d of them were edited. Their edits go with them."), edited))
        }
        if copied { details.append(L("The video you copied can't be pasted afterwards.")) }
        details.append(takes.count == 1 ? L("You can put it back from the Trash.") : L("You can put them back from the Trash."))
        self.details = details.joined(separator: " ")
    }
}

/// ⌘F goes to the search field, whatever has the keyboard. Quick Look finds
/// out here who knows what to show.
final class RecordingsWindow: NSWindow {
    var onFind: () -> Void = {}
    weak var previewController: (any QLPreviewPanelDataSource & QLPreviewPanelDelegate)?
    /// Quick Look turned to this window, or it was closed or left it.
    var onPreview: (Bool) -> Void = { _ in }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachedSheet == nil, KeyboardShortcutMatcher.matches(event, character: "f", modifiers: .command) {
            onFind()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Escape, with the keyboard on a button.
    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewController != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        onPreview(true)
        panel.dataSource = previewController
        panel.delegate = previewController
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        onPreview(false)
    }
}

// MARK: - Quick Look

extension RecordingsWindowController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewed == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { previewed as NSURL? }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        view.selectedIDs.first.flatMap(view.frameOnScreen(of:)) ?? .zero
    }

    /// The arrows go on selecting while the preview has the keyboard.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, (123...126).contains(event.keyCode) else { return false }
        view.grid.keyDown(with: event)
        return true
    }
}
