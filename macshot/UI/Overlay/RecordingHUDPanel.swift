import Cocoa

/// Floating recording control bar: stop, pause/resume, mark, speaker notes,
/// elapsed time, the microphone, hidden apps, restart, discard and a drag
/// handle. One bar serves a take and its restarts. Sits at `.statusBar + 2` so
/// it's above all recording overlays, and no recording ever shows it.
final class RecordingHUDPanel: NSPanel, RecordingTakeDisplay {

    /// A button was used. The bar only asks; it shows what it is told.
    var onAction: ((TakeAction) -> Void)?
    /// The speaker notes were asked for. They have nothing to do with the take.
    var onSpeakerNotes: (() -> Void)?
    var areNotesOpen = false { didSet { refresh() } }

    private enum Phase { case starting, recording, paused }
    private var phase = Phase.starting
    private var elapsedSeconds = 0
    /// Restart or Discard was asked for on a long take and waits for an answer.
    private var question: TakeConfirmation.Question?
    fileprivate(set) var userHasDragged = false

    /// Whether the take records a microphone, and whether the user has apps
    /// that no take records. Settled before each take: the bar keeps its
    /// width while one runs.
    var showsMicrophone = false { didSet { settleLayout() } }
    var showsHiddenApps = false { didSet { settleLayout() } }
    /// The bar has said by itself that no sound comes from the microphone.
    private var hasWarnedOfSilence = false
    /// Waits for the line next to the bar to be free.
    private var unsaidWarning: TakeExclusionState.Warning?
    private var hasJustMarked = false
    private var markedTimer: Timer?
    private(set) var layout = RecordingHUDLayout()
    private let stopButton = NSButton()
    private let pauseButton = NSButton()
    private let flagButton = NSButton()
    private let notesButton = NSButton()
    private let restartButton = NSButton()
    private let discardButton = NSButton()
    private let recordDot = RecordDotView()
    /// The elapsed time, or the words standing in for it.
    private let statusLabel = NSTextField(labelWithString: "")
    private let microphoneView = RecordingMicrophoneView()
    private let hiddenAppsView = RecordingHiddenAppsView()
    private let dragHandle = NSImageView()
    private let containerView = HUDContainerView()
    private let hint = RecordingHUDHintPanel()
    private var hoverObservers: [HoverObserver] = []
    private var hoverTimer: Timer?

    private static let timeFont = UIFonts.monospacedDigit(ofSize: 13, weight: .semibold)

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: layout.width, height: RecordingHUDLayout.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar + 2
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        takeRole = .never

        containerView.wantsLayer = true
        containerView.layer?.cornerRadius = 10
        containerView.panel = self
        containerView.layer?.borderWidth = 0.5
        contentView = containerView

