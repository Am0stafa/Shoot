import AppKit

/// The window of the speaker notes: a strip with the title and the controls,
/// which also moves the window, above the text.
///
/// No recording shows it (`takeRole`), and it leaves the screen while macshot
/// takes a screenshot (`SpeakerNotesController.setHidden`). `sharingType` asks
/// other apps to leave it out too, but recent versions of macOS don't hold
/// those to it that use ScreenCaptureKit: a meeting that shares the whole
/// screen can show the notes.
final class SpeakerNotesPanel: NSPanel {
    let closeButton = NSButton()
    let playButton = NSButton()
    let smallerButton = NSButton()
    let largerButton = NSButton()
    let speedSlider = SpeakerNotesSlider()
    let opacitySlider = SpeakerNotesSlider()
    let scrollView = NSScrollView()
    let textView = SpeakerNotesTextView.make()

    /// ⌘W, and ⌘Q too: it would quit macshot in the middle of a take.
    var onClose: (() -> Void)?

    private let background = NSView()
    private let titleBar = SpeakerNotesTitleBar()
    private let grip = SpeakerNotesGrip()
    private let titleLabel = NSTextField(labelWithString: "")
    private let speedIcon = NSImageView()
    private let opacityIcon = NSImageView()
    private var hoverObservers: [HoverObserver] = []
    /// The title names the control under the pointer.
    private weak var hoveredControl: NSControl? { didSet { showTitle() } }
    private var notice: String? { didSet { showTitle() } }
    private var noticeTimer: Timer?
    private var acceptsKeyboard = false
    /// What is typed lands in the notes.
    private var hasKeyboard = false { didSet { showKeyboard() } }
    private var hadKeyboardUntil = -TimeInterval.infinity

    init(frame: NSRect) {
        // Without a title bar of its own: AppDelegate counts a titled window
        // as a reason to stay in the Dock and to keep the focus.
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = L("Speaker Notes")
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // As high as the recording controls, above the dimmed part of the
        // screen around the recorded area.
        level = .statusBar + 2
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        takeRole = .never
        sharingType = .none
        build()
        applyColors(opacity: 1)
        showTitle()
    }

    // MARK: - Keyboard

