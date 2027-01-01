import AppKit

/// The captions as text, in the Captions panel. Picking one goes there; its
/// words can be changed in place, and captions split, joined, deleted, found
/// and replaced. While speech is being recognized it shows what came so far.
final class CaptionListView: NSView {
    /// What the list needs from its window.
    struct Host {
        /// Shows the moment a caption is on screen.
        var goTo: (VideoCaptionSegment) -> Void = { _ in }
        /// The moment of the recording that is in the picture.
        var playhead: () -> CaptionMoment = { CaptionMoment(source: 0) }
        var isPlaying: () -> Bool = { false }
        /// Says what was done.
        var say: (String) -> Void = { _ in }
    }

    private let document: VideoEditorDocument
    private let host: Host

    /// The project's captions, in the order they are seen.
    private(set) var captions: [VideoCaptionSegment] = []
    /// What is recognized so far, while that goes on. It can't be edited yet.
    private(set) var partial: [VideoCaptionSegment]?
    private var rows: [VideoCaptionSegment] { partial ?? captions }

    private var shownRevision: UInt64?
    private var shownSelection: VideoSelection?
    private var isSyncing = false
    /// The caption the playhead is in.
    private var spoken: UUID?

    private let search = NSSearchField()
    private let count = VideoEditorStyle.label("", size: 11, color: VideoEditorStyle.textSecondary)
    private let replacement = NSTextField()
    private let table = CaptionTableView()
    private let scroll = CaptionListScrollView()
    private var tools: [VideoIconButton] = []
    private var steps: [VideoIconButton] = []
    private var searchRow = NSStackView()
    private var replaceRow = NSStackView()
    private var listHeight: NSLayoutConstraint!