        setUp(stopButton, symbol: "stop.fill", label: L("Stop Recording"), action: #selector(stopClicked)) { L("Stop Recording") }
        setUp(pauseButton, symbol: "pause.fill", label: L("Pause"), action: #selector(pauseClicked)) { [weak self] in
            self?.phase == .paused ? L("Resume") : L("Pause")
        }
        setUp(flagButton, symbol: "flag", label: L("Mark Moment"), action: #selector(flagClicked)) {
            L("Mark this moment for the editor")
        }
        setUp(notesButton, symbol: "note.text", label: L("Speaker Notes"), action: #selector(notesClicked)) { [weak self] in
            self?.areNotesOpen == true ? L("Hide your speaker notes") : L("Show your speaker notes")
        }
        setUp(restartButton, symbol: "arrow.counterclockwise", label: L("Restart Recording"),
              action: #selector(restartClicked)) { [weak self] in
            self?.instruction(for: .restart) ?? L("Start over. This recording goes to the Trash.")
        }
        setUp(discardButton, symbol: "trash", label: L("Discard Recording"), action: #selector(discardClicked)) { [weak self] in
            self?.instruction(for: .discard) ?? L("Stop and move this recording to the Trash.")
        }
        // Both ask first in a long take, and the answer is another click on the
        // same button: the end of a double-click isn't one.
        restartButton.ignoresMultiClick = true
        discardButton.ignoresMultiClick = true
        statusLabel.lineBreakMode = .byTruncatingTail
        containerView.addSubview(recordDot)
        containerView.addSubview(statusLabel)
        containerView.addSubview(microphoneView)
        explain(microphoneView) { [weak self] in self?.microphoneView.explanation ?? "" }
        containerView.addSubview(hiddenAppsView)
        explain(hiddenAppsView) { [weak self] in self?.hiddenAppsView.explanation ?? "" }
        dragHandle.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .medium))
        dragHandle.imageScaling = .scaleProportionallyDown
        containerView.addSubview(dragHandle)

        layoutControls()
        applyHUDColors()
        refresh()
        NotificationCenter.default.addObserver(
            self, selector: #selector(hudColorsChanged),
            name: .toolbarColorsDidChange, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var canBecomeKey: Bool { false }

    // MARK: - What the take tells the bar

    /// A take is being set up, the first one or a restart. Nothing on screen
    /// is recorded until `takeStarted()`, and the bar says so.
    func prepareForTake() {
        phase = .starting
        elapsedSeconds = 0
        question = nil
        hasWarnedOfSilence = false
        microphoneView.reset()
        update(exclusions: TakeExclusionState())
        markedTimer?.invalidate()
        hasJustMarked = false
        hideHint()
        refresh()
    }

    func takeStarted() {
        guard phase == .starting else { return }
        phase = .recording
        refresh()
    }

    func setPaused(_ paused: Bool) {
        guard phase != .starting else { return }
        phase = paused ? .paused : .recording
        refresh()
    }

    func update(elapsedSeconds: Int) {
        self.elapsedSeconds = elapsedSeconds
        refresh()
        sayWarning()
    }

    /// The button that was asked for turns red and stays under the pointer:
    /// a click on it is the answer.
    func show(_ question: TakeConfirmation.Question?) {
        self.question = question
        refresh()
        if let question { showHint(question.instruction) } else { hideHint() }
    }

    private func instruction(for action: TakeAction) -> String? {
        question?.action == action ? question?.instruction : nil
    }

    /// Once per take, as soon as the hint line is free, the bar says by
    /// itself that no sound comes from the microphone. The orange glyph stays
    /// for as long as that is so, and pointing at it tells.
    func update(microphone: MicrophoneState) {
        microphoneView.show(microphone)
        if !microphone.isSilent {
            if hintText == RecordingMicrophoneView.silenceWarning { hideHint() }
        } else if !hasWarnedOfSilence, hintText == nil {
            hasWarnedOfSilence = true
            showHint(RecordingMicrophoneView.silenceWarning, for: 8)
        }
    }

    /// The bar says a new warning by itself, once the line next to it is
    /// free. One the user has to do something about stays there until then.
    func update(exclusions: TakeExclusionState) {
        let previous = hiddenAppsView.state.warning, warning = exclusions.warning
        hiddenAppsView.show(exclusions)
        guard warning != previous else { return }
        if let previous, hintText == previous.text { hideHint() }
        unsaidWarning = warning?.isPending == false ? warning : nil
        hint.restingText = warning?.isPending == true ? warning?.text : nil
        sayWarning()
    }

    private func sayWarning() {
        guard let warning = unsaidWarning, hintText == nil else { return }
        unsaidWarning = nil
        showHint(warning.text, for: 8)
    }

    /// Shows for a moment that the mark was taken. Only the bar does: it is
    /// never in the recording, as the menu bar can be.
    func showMomentMarked(for seconds: TimeInterval = 1.5) {
        showHint(L("Moment marked"), for: seconds)
        hasJustMarked = true
        refresh()
        markedTimer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hasJustMarked = false
                self?.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        markedTimer = timer
    }

    /// Position relative to a screen-space rect. Tries above the rect first,
    /// falls back to below if it would go off screen.
    func positionOnScreen(relativeTo screenRect: NSRect, screen: NSScreen?) {
        let w = frame.width
        let h = frame.height
        let gap: CGFloat = 8

        var pillX = screenRect.maxX - w - gap
        var pillY = screenRect.maxY + gap  // above selection

        if let screen = screen {
            let vis = screen.visibleFrame
            // If above would be off screen, place below
            if pillY + h > vis.maxY {
                pillY = screenRect.minY - h - gap
            }
            // Clamp horizontal
            pillX = max(vis.minX + 4, min(pillX, vis.maxX - w - 4))
            // Clamp vertical
            pillY = max(vis.minY + 4, min(pillY, vis.maxY - h - 4))
        }

        setFrameOrigin(NSPoint(x: pillX, y: pillY))
    }

    // MARK: - On and off screen

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        // The hint line comes along from the start, still empty: a window that
        // opens during a take has to wait until the take leaves it out.
        if hint.parent == nil { addChildWindow(hint, ordered: .above) }
        placeHint()
    }

    override func close() {
        hoverTimer?.invalidate()
        markedTimer?.invalidate()
        removeChildWindow(hint)
        hint.close()
        super.close()
    }

    private func placeHint() {
        hint.place(nextTo: frame, in: screen?.visibleFrame)
    }

    private func showHint(_ text: String, for seconds: TimeInterval? = nil) {
        hoverTimer?.invalidate()
        placeHint()
        hint.show(text, for: seconds)
    }

    private func hideHint() {
        hoverTimer?.invalidate()
        hint.hide()
    }

    /// The hint line's text, or nil while it is empty.
    var hintText: String? { hint.text }

    // MARK: - Set up

    /// - Parameter explanation: The hint shown while the pointer rests on the
    ///   button, asked for then because it can depend on the take.
    private func setUp(_ button: NSButton, symbol: String, label: String, action: Selector,
                       explanation: @escaping () -> String) {
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.imageScaling = .scaleProportionallyDown
        button.image = Self.symbol(symbol)
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        containerView.addSubview(button)
        explain(button, with: explanation) { [weak button] hovered in
            guard let button else { return }
            let highlighted = hovered && button.isEnabled
            button.layer?.backgroundColor = highlighted ? ToolbarLayout.iconColor.withAlphaComponent(0.12).cgColor : nil
        }
    }

    /// Explains `view` in the hint line once the pointer rests on it.
    private func explain(_ view: NSView, with explanation: @escaping () -> String,
                         onHover: @escaping (Bool) -> Void = { _ in }) {
        hoverObservers.append(HoverObserver(view: view) { [weak self, weak view] hovered in
            onHover(hovered)
            guard let self else { return }
            self.hideHint()
            guard hovered else { return }
            let timer = Timer(timeInterval: 0.5, repeats: false) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, let view, !view.isHiddenOrHasHiddenAncestor else { return }
                    self.showHint(explanation())
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.hoverTimer = timer
        })
    }

    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
    }

    private func settleLayout() {
        let settled = RecordingHUDLayout(showsMicrophone: showsMicrophone, showsHiddenApps: showsHiddenApps)
        guard settled != layout else { return }
        layout = settled
        layoutControls()
        refresh()
    }

    private func layoutControls() {
        setContentSize(NSSize(width: layout.width, height: RecordingHUDLayout.height))
        containerView.frame = NSRect(x: 0, y: 0, width: layout.width, height: RecordingHUDLayout.height)
        stopButton.frame = layout.stop
        pauseButton.frame = layout.pause
        flagButton.frame = layout.flag
        notesButton.frame = layout.notes
        recordDot.frame = layout.dot
        if let microphone = layout.microphone { microphoneView.frame = microphone }
        if let hiddenApps = layout.hiddenApps { hiddenAppsView.frame = hiddenApps }
        restartButton.frame = layout.restart
        discardButton.frame = layout.discard
        dragHandle.frame = layout.handle
    }

    // MARK: - Appearance

    @objc private func hudColorsChanged() {
        applyHUDColors()
        refresh()
    }

    private func applyHUDColors() {
        containerView.layer?.backgroundColor = ToolbarLayout.bgColor.withAlphaComponent(0.94).cgColor
        containerView.layer?.borderColor = ToolbarLayout.iconColor.withAlphaComponent(0.1).cgColor
        for button in [stopButton, pauseButton] { button.contentTintColor = ToolbarLayout.iconColor }
        dragHandle.contentTintColor = ToolbarLayout.iconColor.withAlphaComponent(0.35)
        statusLabel.textColor = ToolbarLayout.iconColor
        microphoneView.applyColors()
        hiddenAppsView.applyColors()
        containerView.needsDisplay = true
        hint.applyColors()
    }

    /// Puts the bar in step with the take: one place decides what every
    /// control shows.
    private func refresh() {
        let message: String? = question?.title ?? (phase == .starting ? L("Starting…") : nil)
        let asksToRestart = question?.action == .restart
        switch phase {
        case .starting: recordDot.style = .waiting
        case .recording: recordDot.style = .recording
        case .paused: recordDot.style = .paused
        }
        pauseButton.isEnabled = phase != .starting
        pauseButton.image = Self.symbol(phase == .paused ? "play.fill" : "pause.fill")
        pauseButton.setAccessibilityLabel(phase == .paused ? L("Resume") : L("Pause"))
        flagButton.isEnabled = phase != .starting
        flagButton.image = Self.symbol(hasJustMarked ? "flag.fill" : "flag")
        flagButton.contentTintColor = hasJustMarked ? ToolbarLayout.accentColor : ToolbarLayout.iconColor
        notesButton.contentTintColor = areNotesOpen ? ToolbarLayout.accentColor : ToolbarLayout.iconColor
        microphoneView.isHidden = layout.microphone == nil || message != nil
        microphoneView.isPaused = phase == .paused
        hiddenAppsView.isHidden = layout.hiddenApps == nil || message != nil
        restartButton.isHidden = message != nil && !asksToRestart
        restartButton.contentTintColor = asksToRestart ? .systemRed : ToolbarLayout.iconColor
        discardButton.contentTintColor = question?.action == .discard ? .systemRed : ToolbarLayout.iconColor

        statusLabel.stringValue = message ?? RecordingTimeText.string(seconds: elapsedSeconds)
        let room = message == nil ? layout.time : layout.message(upTo: asksToRestart ? layout.restart : layout.discard)
        statusLabel.font = message.map { Self.font(for: $0, width: room.width) } ?? Self.timeFont
        statusLabel.sizeToFit()
        statusLabel.frame = NSRect(x: room.minX, y: ((room.height - statusLabel.frame.height) / 2).rounded(),
                                   width: room.width, height: statusLabel.frame.height)
    }

    /// The largest font, down to a readable minimum, at which `text` fits.
    private static func font(for text: String, width: CGFloat) -> NSFont {
        // A label insets its text by 2 points on each side.
        let sizes = stride(from: CGFloat(12), through: 9, by: -0.5)
        let fitting = sizes.first { size in
            let font = NSFont.systemFont(ofSize: size, weight: .medium)
            return (text as NSString).size(withAttributes: [.font: font]).width <= width - 4
        }
        return .systemFont(ofSize: fitting ?? 9, weight: .medium)
    }

    // MARK: - Actions

    @objc private func stopClicked() { ask(.stop) }
    @objc private func pauseClicked() { ask(.togglePause) }
    @objc private func flagClicked() { ask(.markMoment) }
    @objc private func notesClicked() {
        hideHint()
        onSpeakerNotes?()
    }
    @objc private func restartClicked() { ask(.restart) }
    @objc private func discardClicked() { ask(.discard) }

    private func ask(_ action: TakeAction) {
        hideHint()
        onAction?(action)
    }
}