    /// Only a click into the text hands the keyboard over. AppKit can pick any
    /// window that accepts it, for instance when another one of macshot's
    /// closes, and the app being shown would lose what is typed.
    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { acceptsKeyboard = hasKeyboard || isOverText(event) }
        super.sendEvent(event)
    }

    private func isOverText(_ event: NSEvent) -> Bool {
        guard let content = contentView, let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)) else { return false }
        return hit.isDescendant(of: textView)
    }

    override func becomeKey() {
        super.becomeKey()
        hasKeyboard = true
    }

    override func resignKey() {
        super.resignKey()
        acceptsKeyboard = false
        hadKeyboardUntil = ProcessInfo.processInfo.systemUptime
        hasKeyboard = false
    }

    /// Whether what was typed at that time (since startup) went in here. Esc
    /// gives the keyboard back before everyone has heard of that key.
    func hadKeyboard(at time: TimeInterval) -> Bool { hasKeyboard || time <= hadKeyboardUntil }

    /// Hands the keyboard back to the app it was taken from, which has been
    /// active all along. It returns there only when this window leaves the
    /// screen. The window comes back in the same moment, with the number by
    /// which a take leaves it out.
    func giveBackKeyboard() {
        guard isKeyWindow else { return }
        makeFirstResponder(nil)
        orderOut(nil)
        acceptsKeyboard = false
        orderFrontRegardless()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        for character in ["w", "q"] where KeyboardShortcutMatcher.matches(event, character: character, modifiers: .command) {
            onClose?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - Title

    /// Says something in place of the title for a few seconds.
    func say(_ text: String) {
        notice = text
        noticeTimer?.invalidate()
        let timer = Timer(timeInterval: 4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.notice = nil }
        }
        RunLoop.main.add(timer, forMode: .common)
        noticeTimer = timer
    }

    var titleText: String { titleLabel.stringValue }

    private func showTitle() {
        titleLabel.stringValue = notice ?? hoveredControl?.accessibilityLabel()
            ?? (hasKeyboard ? L("Press Esc when done.") : title)
    }

    // MARK: - Look

    func applyColors(opacity: Double) {
        appearance = ToolbarLayout.appearance
        let icons = ToolbarLayout.iconColor
        background.layer?.backgroundColor = ToolbarLayout.bgColor.withAlphaComponent(opacity).cgColor
        for button in [closeButton, playButton, smallerButton, largerButton] { button.contentTintColor = icons }
        for icon in [speedIcon, opacityIcon] { icon.contentTintColor = icons.withAlphaComponent(0.55) }
        for slider in [speedSlider, opacitySlider] { slider.trackFillColor = ToolbarLayout.accentColor }
        titleLabel.textColor = icons.withAlphaComponent(0.75)
        grip.color = icons.withAlphaComponent(0.35)
        showKeyboard()
    }

    private func showKeyboard() {
        // Whoever clicked knows it by now, and the caret is in the way.
        textView.placeholder = hasKeyboard ? "" : L("Click here to type or paste your notes. macshot never records them.")
        let color = hasKeyboard ? ToolbarLayout.accentColor : ToolbarLayout.iconColor.withAlphaComponent(0.15)
        background.layer?.borderColor = color.cgColor
        background.layer?.borderWidth = hasKeyboard ? 1.5 : 0.5
        showTitle()
    }

    func showPlaying(_ isPlaying: Bool, canPlay: Bool) {
        playButton.image = Self.symbol(isPlaying ? "pause.fill" : "play.fill")
        playButton.setAccessibilityLabel(isPlaying ? L("Stop scrolling") : L("Start scrolling"))
        playButton.isEnabled = isPlaying || canPlay
        showTitle()
    }

    // MARK: - Set up

    private func build() {
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        contentView = background

        setUp(closeButton, symbol: "xmark", label: L("Close"))
        setUp(playButton, symbol: "play.fill", label: L("Start scrolling"))
        setUp(smallerButton, symbol: "textformat.size.smaller", label: L("Smaller text"))
        setUp(largerButton, symbol: "textformat.size.larger", label: L("Larger text"))
        setUp(speedSlider, icon: speedIcon, symbol: "hare.fill", label: L("Scrolling speed"), range: SpeakerNotesSettings.speeds)
        setUp(opacitySlider, icon: opacityIcon, symbol: "circle.lefthalf.filled", label: L("Opacity"), range: SpeakerNotesSettings.opacities)
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let controls = NSStackView(views: [closeButton, titleLabel, playButton, speedIcon, speedSlider,
                                           smallerButton, largerButton, opacityIcon, opacitySlider])
        controls.spacing = 4
        controls.setCustomSpacing(12, after: speedSlider)
        controls.setCustomSpacing(12, after: largerButton)
        controls.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 10)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = textView
        textView.setAccessibilityLabel(L("Speaker Notes"))

        for view in [titleBar, controls, scrollView, grip] { view.translatesAutoresizingMaskIntoConstraints = false }
        titleBar.addSubview(controls)
        background.addSubview(scrollView)
        background.addSubview(titleBar)
        background.addSubview(grip)
        NSLayoutConstraint.activate([
            titleBar.topAnchor.constraint(equalTo: background.topAnchor),
            titleBar.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            titleBar.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            titleBar.heightAnchor.constraint(equalToConstant: SpeakerNotesPlacement.titleHeight),
            controls.topAnchor.constraint(equalTo: titleBar.topAnchor),
            controls.bottomAnchor.constraint(equalTo: titleBar.bottomAnchor),
            controls.leadingAnchor.constraint(equalTo: titleBar.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: titleBar.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: titleBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -8),
            grip.rightAnchor.constraint(equalTo: background.rightAnchor),
            grip.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            grip.widthAnchor.constraint(equalToConstant: 16),
            grip.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    private func setUp(_ button: NSButton, symbol: String, label: String) {
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.imageScaling = .scaleProportionallyDown
        button.image = Self.symbol(symbol)
        button.refusesFirstResponder = true
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        explain(button, as: button)
    }

    private func setUp(_ slider: NSSlider, icon: NSImageView, symbol: String, label: String, range: ClosedRange<Double>) {
        slider.controlSize = .mini
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.isContinuous = true
        slider.refusesFirstResponder = true
        slider.setAccessibilityLabel(label)
        slider.widthAnchor.constraint(equalToConstant: 50).isActive = true
        icon.image = Self.symbol(symbol, size: 10)
        icon.setAccessibilityElement(false)
        explain(slider, as: slider)
        explain(icon, as: slider)
    }

    /// Names `control` in the title while the pointer is over `view`.
    private func explain(_ view: NSView, as control: NSControl) {
        hoverObservers.append(HoverObserver(view: view) { [weak self, weak control] hovered in
            self?.hoveredControl = hovered ? control : nil
        })
    }

    private static func symbol(_ name: String, size: CGFloat = 11) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold))
    }
}

/// The corner that resizes the window. Without a title bar of its own, macOS
/// gives a window no edges to take hold of.
private final class SpeakerNotesGrip: NSView {
    var color = NSColor.clear { didSet { needsDisplay = true } }
    private var start: (frame: NSRect, mouse: NSPoint)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        start = window.map { ($0.frame, NSEvent.mouseLocation) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let mouse = NSEvent.mouseLocation
        let offset = CGVector(dx: mouse.x - start.mouse.x, dy: mouse.y - start.mouse.y)
        window?.setFrame(SpeakerNotesPlacement.frame(start.frame, withCornerMovedBy: offset), display: true)
    }

    override func mouseUp(with event: NSEvent) { start = nil }

    override func draw(_ dirtyRect: NSRect) {
        let lines = NSBezierPath()
        for length in [4.0, 8] {
            lines.move(to: NSPoint(x: bounds.maxX - 4 - length, y: 4))
            lines.line(to: NSPoint(x: bounds.maxX - 4, y: 4 + length))
        }
        color.setStroke()
        lines.stroke()
    }
}

/// The strip with the controls. Wherever there is none, it moves the window.
private final class SpeakerNotesTitleBar: NSView {
    /// From the window's corner to where it was taken hold of.
    private var grip: NSPoint?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton || hit is NSSlider ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let mouse = NSEvent.mouseLocation
        grip = NSPoint(x: mouse.x - window.frame.minX, y: mouse.y - window.frame.minY)
    }

    // By hand, as the recording bar does: macOS would offer to tile a window
    // that is dragged to the top of the screen, which is where this one goes.
    override func mouseDragged(with event: NSEvent) {
        guard let grip else { return }
        let mouse = NSEvent.mouseLocation
        window?.setFrameOrigin(NSPoint(x: mouse.x - grip.x, y: mouse.y - grip.y))
    }

    override func mouseUp(with event: NSEvent) { grip = nil }
}

/// A slider that takes the first click, also while another app is active.
final class SpeakerNotesSlider: NSSlider {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