    init(document: VideoEditorDocument, host: Host) {
        self.document = document
        self.host = host
        // The divider beside the panel takes one point of it.
        super.init(frame: NSRect(x: 0, y: 0, width: VideoInspectorView.panelWidth - 33, height: 300))
        translatesAutoresizingMaskIntoConstraints = false
        build()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Views

    private func build() {
        let split = tool("square.split.1x2", L("Split caption"), #selector(splitSelected))
        let join = tool("arrow.triangle.merge", L("Join with next caption"), #selector(joinSelected))
        let remove = tool("trash", L("Delete caption"), #selector(deleteSelected))
        tools = [split, join, remove]
        let header = NSStackView(views: [InspectorSectionHeader(L("Captions")), NSView()] + tools)
        header.spacing = 2

        search.placeholderString = L("Find")
        search.setAccessibilityLabel(L("Find"))
        search.controlSize = .small
        search.font = VideoEditorStyle.font(11.5)
        search.sendsSearchStringImmediately = true
        search.delegate = self
        search.target = self
        search.action = #selector(searched)
        steps = [tool("chevron.up", L("Previous match"), #selector(previousMatch)), tool("chevron.down", L("Next match"), #selector(nextMatch))]
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        searchRow = NSStackView(views: [search, count] + steps)
        searchRow.spacing = 4

        replacement.placeholderString = L("Replace with")
        replacement.setAccessibilityLabel(L("Replace with"))
        replacement.controlSize = .small
        replacement.font = VideoEditorStyle.font(11.5)
        replacement.usesSingleLineMode = true
        replacement.lineBreakMode = .byTruncatingTail
        replacement.delegate = self
        replacement.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        replacement.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        replaceRow = NSStackView(views: [replacement, push(L("Replace"), #selector(replaceMatch)), push(L("Replace all"), #selector(replaceAll))])
        replaceRow.spacing = 6

        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.allowsTypeSelect = false
        table.focusRingType = .none
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("caption"))
        column.width = bounds.width
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.onClickSelected = { [weak self] row, place in self?.clickedSelected(row, at: place) }
        table.onReturn = { [weak self] in self?.editSelected() }
        table.onDelete = { [weak self] in self?.deleteSelected() }
        table.menuForRow = { [weak self] row in self?.menu(forRow: row) }
        table.setAccessibilityLabel(L("Captions"))

        scroll.documentView = table
        scroll.backgroundColor = NSColor(white: 1, alpha: 0.045)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 10
        scroll.layer?.masksToBounds = true

        let stack = NSStackView(views: [header, searchRow, replaceRow, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 120)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            listHeight,
        ])
        for view in stack.arrangedSubviews { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        replaceRow.isHidden = true
    }

    private func tool(_ symbol: String, _ name: String, _ action: Selector) -> VideoIconButton {
        let button = VideoIconButton(symbol: symbol, size: 12, tooltip: name, target: self, action: action)
        // A click must not end typing: a caption is split at the cursor.
        button.refusesFirstResponder = true
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }

    private func push(_ title: String, _ action: Selector) -> VideoPillButton {
        let button = VideoPillButton(title: title, target: self, action: action)
        button.refusesFirstResponder = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    // MARK: Keeping up

    /// Catches up with the project, the selection and the playhead.
    func refresh() {
        if shownRevision != document.revision {
            shownRevision = document.revision
            showCaptions()
        }
        showSelection()
        showPlayhead()
        fit()
    }

    /// Shows what is recognized so far, or the project's captions again. Until
    /// something was heard, those are what it shows, but nothing can be edited.
    func show(partial captions: [VideoCaptionSegment]?) {
        guard captions != partial else { return }
        finishEditing()
        let isNews = captions.map { $0 != self.captions } ?? false
        let followed = partial == nil || partial == self.captions || scroll.contentView.bounds.maxY >= table.frame.height - 30
        partial = captions
        table.reloadData()
        fit()
        searchRow.isHidden = captions != nil
        updateTools()
        showMatches()
        if captions == nil {
            showSelection(again: true)
        } else if isNews, followed, table.numberOfRows > 0 {
            // New words come in at the end.
            table.scrollRowToVisible(table.numberOfRows - 1)
        }
    }

    private func showCaptions() {
        let old = captions
        captions = document.project.captions.sorted { $0.start < $1.start }
        guard partial == nil else { return }
        guard captions != old else { return updateRows() }
        findMatches()
        if captions.map(\.id) == old.map(\.id) {
            updateRows()
            let changed = IndexSet(captions.indices.filter { captions[$0].text != old[$0].text })
            if !changed.isEmpty { remeasure(changed) }
        } else {
            finishEditing()
            table.reloadData()
            showSelection(again: true)
        }
        fit()
    }

    /// Edits change when the video shows a caption, and a search which words are marked.
    private func updateRows() {
        table.enumerateAvailableRowViews { [weak self] view, row in
            guard let self, let cell = view.view(atColumn: 0) as? CaptionCell, self.rows.indices.contains(row) else { return }
            self.fill(cell, row: row)
        }
    }

    private func remeasure(_ rows: IndexSet) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: rows)
        }
    }

    private func showSelection(again: Bool = false) {
        guard partial == nil, again || shownSelection != document.selection else { return }
        shownSelection = document.selection
        var row: Int?
        if case .caption(let id) = document.selection { row = captions.firstIndex { $0.id == id } }
        isSyncing = true
        if let row {
            if table.selectedRow != row { table.selectRowIndexes([row], byExtendingSelection: false) }
            table.scrollRowToVisible(row)
        } else if table.selectedRow >= 0 {
            table.deselectAll(nil)
        }
        isSyncing = false
        updateTools()
    }

    private func showPlayhead() {
        guard partial == nil else { return }
        let moment = host.playhead()
        let row = captions.lastIndex { $0.start <= moment && moment < $0.end }
        let id = row.map { captions[$0].id }
        guard id != spoken else { return }
        spoken = id
        updateRows()
        if let row, host.isPlaying(), editing == nil, !isUnderMouse { table.scrollRowToVisible(row) }
    }

    private var isUnderMouse: Bool {
        guard let window else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// As tall as its captions, up to half of the panel, or 240 points. In a small
    /// window it ends where the panel does, or the newest caption would come in
    /// out of sight.
    private func fit() {
        guard let panel = superview?.enclosingScrollView?.contentView.bounds.height else { return }
        // While captions are made, how far they are stands above the list.
        let count = table.numberOfRows, room = max(min(240, panel - 110), panel / 2, 120)
        let height = min(count > 0 ? table.rect(ofRow: count - 1).maxY : 0, room.rounded())
        if listHeight.constant != height { listHeight.constant = height }
    }

    /// The panel is built anew now and then, and puts the list back.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        fit()
    }

    private func updateTools() {
        let row = partial == nil ? table.selectedRow : -1
        for tool in tools { tool.isEnabled = captions.indices.contains(row) }
        tools[1].isEnabled = captions.indices.contains(row) && row + 1 < captions.count
    }

    // MARK: Picking

    private var selectedRow: Int? { partial == nil && captions.indices.contains(table.selectedRow) ? table.selectedRow : nil }

    /// Selects a caption, as a click on it does.
    private func pick(_ row: Int, goes: Bool = true) {
        guard captions.indices.contains(row) else { return }
        isSyncing = !goes
        table.selectRowIndexes([row], byExtendingSelection: false)
        isSyncing = false
        table.scrollRowToVisible(row)
        if !goes { select(row) }
    }

    private func select(_ row: Int) {
        shownSelection = .caption(captions[row].id)
        document.select(shownSelection)
        updateTools()
    }

    private func clickedSelected(_ row: Int, at place: NSPoint) {
        guard partial == nil, captions.indices.contains(row) else { return }
        // It can have been picked on the timeline, or the video moved on since.
        if spoken != captions[row].id { host.goTo(captions[row]) }
        edit(row, at: place)
    }

    // MARK: Typing

    private struct Editing {
        /// The caption as it was before: a word that is typed over keeps the
        /// time it had, however it was deleted first.
        let before: VideoCaptionSegment
        let cell: CaptionCell
    }

    private var editing: Editing?
    /// Ends the undo step: what is typed in one go is one.
    private var endOfStep: DispatchWorkItem?

    private func editSelected() { if let selectedRow { edit(selectedRow) } }

    /// Starts typing in a caption.
    /// - Parameter place: Where to put the cursor, in the window; nil puts it at
    ///   the end.
    private func edit(_ row: Int, at place: NSPoint? = nil) {
        finishEditing()
        guard partial == nil, captions.indices.contains(row) else { return }
        table.scrollRowToVisible(row)
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CaptionCell else { return }
        editing = Editing(before: captions[row], cell: cell)
        fill(cell, row: row)
        cell.isEditing = true
        cell.text.delegate = self
        window?.makeFirstResponder(cell.text)
        guard let editor = cell.text.currentEditor() as? NSTextView else {
            cell.isEditing = false
            editing = nil
            return
        }
        let end = (cell.text.stringValue as NSString).length
        let cursor = place.map { editor.characterIndexForInsertion(at: editor.convert($0, from: nil)) } ?? end
        editor.setSelectedRange(NSRange(location: min(cursor, end), length: 0))
    }

    /// Ends typing and keeps what was typed.
    func finishEditing() {
        guard editing != nil else { return }
        window?.makeFirstResponder(table)
        // Without a window nothing tells the field that it is over.
        if editing != nil { typingEnded() }
    }

    private func typed() {
        guard let editing else { return }
        if endOfStep == nil { document.beginGesture() }
        endOfStep?.cancel()
        write(editing.cell.text.stringValue, over: editing.before)
        // It keeps the list alive, so the step ends even when the window closes.
        let end = DispatchWorkItem { self.finishStep() }
        endOfStep = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: end)
    }

    private func write(_ text: String, over before: VideoCaptionSegment) {
        var caption = before
        caption.edit(text)
        document.edit([.render, .segments]) { project in
            guard let index = project.captions.firstIndex(where: { $0.id == before.id }) else { return }
            project.captions[index].set(caption.text, words: caption.words)
        }
    }

    private func typingEnded() {
        guard let editing else { return }
        self.editing = nil
        editing.cell.isEditing = false
        editing.cell.text.delegate = nil
        let typed = editing.cell.text.stringValue, text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            // Nothing is left to show.
            remove(editing.before.id)
        } else if text != typed {
            write(text, over: editing.before)
        }
        finishStep()
        updateRows()
    }

    private func finishStep() {
        guard endOfStep != nil else { return }
        endOfStep?.cancel()
        endOfStep = nil
        document.endGesture()
    }

    // MARK: Splitting, joining, deleting

    /// Splits the selected caption at the cursor, at the word being said at the
    /// playhead, or in the middle.
    @objc func splitSelected() {
        guard let row = selectedRow else { return }
        let id = captions[row].id
        let cursor = editing?.before.id == id ? editing?.cell.text.currentEditor()?.selectedRange.location : nil
        finishEditing()
        guard let caption = captions.first(where: { $0.id == id }), let place = caption.splitPlace(cursor: cursor, at: host.playhead()),
              let (first, second) = caption.split(at: place) else { return NSSound.beep() }
        document.edit([.render, .segments]) { project in
            guard let index = project.captions.firstIndex(where: { $0.id == id }) else { return }
            project.captions.replaceSubrange(index...index, with: [first, second])
        }
        refresh()
        if let row = captions.firstIndex(where: { $0.id == second.id }) { pick(row, goes: false) }
    }

    @objc func joinSelected() {
        guard let row = selectedRow, row + 1 < captions.count else { return }
        let id = captions[row].id, next = captions[row + 1].id
        finishEditing()
        guard let caption = captions.first(where: { $0.id == id }), let other = captions.first(where: { $0.id == next }) else { return }
        let whole = caption.joined(with: other)
        document.edit([.render, .segments]) { project in
            project.captions.removeAll { $0.id == next }
            guard let index = project.captions.firstIndex(where: { $0.id == id }) else { return }
            project.captions[index] = whole
        }
        refresh()
    }

    @objc func deleteSelected() {
        guard let row = selectedRow else { return }
        let id = captions[row].id
        // Emptied by hand it is gone once typing ends.
        finishEditing()
        remove(id)
        refresh()
        // The next one can go right after it.
        if !captions.isEmpty { pick(min(row, captions.count - 1), goes: false) }
    }

    private func remove(_ id: UUID) {
        guard document.project.captions.contains(where: { $0.id == id }) else { return }
        document.edit([.render, .segments]) { $0.captions.removeAll { $0.id == id } }
        // It can't stay selected.
        document.select(document.selection)
    }

    private func menu(forRow row: Int) -> NSMenu? {
        guard partial == nil, captions.indices.contains(row) else { return nil }
        if table.selectedRow != row { pick(row) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for tool in tools {
            let item = NSMenuItem(title: tool.toolTip ?? "", action: tool.action, keyEquivalent: "")
            item.target = self
            item.isEnabled = tool.isEnabled
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Find and replace

    private var finder = CaptionFinder()

    private func findMatches() {
        finder.update(query: search.stringValue, captions: captions)
        showMatches()
    }

    private func showMatches() {
        let isSearching = partial == nil && !finder.query.isEmpty
        replaceRow.isHidden = !isSearching
        count.stringValue = !isSearching ? "" : finder.matches.isEmpty ? L("No matches") : "\((finder.current ?? 0) + 1)/\(finder.matches.count)"
        for button in steps { button.isHidden = !isSearching || finder.matches.isEmpty }
        for case let button as NSButton in replaceRow.arrangedSubviews { button.isEnabled = !finder.matches.isEmpty }
    }

    @objc private func nextMatch() { step(1) }
    @objc private func previousMatch() { step(-1) }

    private func step(_ direction: Int) {
        finder.step(direction)
        showMatches()
        updateRows()
        if let match = finder.match { pick(match.row) }
    }

    @objc private func replaceMatch() {
        guard let match = finder.match else { return }
        let replacement = replacement.stringValue
        var caption = captions[match.row]
        caption.edit(CaptionSearch.replaced(caption.text, [match.range], with: replacement))
        document.edit([.render, .segments]) { project in
            guard let index = project.captions.firstIndex(where: { $0.id == caption.id }) else { return }
            if caption.text.isEmpty { project.captions.remove(at: index) } else { project.captions[index] = caption }
        }
        document.select(document.selection)
        refresh()
        // On to the next one, which can be in the same caption.
        finder.move(toRow: match.row, location: match.range.location + (caption.text.isEmpty ? 0 : (replacement as NSString).length))
        showMatches()
        updateRows()
        if let next = finder.match { pick(next.row) }
    }

    @objc private func replaceAll() {
        let (changed, count) = CaptionSearch.replacing(finder.query, with: replacement.stringValue, in: document.project.captions)
        guard count > 0 else { return }
        document.edit([.render, .segments]) { $0.captions = changed }
        document.select(document.selection)
        refresh()
        host.say(String(format: L("Replaced %d"), count))
    }

    // MARK: Rows

    private var heights: [String: CGFloat] = [:]

    func tableViewColumnDidResize(_ notification: Notification) {
        heights = [:]
        remeasure(IndexSet(0..<table.numberOfRows))
        fit()
    }

    private func height(of text: String) -> CGFloat {
        if let known = heights[text] { return known }
        if heights.count > 5_000 { heights = [:] }
        let height = CaptionCell.height(of: text, width: table.tableColumns[0].width)
        heights[text] = height
        return height
    }

    private func fill(_ cell: CaptionCell, row: Int) {
        let caption = rows[row]
        let clock = document.sounds.clock
        let shown = CaptionClock(entries: clock.timeMap).shown(caption, within: clock.edit)
        cell.show(time: shown.map { Self.stamp($0.lowerBound - clock.edit.lowerBound) }, isSpoken: caption.id == spoken && partial == nil)
        guard editing?.cell !== cell else { return }
        cell.show(caption.text, matches: partial == nil ? finder.ranges(inRow: row) : [], isPartial: partial != nil)
        cell.setAccessibilityLabel(caption.text)
    }

    private static func stamp(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds))
        return whole < 3600 ? String(format: "%d:%02d", whole / 60, whole % 60)
            : String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }
}

// MARK: - Table

extension CaptionListView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 30 }
        // What is being typed is in the field before it is in the project.
        let isEdited = editing.map { $0.before.id == rows[row].id } ?? false
        return height(of: isEdited ? editing?.cell.text.stringValue ?? "" : rows[row].text)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("captionCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? CaptionCell ?? CaptionCell(identifier: identifier)
        fill(cell, row: row)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { CaptionRow() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { partial == nil }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateTools()
        guard !isSyncing, partial == nil else { return }
        guard let row = selectedRow else {
            if case .caption = document.selection { document.select(nil) }
            return
        }
        select(row)
        host.goTo(captions[row])
    }
}

// MARK: - Fields

extension CaptionListView: NSSearchFieldDelegate {
    /// What is searched for changed, or was cleared.
    @objc private func searched() {
        finder.update(query: search.stringValue, captions: captions)
        // From where the user is, without going anywhere yet.
        finder.move(toRow: selectedRow ?? 0, location: 0)
        showMatches()
        updateRows()
        if let match = finder.match { table.scrollRowToVisible(match.row) }
    }

    func controlTextDidChange(_ notification: Notification) {
        if let editing, notification.object as? NSTextField === editing.cell.text { typed() }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if let editing, notification.object as? NSTextField === editing.cell.text { typingEnded() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        let isShifted = NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) == true
        if control === search || control === replacement {
            guard command == #selector(insertNewline(_:)) else { return false }
            if control === replacement { replaceMatch() } else { step(isShifted ? -1 : 1) }
            return true
        }
        guard let editing, control === editing.cell.text else { return false }
        switch command {
        case #selector(insertNewline(_:)):
            // Done, or another line.
            if isShifted { textView.insertNewlineIgnoringFieldEditor(nil) } else { finishEditing() }
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)):
            let row = table.selectedRow + (command == #selector(insertTab(_:)) ? 1 : -1)
            finishEditing()
            guard captions.indices.contains(row) else { return true }
            pick(row)
            edit(row)
        case #selector(cancelOperation(_:)):
            if endOfStep != nil || editing.cell.text.stringValue != editing.before.text { write(editing.before.text, over: editing.before) }
            editing.cell.text.stringValue = editing.before.text
            finishEditing()
        default:
            return false
        }
        return true
    }
}

/// Tells a click on the selected caption from one that selects it.
private final class CaptionTableView: NSTableView {
    var onClickSelected: ((Int, NSPoint) -> Void)?
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?

    override func mouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil)), wasSelected = row >= 0 && selectedRow == row
        super.mouseDown(with: event)
        if wasSelected, selectedRow == row { onClickSelected?(row, event.locationInWindow) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuForRow?(row(at: convert(event.locationInWindow, from: nil))) }

    /// Only what means something in a list: the space bar still plays and the
    /// left and right arrows still step through the video.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125, 126: super.keyDown(with: event)
        case 36, 76: onReturn?()
        case 51 where selectedRow >= 0, 117 where selectedRow >= 0: onDelete?()
        default: window?.keyDown(with: event)
        }
    }
}

