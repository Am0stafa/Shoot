import AppKit
import Carbon.HIToolbox

/// The text of the speaker notes.
///
/// Their window is left out of recordings, but macOS draws a text view's
/// menus, suggestions and definitions in windows of their own, which a running
/// take would show. This one asks for none of them.
final class SpeakerNotesTextView: ScopedUndoTextView {
    /// Shown while there is no text.
    var placeholder = "" { didSet { needsDisplay = true } }
    /// The presenter is done typing.
    var onEscape: (() -> Void)?
    /// A change was refused because the text would get too long.
    var onTooLong: (() -> Void)?

    private var showsPlaceholder = true

    static func make() -> SpeakerNotesTextView {
        // TextKit 1: the window scrolls by the exact height of the text, which
        // TextKit 2 only estimates.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let view = SpeakerNotesTextView(frame: .zero, textContainer: container)
        view.setUp()
        return view
    }

    private func setUp() {
        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        allowsUndo = true
        drawsBackground = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        autoresizingMask = [.width]
        textContainerInset = NSSize(width: 14, height: 6)
        // The text stays as it was typed, without marks or suggestions.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        if #available(macOS 14.0, *) { inlinePredictionType = .no }
        if #available(macOS 15.0, *) {
            mathExpressionCompletionType = .no
            writingToolsBehavior = .none
        }
        // Without the second stage of a Force Touch trackpad there is no Look Up.
        let click = NSPressureConfiguration(pressureBehavior: .primaryClick)
        pressureConfiguration = click
        gestureRecognizers.forEach { $0.pressureConfiguration = click }
    }

    // MARK: - Look

    private static func font(ofSize size: Double) -> NSFont { .systemFont(ofSize: size) }
    private static func lineSpacing(at size: Double) -> CGFloat { (size * 0.2).rounded() }

    func setLook(fontSize: Double, color: NSColor, caret: NSColor) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Self.lineSpacing(at: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font(ofSize: fontSize), .foregroundColor: color, .paragraphStyle: style,
        ]
        defaultParagraphStyle = style
        font = Self.font(ofSize: fontSize)
        textColor = color
        typingAttributes = attributes
        insertionPointColor = caret
        if let textStorage { textStorage.setAttributes(attributes, range: NSRange(location: 0, length: textStorage.length)) }
        needsDisplay = true
    }

    /// From one line to the next.
    static func lineHeight(fontSize: Double) -> Double {
        Double(NSLayoutManager().defaultLineHeight(for: font(ofSize: fontSize)) + lineSpacing(at: fontSize))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        showsPlaceholder = string.isEmpty
        guard showsPlaceholder, !hasMarkedText(), let textColor else { return }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let room = bounds.insetBy(dx: textContainerInset.width + padding, dy: textContainerInset.height)
        (placeholder as NSString).draw(in: room, withAttributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: textColor.withAlphaComponent(0.55),
        ])
    }

    // MARK: - Size and place

    /// Lays everything out, so that the height is that of the whole text. A
    /// short text fills the window: a click below it goes into it.
    func fitHeight() {
        guard let layoutManager, let textContainer else { return }
        if let clip = enclosingScrollView?.contentView { minSize = NSSize(width: 0, height: clip.bounds.height) }
        layoutManager.ensureLayout(for: textContainer)
        sizeToFit()
    }

    /// Changes how the text is laid out while the line at the top stays there:
    /// whoever reads it must not lose the place.
    func keepingPlace(_ change: () -> Void) {
        guard let clip = enclosingScrollView?.contentView, clip.bounds.minY > 0, let layoutManager, let textContainer else {
            change()
            fitHeight()
            return
        }
        let top = NSPoint(x: 0, y: clip.bounds.minY - textContainerOrigin.y)
        let character = layoutManager.characterIndexForGlyph(at: layoutManager.glyphIndex(for: top, in: textContainer))
        change()
        fitHeight()
        let line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: character), effectiveRange: nil)
        let lowest = max(0, frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: min(line.minY + textContainerOrigin.y, lowest)))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard newSize.width != frame.width, frame.width > 0 else { return super.setFrameSize(newSize) }
        keepingPlace { super.setFrameSize(newSize) }
    }

    // MARK: - Typing

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if let replacementString, let textStorage {
            let length = textStorage.length - affectedCharRange.length + (replacementString as NSString).length
            guard length <= SpeakerNotesStore.longestText else {
                onTooLong?()
                return false
            }
        }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    override func didChangeText() {
        super.didChangeText()
        if showsPlaceholder != string.isEmpty { needsDisplay = true }
    }

    override func keyDown(with event: NSEvent) {
        // An input method needs Esc to give up what it is composing.
        if event.keyCode == UInt16(kVK_Escape), !hasMarkedText() {
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }

    /// Commands reach the text in here: macshot's menu bar isn't there while
    /// another app is active.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        for (character, command) in [("c", #selector(copy(_:))), ("x", #selector(cut(_:))), ("v", #selector(paste(_:))),
                                     ("a", #selector(selectAll(_:)))]
        where KeyboardShortcutMatcher.matches(event, character: character, modifiers: .command) {
            return tryToPerform(command, with: nil)
        }
        switch EditorCommandShortcutManager.action(for: event) {
        case .undo?: undoManager?.undo()
        case .redo?: undoManager?.redo()
        case nil: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// The first click is not lost on the app that was active.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

    // MARK: - No other windows

    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func complete(_ sender: Any?) {}
    override func quickLook(with event: NSEvent) {}
    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool { false }
}
