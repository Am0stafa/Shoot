import AppKit
import UniformTypeIdentifiers

/// The apps no recording shows or plays, with Add… and Remove below the list.
final class NeverRecordedAppsView: NSStackView {
    private struct Row {
        let bundleID: String
        let name: String
        let icon: NSImage
    }

    let table = AppTableView()
    private let addButton = NSButton(title: L("Add…"), target: nil, action: nil)
    let removeButton = NSButton(title: L("Remove"), target: nil, action: nil)
    private var rows: [Row] = []

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6

        let title = NSTextField(labelWithString: L("Never record these apps:"))
        let column = NSTableColumn(identifier: Self.cellID)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 22
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.onDelete = { [weak self] in self?.removeSelectedApps() }
        table.setAccessibilityLabel(title.stringValue)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder

        for button in [addButton, removeButton] {
            button.bezelStyle = .rounded
            button.target = self
        }
        addButton.action = #selector(chooseApps)
        removeButton.action = #selector(removeSelectedApps)
        let buttons = NSStackView(views: [addButton, removeButton])
        buttons.spacing = 8

        for view in [title, scroll, buttons] { addArrangedSubview(view) }
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 300),
            // Four rows; more of them scroll.
            scroll.heightAnchor.constraint(equalToConstant: 98),
        ])
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func reload() {
        rows = CleanRecordingOptions.storedApps().map { Self.row(for: $0) }
        table.reloadData()
        updateRemoveButton()
    }

    /// An app that isn't installed stays on the list, which can come from
    /// another Mac: it counts again as soon as it is.
    private static func row(for bundleID: String) -> Row {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return Row(bundleID: bundleID, name: String(format: L("%@ (not installed)"), bundleID),
                       icon: NSWorkspace.shared.icon(for: .applicationBundle))
        }
        return Row(bundleID: bundleID, name: NeverRecordedApps.name(ofAppAt: app),
                   icon: NSWorkspace.shared.icon(forFile: app.path))
    }

    // MARK: - Changes

    @objc private func chooseApps() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.prompt = L("Add")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let refused = self?.add(panel.urls), !refused.isEmpty else { return }
            // Once the panel is gone: a window shows one sheet at a time.
            DispatchQueue.main.async { self?.explain(refused) }
        }
    }

    /// Returns the ones that can't be left out of a recording.
    func add(_ apps: [URL]) -> [URL] {
        let listed = CleanRecordingOptions.storedApps()
        var all = listed
        var refused: [URL] = []
        for app in apps {
            guard let bundleID = NeverRecordedApps.bundleID(ofAppAt: app) else {
                refused.append(app)
                continue
            }
            if !all.contains(bundleID) { all.append(bundleID) }
        }
        CleanRecordingOptions.store(apps: all)
        reload()
        if all.count > listed.count {
            table.selectRowIndexes(IndexSet(listed.count..<all.count), byExtendingSelection: false)
            table.scrollRowToVisible(all.count - 1)
        }
        return refused
    }

    @objc func removeSelectedApps() {
        let selected = table.selectedRowIndexes
        CleanRecordingOptions.store(apps: rows.indices.filter { !selected.contains($0) }.map { rows[$0].bundleID })
        reload()
    }

    private func explain(_ refused: [URL]) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = String(format: L("%@ can't be left out of recordings."),
                                   TakeExclusionState.quoted(refused.map(NeverRecordedApps.name)))
        alert.addButton(withTitle: L("OK"))
        alert.beginSheetModal(for: window)
    }

    private func updateRemoveButton() {
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
    }
}

// MARK: - The list

extension NeverRecordedAppsView: NSTableViewDataSource, NSTableViewDelegate {
    private static let cellID = NSUserInterfaceItemIdentifier("app")

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? NSTableCellView ?? Self.makeCell()
        cell.imageView?.image = rows[row].icon
        cell.textField?.stringValue = rows[row].name
        cell.toolTip = rows[row].bundleID
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateRemoveButton() }

    private static func makeCell() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = cellID
        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(labelWithString: "")
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, name] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
            view.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            name.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
        ])
        cell.imageView = icon
        cell.textField = name
        return cell
    }
}

/// A table that the Delete keys take the selected rows from.
final class AppTableView: NSTableView {
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Delete and Forward Delete, the same on every keyboard layout.
        if [51, 117].contains(event.keyCode), !selectedRowIndexes.isEmpty {
            onDelete?()
        } else {
            super.keyDown(with: event)
        }
    }
}
