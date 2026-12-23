import AppKit

/// The keys of the video editor, in the popover beside its transport.
final class VideoShortcutsView: NSView {
    struct Row {
        let keys: [String]
        let title: String

        init(_ keys: String..., title: String) { self.init(keys: keys, title: title) }

        init(keys: [String], title: String) {
            self.keys = keys
            self.title = title
        }
    }

    struct Group {
        let title: String
        let rows: [Row]
    }

    /// Side by side, each from top to bottom.
    static var columns: [[Group]] {
        [[Group(title: L("Playback"), rows: [
            Row(L("Space"), title: L("Play or pause")),
            Row("L", title: L("Play, then faster with each press")),
            Row("J", title: L("Back one second; twice plays backwards")),
            Row("K", title: L("Stop")),
            Row("←", "→", title: L("Back or forward one frame")),
            Row("⇧←", "⇧→", title: L("Back or forward one second")),
            Row("↑", "↓", title: L("Previous or next edit")),
            Row("⌘L", title: L("Loop the video or the selected item")),
        ]), Group(title: L("Video"), rows: [
            Row("⌘S", title: L("Save")),
            Row("⌘C", title: L("Copy the edited video to the clipboard")),
            Row("⌘E", title: L("Export")),
        ])],
         [Group(title: L("Editing"), rows: [
            Row("I", "O", title: L("Start or end the video here")),
            Row("X", title: L("Cut between two points: press it at both")),
            Row("C", title: L("Cut one second here")),
            Row("Z", title: L("Add a zoom")),
            Row("T", title: L("Add a text")),
            Row("A", title: L("Draw on this frame")),
            Row("M", title: L("Add a marker")),
            Row("⌥←", "⌥→", title: L("Move the selected item one frame, with ⇧ ten")),
            Row("⌘D", title: L("Duplicate the selected item")),
            Row("⌫", title: L("Delete the selected item")),
            Row(keys: keys(of: .undo), title: L("Undo")),
            Row(keys: keys(of: .redo), title: L("Redo")),
            Row("+", "−", title: L("Zoom the timeline")),
         ])]]
    }

    /// One cap for each of a command's shortcuts.
    private static func keys(of action: EditorCommandShortcutManager.Action) -> [String] {
        EditorCommandShortcutManager.displayString(for: action).components(separatedBy: " / ")
    }

    private static let margin: CGFloat = 18, titleWidth: CGFloat = 200

    init() {
        super.init(frame: .zero)
        let columns = NSStackView(views: Self.columns.map { Self.column($0) })
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.spacing = 28
        columns.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columns)
        NSLayoutConstraint.activate([
            columns.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.margin),
            columns.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.margin),
            columns.topAnchor.constraint(equalTo: topAnchor, constant: Self.margin),
            columns.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.margin),
        ])
        setFrameSize(fittingSize)
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func column(_ groups: [Group]) -> NSView {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        // As wide as the widest keys, so the titles of all groups start at one line.
        let caps = groups.map { $0.rows.map { Self.caps($0.keys) } }
        let keysWidth = caps.joined().map(\.fittingSize.width).max() ?? 0
        for (group, caps) in zip(groups, caps) {
            let header = VideoEditorStyle.label(group.title, size: 12, weight: .semibold)
            if let last = column.arrangedSubviews.last { column.setCustomSpacing(18, after: last) }
            column.addArrangedSubview(header)
            let grid = NSGridView(views: zip(caps, group.rows).map { [$0, title($1.title)] })
            grid.rowSpacing = 6
            grid.columnSpacing = 12
            grid.yPlacement = .center
            grid.column(at: 0).xPlacement = .leading
            grid.column(at: 0).width = keysWidth
            column.addArrangedSubview(grid)
        }
        return column
    }

    private static func title(_ text: String) -> NSView {
        let label = VideoEditorStyle.label(text, size: 12, color: VideoEditorStyle.textSecondary)
        // Other languages need the second line.
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true
        label.preferredMaxLayoutWidth = titleWidth
        label.widthAnchor.constraint(lessThanOrEqualToConstant: titleWidth).isActive = true
        return label
    }

    private static func caps(_ keys: [String]) -> NSView {
        let caps = NSStackView(views: keys.map { cap($0) })
        caps.orientation = .horizontal
        caps.alignment = .centerY
        caps.spacing = 4
        return caps
    }

    private static func cap(_ key: String) -> NSView {
        let label = VideoEditorStyle.label(key, size: 11.5, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        let cap = NSView()
        cap.wantsLayer = true
        cap.layer?.backgroundColor = NSColor(white: 1, alpha: 0.1).cgColor
        cap.layer?.cornerRadius = 5
        cap.translatesAutoresizingMaskIntoConstraints = false
        cap.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cap.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cap.trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: cap.topAnchor, constant: 2.5),
            label.bottomAnchor.constraint(equalTo: cap.bottomAnchor, constant: -2.5),
            cap.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
        ])
        return cap
    }
}
