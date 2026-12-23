import Cocoa

/// The captures marked in the history panel to be combined, in the order they were marked.
///
/// Marking begins with a ⌘-click or ⇧-click on a capture, or with "Combine..." in its menu. From
/// then on every click marks or unmarks one, until all are unmarked or Escape is pressed.
struct HistoryMarks: Equatable {
    private(set) var ids: [String] = []
    /// Where a range begins: the capture that was marked last.
    private var anchor: String?
    /// An open editor asked for captures to put beside its own, which comes first.
    var isForEditor = false

    var isActive: Bool { isForEditor || !ids.isEmpty }
    /// How many go into the picture.
    var count: Int { ids.count + (isForEditor ? 1 : 0) }
    var isEnough: Bool { count > 1 }

    /// The place of a marked capture in the order, from 1.
    func number(of id: String) -> Int? {
        ids.firstIndex(of: id).map { $0 + (isForEditor ? 2 : 1) }
    }

    mutating func toggle(_ id: String) {
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
            anchor = nil
        } else {
            ids.append(id)
            anchor = id
        }
    }

    /// Also marks everything in `shown` between the capture marked last and `id`.
    mutating func extend(to id: String, in shown: [String]) {
        guard let anchor, let start = shown.firstIndex(of: anchor), let end = shown.firstIndex(of: id) else {
            if number(of: id) == nil { toggle(id) }
            return
        }
        let range = start <= end ? Array(shown[start...end]) : shown[end...start].reversed()
        ids += range.filter { number(of: $0) == nil }
        self.anchor = id
    }

    mutating func clear() {
        ids = []
        anchor = nil
    }

    /// Captures can be deleted while the panel is open.
    mutating func keep(_ existing: Set<String>) {
        ids.removeAll { !existing.contains($0) }
        if let anchor, !existing.contains(anchor) { self.anchor = nil }
    }
}

// MARK: - In the panel, which is always dark

extension HistoryMarks {

    /// An animation has no single picture that could be combined.
    static func canMark(_ entry: HistoryEntry) -> Bool { entry.fileExtension != "gif" }

    /// In the top left corner of a card, whose view is flipped: its number, or a circle to be marked.
    func drawMark(of entry: HistoryEntry, in card: NSRect) {
        guard Self.canMark(entry) else {
            NSColor(white: 0.10, alpha: 0.65).setFill()
            NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10).fill()
            return
        }
        let circle = NSBezierPath(ovalIn: NSRect(x: card.minX + 14, y: card.minY + 14, width: 24, height: 24))
        let number = number(of: entry.id)
        (number == nil ? NSColor.black.withAlphaComponent(0.35) : ToolbarLayout.accentColor).setFill()
        circle.fill()
        NSColor.white.setStroke()
        circle.lineWidth = 1.5
        circle.stroke()
        guard let number else { return }
        let text = NSAttributedString(string: "\(number)", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: circle.bounds.midX - size.width / 2, y: circle.bounds.midY - size.height / 2))
    }

    static func button(target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: "", target: target, action: action)
        button.bezelStyle = .rounded
        button.bezelColor = ToolbarLayout.accentColor
        button.appearance = NSAppearance(named: .darkAqua)
        button.lineBreakMode = .byTruncatingTail
        return button
    }

    /// There only while captures are being marked.
    func show(on button: NSButton) {
        button.isHidden = !isActive
        button.isEnabled = isEnough
        button.title = isEnough ? String(format: L("Combine %d..."), count) : L("Choose captures to combine")
        button.sizeToFit()
    }
}