/// Lets the panel scroll when the list itself has nothing to.
private final class CaptionListScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if (documentView?.frame.height ?? 0) <= contentView.bounds.height + 0.5 {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

private final class CaptionRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        VideoEditorStyle.accent.withAlphaComponent(0.24).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 1), xRadius: 7, yRadius: 7).fill()
    }

    // The text keeps its colors.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// When a caption is seen, and its text.
private final class CaptionCell: NSTableCellView {
    let text = NSTextField(wrappingLabelWithString: "")
    private let time = VideoEditorStyle.label("", size: 10.5, color: VideoEditorStyle.textTertiary)
    private static let font = VideoEditorStyle.font(12.5)
    private static let left: CGFloat = 52, right: CGFloat = 8, padding: CGFloat = 7

    var isEditing = false {
        didSet {
            text.isEditable = isEditing
            text.isSelectable = isEditing
            text.drawsBackground = isEditing
            text.backgroundColor = VideoEditorStyle.window
            // The one being typed in stays where the user sees it.
            text.focusRingType = .none
        }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        time.font = VideoEditorStyle.mono(10.5)
        time.alignment = .right
        text.translatesAutoresizingMaskIntoConstraints = false
        text.isSelectable = false
        text.font = Self.font
        text.textColor = VideoEditorStyle.textPrimary
        text.maximumNumberOfLines = 0
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.setAccessibilityLabel(L("Caption"))
        addSubview(time)
        addSubview(text)
        textField = text
        NSLayoutConstraint.activate([
            time.leadingAnchor.constraint(equalTo: leadingAnchor), time.widthAnchor.constraint(equalToConstant: Self.left - 6),
            time.firstBaselineAnchor.constraint(equalTo: text.firstBaselineAnchor),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.left),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.right),
            text.topAnchor.constraint(equalTo: topAnchor, constant: Self.padding),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.padding),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// - Parameter time: Nil when the finished video never shows it.
    func show(time stamp: String?, isSpoken: Bool) {
        time.stringValue = stamp ?? "–"
        time.textColor = isSpoken ? VideoEditorStyle.accent : VideoEditorStyle.textTertiary
        toolTip = stamp == nil ? L("This edit never shows this caption.") : nil
        alphaValue = stamp == nil ? 0.5 : 1
    }

