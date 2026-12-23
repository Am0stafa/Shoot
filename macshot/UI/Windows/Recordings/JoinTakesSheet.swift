import AppKit

/// Asks in which order takes are joined, and says what becomes of them.
@MainActor
final class JoinTakesSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// A take with what is known about its movie.
    struct Entry {
        let take: RecordedTake
        /// Nil until its movie was read.
        var facts: TakeFacts?
    }

    private(set) var entries: [Entry]
    private let answer: ([RecordedTake]?) -> Void
    let sheet: NSWindow
    private let table = NSTableView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let moveUp = JoinTakesSheet.arrow("chevron.up", L("Move up"))
    private let moveDown = JoinTakesSheet.arrow("chevron.down", L("Move down"))

    private static let rowHeight: CGFloat = 48
    private static let dragType = NSPasteboard.PasteboardType("com.sw33tlie.macshot.take-row")

    /// - Parameter answer: Gets the takes in their order, or nil on Cancel.
    init(_ entries: [Entry], answer: @escaping ([RecordedTake]?) -> Void) {
        // In the order they were recorded, which is the usual one.
        self.entries = entries.sorted { ($0.take.createdAt ?? .distantPast) < ($1.take.createdAt ?? .distantPast) }
        self.answer = answer
        sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 380), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        super.init()
        build()
        update()
    }

    private static func arrow(_ symbol: String, _ title: String) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(), target: nil, action: nil)
        button.bezelStyle = .rounded
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }

    private func build() {
        let title = NSTextField(labelWithString: String(format: L("Join %d recordings into one"), entries.count))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: L("They play one after the other in this order. Drag them to change it. The recordings themselves stay as they are."))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: .init("take"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.usesAlternatingRowBackgroundColors = false
        table.registerForDraggedTypes([Self.dragType])
        table.setAccessibilityLabel(title.stringValue)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        (moveUp.target, moveUp.action) = (self, #selector(up))
        (moveDown.target, moveDown.action) = (self, #selector(down))
        let cancel = NSButton(title: L("Cancel"), target: self, action: #selector(cancelled))
        cancel.keyEquivalent = "\u{1b}"
        let join = NSButton(title: L("Join"), target: self, action: #selector(joined))
        join.keyEquivalent = "\r"
        [cancel, join].forEach { $0.bezelStyle = .rounded }
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [moveUp, moveDown, space, cancel, join])
        let stack = NSStackView(views: [title, hint, scroll, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)
        stack.setCustomSpacing(4, after: title)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        sheet.contentView = content
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 2 * Self.rowHeight + 10),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 400),
        ] + [hint, scroll, note, buttons].map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40) })
        sheet.initialFirstResponder = table
        table.selectRowIndexes([0], byExtendingSelection: false)
    }

    func begin(on window: NSWindow) {
        // As tall as its rows, within reason.
        let rows = CGFloat(min(6, max(3, entries.count))) * (Self.rowHeight + table.intercellSpacing.height)
        sheet.setContentSize(NSSize(width: max(400, min(480, window.frame.width - 40)), height: 190 + rows))
        window.beginSheet(sheet)
    }

    /// What the joined take is like, for the takes in their order.
    static func notes(for entries: [Entry]) -> [String] {
        var notes: [String] = []
        let facts = entries.compactMap(\.facts)
        if facts.count == entries.count {
            notes.append(String(format: L("Length: %@"), RecordingTexts.length(facts.reduce(0) { $0 + $1.duration })))
        }
        if let first = entries.first?.facts?.size, facts.contains(where: { $0.size != first }) {
            notes.append(String(format: L("Recordings of another size are fitted into %@, the size of the first one."), RecordingTexts.pixels(first)))
        }
        if entries.contains(where: \.take.hasEdits) {
            notes.append(L("Edits made in the video editor are not carried over."))
        }
        return notes
    }

    private func update() {
        note.stringValue = Self.notes(for: entries).joined(separator: "\n")
        updateArrows()
    }

    private func updateArrows() {
        let row = table.selectedRow
        moveUp.isEnabled = row > 0
        moveDown.isEnabled = row >= 0 && row < entries.count - 1
    }

    /// What was read of a take's movie since the sheet came up.
    func learn(_ facts: TakeFacts?, about take: RecordedTake) {
        guard let facts, let row = entries.firstIndex(where: { $0.take.id == take.id }) else { return }
        entries[row].facts = facts
        table.reloadData(forRowIndexes: [row], columnIndexes: [0])
        update()
    }

    func move(_ row: Int, to destination: Int) {
        guard entries.indices.contains(row), (0..<entries.count).contains(destination), row != destination else { return }
        entries.insert(entries.remove(at: row), at: destination)
        table.reloadData()
        table.selectRowIndexes([destination], byExtendingSelection: false)
        table.scrollRowToVisible(destination)
        update()
    }

    @objc private func up() { move(table.selectedRow, to: table.selectedRow - 1) }
    @objc private func down() { move(table.selectedRow, to: table.selectedRow + 1) }
    @objc private func cancelled() { end(with: nil) }
    @objc private func joined() { end(with: entries.map(\.take)) }

    private func end(with takes: [RecordedTake]?) {
        sheet.sheetParent?.endSheet(sheet)
        sheet.orderOut(nil)
        answer(takes)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableViewSelectionDidChange(_ notification: Notification) { updateArrows() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let number = NSTextField(labelWithString: "\(row + 1)")
        number.font = UIFonts.monospacedDigit(ofSize: 12, weight: .medium)
        number.textColor = .secondaryLabelColor
        number.alignment = .right
        let picture = RecordingPictureView()
        picture.content = .init(image: entry.facts?.picture)
        let name = NSTextField(labelWithString: RecordingTexts.name(of: entry.take))
        name.font = .systemFont(ofSize: 12, weight: .medium)
        let details = NSTextField(labelWithString: [RecordingTexts.date(entry.take.createdAt), entry.facts.map { RecordingTexts.length($0.duration) },
                                                    entry.facts.map { RecordingTexts.pixels($0.size) }].compactMap { $0 }.joined(separator: "  ·  "))
        details.font = .systemFont(ofSize: 11)
        details.textColor = .secondaryLabelColor
        for label in [name, details] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let texts = NSStackView(views: [name, details])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        let row = NSTableCellView()
        for view in [number, picture, texts] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            number.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 2), number.widthAnchor.constraint(equalToConstant: 20),
            number.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            picture.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 8), picture.widthAnchor.constraint(equalToConstant: 62),
            picture.heightAnchor.constraint(equalToConstant: 38), picture.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            texts.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 10), texts.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -4),
        ])
        row.toolTip = RecordingTexts.name(of: entry.take)
        return row
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.dragType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === tableView else { return [] }
        if operation == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let from = info.draggingPasteboard.string(forType: Self.dragType).flatMap(Int.init) else { return false }
        move(from, to: row > from ? row - 1 : row)
        return true
    }
}