// MARK: - Pieces

/// The recording light: red while recording, orange while paused, a grey ring
/// until the first frame is recorded.
private final class RecordDotView: NSView {
    enum Style { case waiting, recording, paused }
    var style = Style.waiting { didSet { if style != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        switch style {
        case .waiting:
            ToolbarLayout.iconColor.withAlphaComponent(0.5).setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ring.stroke()
        case .recording:
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        case .paused:
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
    }
}

// MARK: - Container view (drag handle + separator)

private class HUDContainerView: NSView {
    weak var panel: RecordingHUDPanel?
    private var dragOffset: NSPoint = .zero  // offset from panel origin to mouse at drag start
    private var isDragging = false
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .cursorUpdate], owner: self, userInfo: nil)
        addTrackingArea(trackingArea!)
    }

    override func cursorUpdate(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        if isInDragZone(localPoint) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        if isInDragZone(localPoint) {
            isDragging = true
            // Store offset from mouse to panel origin — used for absolute positioning
            let mouseScreen = NSEvent.mouseLocation
            let panelOrigin = panel?.frame.origin ?? .zero
            dragOffset = NSPoint(x: mouseScreen.x - panelOrigin.x, y: mouseScreen.y - panelOrigin.y)
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let panel = panel else { return }
        panel.userHasDragged = true
        // Absolute positioning from screen coords — no delta accumulation, no drift
        let mouseScreen = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: mouseScreen.x - dragOffset.x, y: mouseScreen.y - dragOffset.y))
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            let localPoint = convert(event.locationInWindow, from: nil)
            if isInDragZone(localPoint) {
                NSCursor.openHand.set()
            }
        }
    }

    private func isInDragZone(_ localPoint: NSPoint) -> Bool {
        panel?.layout.dragZone.contains(localPoint) ?? false
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let panel else { return }
        // Draw a subtle separator before the drag handle
        let sepX = panel.layout.separatorX
        ToolbarLayout.iconColor.withAlphaComponent(0.12).setStroke()
        let sep = NSBezierPath()
        sep.move(to: NSPoint(x: sepX, y: 6))
        sep.line(to: NSPoint(x: sepX, y: bounds.height - 6))
        sep.lineWidth = 0.5
        sep.stroke()
    }
}