    func show(_ string: String, matches: [(range: NSRange, isCurrent: Bool)], isPartial: Bool) {
        let shown = NSMutableAttributedString(string: string, attributes: [
            .font: Self.font, .foregroundColor: isPartial ? VideoEditorStyle.textSecondary : VideoEditorStyle.textPrimary,
        ])
        for match in matches where NSMaxRange(match.range) <= shown.length {
            shown.addAttributes([.backgroundColor: VideoEditorStyle.marker.withAlphaComponent(match.isCurrent ? 0.9 : 0.3),
                                 .foregroundColor: match.isCurrent ? NSColor.black : VideoEditorStyle.textPrimary], range: match.range)
        }
        if text.attributedStringValue != shown { text.attributedStringValue = shown }
    }

    private static let ruler: NSTextFieldCell = {
        let cell = NSTextFieldCell(textCell: "")
        cell.wraps = true
        cell.font = font
        return cell
    }()

    static func height(of text: String, width: CGFloat) -> CGFloat {
        // An empty last line has room too: the cursor can be there.
        ruler.stringValue = text.isEmpty || text.hasSuffix("\n") ? text + " " : text
        let size = ruler.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(40, width - left - right), height: .greatestFiniteMagnitude))
        return ceil(size.height) + 2 * padding
    }
}
