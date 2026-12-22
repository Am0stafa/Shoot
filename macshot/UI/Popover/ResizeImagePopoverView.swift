import Cocoa

/// Asks for a new size of the picture in the editor: a width, a height, a percentage or a
/// common long side. It keeps its proportions, so each of them sets the others.
final class ResizeImagePopoverView: NSView, NSTextFieldDelegate {

    var onResize: ((PictureSize) -> Void)?

    private let original: PictureSize
    /// Nil while what was typed is no size.
    private(set) var size: PictureSize?

    let widthField = NSTextField()
    let heightField = NSTextField()
    let percentField = NSTextField()
    private let longSides = NSPopUpButton(frame: .zero, pullsDown: true)
    private let problem = NSTextField(labelWithString: "")
    private(set) lazy var resizeButton = NSButton(title: L("Resize"), target: self, action: #selector(resizeClicked))

    init(_ original: PictureSize) {
        self.original = original
        size = original
        super.init(frame: .zero)
        build()
        show(original)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let title = NSTextField(labelWithString: L("Resize Image"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)

        let percent = pair(percentField, "%")
        let percentRow = NSStackView(views: [percent, presetButton("50%", percent: 50), presetButton("25%", percent: 25)])
        percentRow.spacing = 4
        percentRow.setCustomSpacing(10, after: percent)
        var rows = [
            [label(L("Width")), pair(widthField, "px")],
            [label(L("Height")), pair(heightField, "px")],
            [label(L("Scale")), percentRow],
        ]
        if !original.smallerLongSides.isEmpty {
            longSides.addItem(withTitle: L("Choose…"))
            for side in original.smallerLongSides {
                longSides.addItem(withTitle: "\(side) px")
                longSides.lastItem?.tag = side
            }
            longSides.target = self
            longSides.action = #selector(longSideChosen)
            rows.append([label(L("Long side")), longSides])
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        problem.font = .systemFont(ofSize: 11)
        problem.textColor = .systemRed
        problem.lineBreakMode = .byTruncatingTail
        problem.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        resizeButton.bezelStyle = .rounded
        resizeButton.keyEquivalent = "\r"

        for view in [title, grid, problem, resizeButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let margin: CGFloat = 14
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: margin),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin),
            resizeButton.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 12),
            resizeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin),
            resizeButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -margin),
            problem.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            problem.trailingAnchor.constraint(lessThanOrEqualTo: resizeButton.leadingAnchor, constant: -8),
            problem.centerYAnchor.constraint(equalTo: resizeButton.centerYAnchor),
        ])
        layoutSubtreeIfNeeded()
        frame.size = fittingSize
    }

    private func label(_ text: String, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = color
        return label
    }

    private func pair(_ field: NSTextField, _ unit: String) -> NSView {
        field.alignment = .right
        field.usesSingleLineMode = true
        field.font = UIFonts.monospacedDigit(ofSize: 12)
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let row = NSStackView(views: [field, label(unit, color: .secondaryLabelColor)])
        row.spacing = 4
        return row
    }

    private func presetButton(_ title: String, percent: Int) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(presetClicked(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.tag = percent
        return button
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeFirstResponder(self.widthField)
            self.widthField.currentEditor()?.selectAll(nil)
        }
    }

    // MARK: - The size

    /// `typed` keeps what the user is typing.
    private func show(_ size: PictureSize?, typed: NSTextField? = nil, problem text: String = "") {
        self.size = size
        problem.stringValue = text
        resizeButton.isEnabled = size != nil && size != original
        guard let size else { return }
        if typed !== widthField { widthField.stringValue = "\(size.width)" }
        if typed !== heightField { heightField.stringValue = "\(size.height)" }
        if typed !== percentField { percentField.stringValue = Self.string(size.percent(of: original)) }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        guard let number = Self.number(field.stringValue), number > 0,
              field === percentField || number >= 1 && number == number.rounded() else {
            return show(nil, typed: field, problem: L("Enter a number."))
        }
        let pixels = Int(min(number, Double(Int32.max)))
        let size = field === widthField ? original.scaled(toWidth: pixels)
            : field === heightField ? original.scaled(toHeight: pixels) : original.scaled(toPercent: number)
        show(size, typed: field, problem: size == nil ? L("That is too large.") : "")
    }

    @objc private func presetClicked(_ sender: NSButton) { show(original.scaled(toPercent: Double(sender.tag))) }

    @objc private func longSideChosen() {
        guard let side = longSides.selectedItem?.tag, side > 0 else { return }
        show(original.scaled(toLongSide: side))
    }

    @objc private func resizeClicked() {
        guard let size, size != original else { return }
        onResize?(size)
    }

    /// Accepts what the user's own keyboard types: other digits, a comma.
    static func number(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "%")))
        return Double(text) ?? formatter.number(from: text)?.doubleValue
    }

    static func string(_ percent: Double) -> String { formatter.string(from: NSNumber(value: percent)) ?? "" }

    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 1
        return formatter
    }()
}
