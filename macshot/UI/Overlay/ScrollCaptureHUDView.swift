import Cocoa

/// The bar of a running scroll capture: how long the image is, Undo, Auto Scroll
/// and Done, and a line that says what keeps the capture from going on.
final class ScrollCaptureHUDView: NSView {

    enum Control: CaseIterable { case undo, autoScroll, done }

    var onControl: ((Control) -> Void)?

    /// What it says, in the user's language.
    struct Texts {
        var title = L("Scroll Capture")
        var autoScroll = L("Auto Scroll")
        var scrolling = L("Scrolling...")
        var done = L("Done")
        var message: @MainActor (ScrollCaptureStatus.Message) -> String = { ScrollCaptureHUDView.text(for: $0) }
    }
    var texts = Texts() { didSet { refresh() } }

    private(set) var status = ScrollCaptureStatus()
    private var backingScale: CGFloat = 2
    /// Whether the message goes above the buttons (`ScrollCaptureHUDPanel.position`).
    var messageIsOnTop = false { didSet { if messageIsOnTop != oldValue { layoutControls() } } }

    private let infoLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let messageIcon = NSImageView()
    private let undoButton = NSButton()
    private let autoScrollButton = NSButton()
    private let doneButton = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = ToolbarLayout.cornerRadius
        layer?.borderWidth = 0.5

        // Digits of equal width: the label must not dance while the page scrolls.
        infoLabel.font = UIFonts.monospacedDigit(ofSize: 12, weight: .medium)
        infoLabel.lineBreakMode = .byTruncatingTail
        messageLabel.font = .systemFont(ofSize: 11, weight: .medium)
        messageLabel.isSelectable = false
        messageIcon.imageScaling = .scaleProportionallyDown
        for view in [infoLabel, messageIcon, messageLabel] { addSubview(view) }

        undoButton.title = ""
        undoButton.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        for (control, button) in buttons {
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = control == .undo ? 5 : ScrollCaptureHUDLayout.buttonHeight / 2
            button.target = self
            button.action = #selector(clicked(_:))
            addSubview(button)
        }
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(hudColorsChanged), name: .toolbarColorsDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    private var buttons: [(control: Control, button: NSButton)] {
        [(.undo, undoButton), (.autoScroll, autoScrollButton), (.done, doneButton)]
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let control = buttons.first(where: { $0.button === sender })?.control else { return }
        onControl?(control)
    }

    // MARK: - What it shows

    func show(_ status: ScrollCaptureStatus, backingScale: CGFloat) {
        self.status = status
        self.backingScale = max(1, backingScale)
        refresh()
    }

    /// One plain sentence for what the user has to know.
    static func text(for message: ScrollCaptureStatus.Message) -> String {
        switch message {
        case .covered: return L("Another window is in the way. Bring the page back to continue.")
        case .lost: return L("The page moved too far. Scroll back to where the image ends.")
        case .cannotScroll: return L("Auto Scroll can't move this page. Scroll it yourself, then press Done.")
        case .needsPermission:
            let permission = AppPermission.accessibility
            return String(format: L("Auto Scroll needs the “%@” permission in System Settings. You can scroll yourself instead."),
                          permission.nameInSettings() ?? permission.title)
        case .nearLimit: return L("Almost at the maximum length. The capture ends there and keeps everything.")
        }
    }

    /// What a button does, with its keys, for the line beside the bar.
    func explanation(of control: Control) -> String {
        switch control {
        case .undo: return "\(L("Undo last part")) (⌃⌥Z)"
        case .autoScroll: return "\(status.isAutoScrolling ? L("Stop Auto Scroll") : L("Auto Scroll")) (⌃⌥A)"
        case .done: return L("Finish and keep the image. Esc discards it.")
        }
    }

    /// The button at a point of this view.
    func control(at point: NSPoint) -> Control? {
        buttons.first { $0.button.frame.contains(point) && $0.button.isEnabled }?.control
    }

    var hovered: Control? { didSet { if hovered != oldValue { applyColors() } } }

    @objc private func hudColorsChanged() { applyColors() }

    private func refresh() {
        infoLabel.stringValue = info(for: status.pixelSize)
        undoButton.isEnabled = status.canUndo
        messageLabel.stringValue = status.message.map(texts.message) ?? ""
        messageIcon.image = status.message.flatMap { message in
            NSImage(systemSymbolName: message == .covered ? "pause.circle.fill" : "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        }
        messageLabel.isHidden = status.message == nil
        messageIcon.isHidden = status.message == nil
        for (control, button) in buttons {
            button.setAccessibilityLabel(control == .undo ? L("Undo last part") : control == .autoScroll ? texts.autoScroll : texts.done)
            button.setAccessibilityHelp(explanation(of: control))
        }
        applyColors()
        layoutControls()
    }

    private func info(for pixelSize: CGSize) -> String {
        let width = Int(pixelSize.width / backingScale), height = Int(pixelSize.height / backingScale)
        guard width > 0, height > 0 else { return texts.title }
        // Marked as one left-to-right piece: in Arabic and Hebrew the two numbers would change places.
        return "\(texts.title)  ·  \u{2066}\(width)×\(height)\u{2069}"
    }

    // MARK: - Appearance

    private func applyColors() {
        appearance = ToolbarLayout.appearance
        let ink = ToolbarLayout.iconColor
        layer?.backgroundColor = ToolbarLayout.bgColor.cgColor
        layer?.borderColor = ink.withAlphaComponent(0.12).cgColor
        infoLabel.textColor = ink
        messageLabel.textColor = ink
        messageIcon.contentTintColor = .systemOrange
        undoButton.contentTintColor = ink
        for (control, button) in buttons {
            let isHovered = hovered == control
            var fill: NSColor? = isHovered ? ink.withAlphaComponent(0.12) : nil, text = ink
            switch control {
            case .undo:
                break
            case .autoScroll where status.isAutoScrolling:
                (fill, text) = (NSColor.systemOrange.withAlphaComponent(isHovered ? 1 : 0.88), .black)
            case .autoScroll:
                fill = ink.withAlphaComponent(isHovered ? 0.22 : 0.14)
            case .done:
                let accent = ToolbarLayout.accentColor
                (fill, text) = (accent.withAlphaComponent(isHovered ? 1 : 0.9), Self.ink(on: accent))
            }
            button.layer?.backgroundColor = fill?.cgColor
            if control != .undo {
                button.attributedTitle = NSAttributedString(string: title(of: control), attributes: Self.titleAttributes(color: text))
            }
        }
    }

    /// Black or white, whichever is easier to read on `color`.
    static func ink(on color: NSColor) -> NSColor {
        guard let color = color.usingColorSpace(.sRGB) else { return .white }
        func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        return 1.05 / (luminance + 0.05) >= (luminance + 0.05) / 0.05 ? .white : .black
    }

    private static func titleAttributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        return [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: color, .paragraphStyle: style]
    }

    private func title(of control: Control) -> String {
        switch control {
        case .undo: return ""
        case .autoScroll: return status.isAutoScrolling ? texts.scrolling : texts.autoScroll
        case .done: return texts.done
        }
    }

    // MARK: - Layout

    private(set) var layout = ScrollCaptureHUDLayout(infoWidth: 0, autoScrollWidth: 0, doneWidth: 0, messageHeight: nil)

    private func layoutControls() {
        func width(_ text: String, _ font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        let bold = NSFont.systemFont(ofSize: 12, weight: .semibold)
        // Room for as many digits as an image can have. A label insets its text by 2 points on each side.
        let longest = "\(texts.title)  ·  0000×000000"
        layout = ScrollCaptureHUDLayout(
            infoWidth: width(longest, UIFonts.monospacedDigit(ofSize: 12, weight: .medium)) + 4,
            autoScrollWidth: max(width(texts.autoScroll, bold), width(texts.scrolling, bold)) + 24,
            doneWidth: max(56, width(texts.done, bold) + 24),
            messageHeight: status.message == nil ? nil : { [messageLabel] room in
                messageLabel.preferredMaxLayoutWidth = room
                return messageLabel.sizeThatFits(NSSize(width: room, height: .greatestFiniteMagnitude)).height
            },
            messageIsOnTop: messageIsOnTop)
        setFrameSize(layout.size)
        for (control, button) in buttons {
            button.frame = control == .undo ? layout.undo : control == .autoScroll ? layout.autoScroll : layout.done
        }
        let height = ceil(infoLabel.intrinsicContentSize.height)
        infoLabel.frame = NSRect(x: layout.info.minX, y: (layout.info.midY - height / 2).rounded(), width: layout.info.width, height: height)
        if let message = layout.message, let icon = layout.icon {
            messageLabel.frame = message
            messageIcon.frame = icon
        }
    }
}

/// The HUD in a window of its own, so that it takes clicks while they go through
/// the overlay, and is never in a frame: those show what is behind the overlay.
final class ScrollCaptureHUDPanel: NSPanel {

    let hudView = ScrollCaptureHUDView()
    /// Above the overlay (257), which would hide it, and the live preview (258).
    static let aboveOverlay = NSWindow.Level(259)
    private let hint = RecordingHUDHintPanel()
    private var hoverTimer: Timer?
    private var hoveredSince: (control: ScrollCaptureHUDView.Control, time: TimeInterval)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 36),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = Self.aboveOverlay
        // Below the overlay the line would be in the frames.
        hint.level = Self.aboveOverlay
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Like the overlay's: the page may be in a full-screen window.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView()
        contentView = container
        container.addSubview(hudView)
        NotificationCenter.default.addObserver(self, selector: #selector(hudColorsChanged), name: .toolbarColorsDidChange, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func hudColorsChanged() { hint.applyColors() }

    // Never become key: clicking the HUD shouldn't steal focus from the app
    // underneath (matches RecordingHUDPanel). Buttons still work via the
    // nonactivating panel + acceptsFirstMouse.
    override var canBecomeKey: Bool { false }

    override func orderFront(_ sender: Any?) {
        super.orderFront(sender)
        if hint.parent == nil { addChildWindow(hint, ordered: .above) }
        guard hoverTimer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerIs(at: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime) }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    override func close() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        removeChildWindow(hint)
        hint.close()
        super.close()
    }

    /// Explains the button the pointer rests on. Neither tooltips nor hover events
    /// can be relied on here: macshot is in the background, and pointer movements
    /// are kept from every app while a capture runs (`ScrollCaptureControls`).
    func pointerIs(at location: NSPoint, now: TimeInterval) {
        let point = hudView.convert(convertPoint(fromScreen: location), from: nil)
        let control = frame.contains(location) ? hudView.control(at: point) : nil
        hudView.hovered = control
        guard let control else {
            hoveredSince = nil
            if hint.text != nil { hint.hide() }
            return
        }
        if hoveredSince?.control != control {
            hoveredSince = (control, now)
            if hint.text != nil { hint.hide() }
        }
        guard let since = hoveredSince?.time, now - since >= 0.5 else { return }
        let text = hudView.explanation(of: control)
        guard hint.text != text else { return }
        hint.place(nextTo: frame, in: screen?.visibleFrame)
        hint.show(text)
    }

    var hintText: String? { hint.text }

    /// Where the HUD goes for a given selection.
    ///
    /// Below the selection when there's room, above it otherwise — and always
    /// on screen and clear of the camera housing. A full-height selection (the
    /// common case for scroll capture) leaves no room either side, and the
    /// fallback used to put the HUD at the very top of the display, where the
    /// notch swallowed the Auto Scroll and Stop buttons.
    ///
    /// `topInset` is the display's `safeAreaInsets.top`: 0 on a display with no
    /// notch, the height of the camera housing otherwise.
    static func hudFrame(size: NSSize,
                         selectionScreenRect selection: NSRect,
                         screenFrame: NSRect,
                         visibleFrame: NSRect,
                         topInset: CGFloat) -> NSRect {
        let margin: CGFloat = 4
        let gap: CGFloat = 6

        var y = selection.minY - size.height - gap
        if y < visibleFrame.minY + margin {
            y = selection.maxY + gap
        }

        // The highest the HUD may reach: below the notch band when there is
        // one, otherwise just under the menu bar.
        let topLimit = topInset > 0
            ? screenFrame.maxY - topInset - margin
            : visibleFrame.maxY - margin
        y = min(y, topLimit - size.height)
        y = max(y, visibleFrame.minY + margin)

        var x = selection.midX - size.width / 2
        x = max(visibleFrame.minX + margin, min(x, visibleFrame.maxX - size.width - margin))

        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Where the HUD goes when it has grown by a message from `row`, the frame of
    /// its buttons alone, so that they stay where they are.
    /// - Returns: the frame, and whether the message goes above the buttons.
    static func grown(from row: NSRect, to height: CGFloat, in visible: NSRect) -> (frame: NSRect, messageIsOnTop: Bool) {
        let below = NSRect(x: row.minX, y: row.maxY - height, width: row.width, height: height)
        if below.minY >= visible.minY { return (below, false) }
        return (NSRect(x: row.minX, y: row.minY, width: row.width, height: height), true)
    }

    func position(relativeTo selectionRect: NSRect, in overlayWindow: NSWindow) {
        let selection = overlayWindow.convertToScreen(selectionRect)
        let screen = overlayWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? selection
        // Placed without a message, so that one coming and going moves nothing.
        let row = Self.hudFrame(
            size: NSSize(width: hudView.layout.size.width, height: ScrollCaptureHUDLayout.rowHeight), selectionScreenRect: selection,
            screenFrame: screen?.frame ?? selection, visibleFrame: visible, topInset: screen?.safeAreaInsets.top ?? 0)
        let (frame, messageIsOnTop) = Self.grown(from: row, to: hudView.layout.size.height, in: visible)
        hudView.messageIsOnTop = messageIsOnTop
        hudView.setFrameOrigin(.zero)
        guard frame != self.frame else { return }
        setFrame(frame, display: true)
        contentView?.frame = NSRect(origin: .zero, size: frame.size)
    }
}
