import AppKit
import QuartzCore

/// The speaker notes: text that only the presenter sees, over whatever is
/// being shown. It stays above other windows on every Space and scrolls by
/// itself at the pace of the talk.
///
/// The window is made once and kept, so that closing it by mistake costs
/// neither the place in the text nor the undo history.
@MainActor
final class SpeakerNotesController: NSObject {
    private(set) var isOpen = false
    private(set) var panel: SpeakerNotesPanel?
    private(set) var scroller = SpeakerNotesScroller()
    /// Runs only while the text can move.
    private(set) var clock: SpeakerNotesClock?

    private let defaults: UserDefaults
    /// Put the window on screen and take it off, with regard to a take that
    /// runs.
    private let show: (NSWindow) -> Void
    private let hide: (NSWindow) -> Void
    /// They were opened or closed, from wherever.
    private let onChange: () -> Void
    private var settings = SpeakerNotesSettings()
    /// Off screen because macshot takes a screenshot.
    private var isHidden = false
    private var isScrolling = false
    private var saveTimer: Timer?
    private var textHover: HoverObserver?

    init(defaults: UserDefaults = .standard, show: @escaping (NSWindow) -> Void, hide: @escaping (NSWindow) -> Void,
         onChange: @escaping () -> Void) {
        self.defaults = defaults
        self.show = show
        self.hide = hide
        self.onChange = onChange
        super.init()
    }

    /// Whether what was typed at that time (since startup) went into the notes.
    func hadKeyboard(at time: TimeInterval) -> Bool { panel?.hadKeyboard(at: time) ?? false }

    // MARK: - On and off screen

    func toggle() {
        if isOpen { close() } else { open() }
    }

    func open() {
        guard !isOpen else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        isOpen = true
        placeOnScreen(panel)
        panel.layoutIfNeeded()
        applySettings(.stored(in: defaults))
        if !isHidden { show(panel) }
        onChange()
    }

    func close() {
        guard isOpen, let panel else { return }
        isOpen = false
        scroller.pause()
        save()
        leave(panel)
        onChange()
    }

    /// Off screen for as long as macshot takes a screenshot.
    func setHidden(_ isHidden: Bool) {
        guard isHidden != self.isHidden else { return }
        self.isHidden = isHidden
        guard isOpen, let panel else { return }
        if isHidden {
            leave(panel)
        } else {
            show(panel)
            followScroller()
        }
    }

    private func leave(_ panel: SpeakerNotesPanel) {
        // Nobody says that the pointer left a window that is gone.
        scroller.hold(false)
        followScroller()
        hide(panel)
    }

    private func placeOnScreen(_ panel: SpeakerNotesPanel) {
        guard let screen = NSScreen.preferred else { return }
        panel.setFrame(SpeakerNotesPlacement.frame(last: SpeakerNotesStore.frame(in: defaults),
                                                   displays: NSScreen.screens.map(\.frame), current: screen.visibleFrame),
                       display: true)
    }

    // MARK: - Set up

    private func makePanel() -> SpeakerNotesPanel {
        let panel = SpeakerNotesPanel(frame: NSRect(origin: .zero, size: SpeakerNotesPlacement.usualSize))
        panel.onClose = { [weak self] in self?.close() }
        panel.delegate = self
        for (control, action) in [(panel.closeButton, #selector(closeClicked)), (panel.playButton, #selector(playClicked)),
                                  (panel.smallerButton, #selector(smallerClicked)), (panel.largerButton, #selector(largerClicked)),
                                  (panel.speedSlider, #selector(speedChanged)), (panel.opacitySlider, #selector(opacityChanged))]
            as [(NSControl, Selector)] {
            control.target = self
            control.action = action
        }
        let text = panel.textView
        text.string = SpeakerNotesStore.text(in: defaults)
        text.delegate = self
        text.onEscape = { [weak panel] in panel?.giveBackKeyboard() }
        text.onTooLong = { [weak panel] in
            NSSound.beep()
            panel?.say(L("The notes can't get any longer."))
        }
        textHover = HoverObserver(view: panel.scrollView) { [weak self] in
            self?.scroller.hold($0)
            self?.followScroller()
        }
        clock = SpeakerNotesClock(view: panel.scrollView) { [weak self] in self?.showFrame(at: $0) }

        let center = NotificationCenter.default
        let clip = panel.scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        center.addObserver(self, selector: #selector(textMoved), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(measureText), name: NSView.frameDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(colorsChanged), name: .toolbarColorsDidChange, object: nil)
        center.addObserver(self, selector: #selector(save), name: NSApplication.willTerminateNotification, object: nil)
        return panel
    }

    // MARK: - Look

    private func applySettings(_ settings: SpeakerNotesSettings) {
        guard let panel else { return }
        self.settings = settings
        panel.speedSlider.doubleValue = settings.speed
        panel.opacitySlider.doubleValue = settings.opacity
        panel.applyColors(opacity: settings.opacity)
        applyFontSize()
    }

    private func applyFontSize() {
        guard let panel else { return }
        panel.textView.keepingPlace {
            panel.textView.setLook(fontSize: settings.fontSize, color: ToolbarLayout.iconColor, caret: ToolbarLayout.accentColor)
        }
        panel.smallerButton.isEnabled = settings.smallerFontSize != nil
        panel.largerButton.isEnabled = settings.largerFontSize != nil
        scroller.pointsPerSecond = settings.speed / 60 * SpeakerNotesTextView.lineHeight(fontSize: settings.fontSize)
        measureText()
    }

    /// Every change is kept at once; the others stay as they are stored.
    private func change(_ setting: WritableKeyPath<SpeakerNotesSettings, Double>, _ key: String, to value: Double) {
        settings[keyPath: setting] = value
        defaults.set(value, forKey: key)
    }

    @objc private func colorsChanged() { applySettings(settings) }

    // MARK: - Controls

    @objc private func closeClicked() { close() }

    /// Whoever starts the text goes on with the app being shown, and what is
    /// typed belongs there.
    @objc private func playClicked() {
        if scroller.isPlaying { scroller.pause() } else { scroller.play() }
        panel?.giveBackKeyboard()
        followScroller()
    }

    @objc private func smallerClicked() { changeFontSize(to: settings.smallerFontSize) }
    @objc private func largerClicked() { changeFontSize(to: settings.largerFontSize) }

    private func changeFontSize(to size: Double?) {
        guard let size else { return }
        change(\.fontSize, SpeakerNotesSettings.fontSizeKey, to: size)
        applyFontSize()
    }

    @objc private func speedChanged(_ slider: NSSlider) {
        change(\.speed, SpeakerNotesSettings.speedKey, to: slider.doubleValue)
        scroller.pointsPerSecond = settings.speed / 60 * SpeakerNotesTextView.lineHeight(fontSize: settings.fontSize)
    }

    @objc private func opacityChanged(_ slider: NSSlider) {
        change(\.opacity, SpeakerNotesSettings.opacityKey, to: slider.doubleValue)
        panel?.applyColors(opacity: settings.opacity)
    }

    // MARK: - Scrolling

    /// Looks how far the text can scroll, after it or the window changed. The
    /// window is laid out later than it is resized, so this follows the view.
    @objc private func measureText() {
        guard let panel else { return }
        panel.textView.fitHeight()
        let clip = panel.scrollView.contentView
        scroller.setEnd(Double(panel.textView.frame.height - clip.bounds.height))
        textMoved()
        followScroller()
    }

    private func followScroller() {
        panel?.showPlaying(scroller.isPlaying, canPlay: scroller.canPlay)
        clock?.isRunning = scroller.needsFrames && isOpen && !isHidden
    }

    func showFrame(at time: TimeInterval) {
        guard let panel else { return }
        scroller.advance(to: time)
        let clip = panel.scrollView.contentView
        // On whole pixels: anything between them blurs the text. At a reading
        // pace most frames change nothing.
        let scale = Double(panel.backingScaleFactor)
        let position = CGFloat((scroller.position * scale).rounded() / scale)
        if position != clip.bounds.minY {
            isScrolling = true
            clip.scroll(to: NSPoint(x: 0, y: position))
            panel.scrollView.reflectScrolledClipView(clip)
            isScrolling = false
        }
        if !scroller.isPlaying { followScroller() }
    }

    /// The text moved, and not by itself.
    @objc private func textMoved() {
        guard !isScrolling, let clip = panel?.scrollView.contentView else { return }
        scroller.wasMoved(to: Double(clip.bounds.minY), at: CACurrentMediaTime())
    }

    // MARK: - Saving

    private func saveSoon() {
        saveTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
        RunLoop.main.add(timer, forMode: .common)
        saveTimer = timer
    }

    @objc private func save() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard let panel else { return }
        SpeakerNotesStore.store(text: panel.textView.string, in: defaults)
        SpeakerNotesStore.store(frame: panel.frame, in: defaults)
    }
}

extension SpeakerNotesController: NSTextViewDelegate, NSWindowDelegate {
    func textDidChange(_ notification: Notification) {
        measureText()
        saveSoon()
    }

    func windowDidMove(_ notification: Notification) { if isOpen { saveSoon() } }
    func windowDidResize(_ notification: Notification) { if isOpen { saveSoon() } }
}

/// Calls once per frame of the display the notes are on, while it runs.
@MainActor
final class SpeakerNotesClock: NSObject {
    private let onFrame: (TimeInterval) -> Void
    private weak var view: NSView?
    /// Stops the running clock.
    private var stop: (() -> Void)?

    init(view: NSView, onFrame: @escaping (TimeInterval) -> Void) {
        self.view = view
        self.onFrame = onFrame
    }

    var isRunning: Bool {
        get { stop != nil }
        set {
            guard newValue != isRunning else { return }
            if newValue { start() } else {
                stop?()
                stop = nil
            }
        }
    }

    private func start() {
        guard let view else { return }
        if #available(macOS 14.0, *) {
            let link = view.displayLink(target: self, selector: #selector(linkFired))
            // Text at a reading pace gains nothing from 120 frames.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            stop = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.onFrame(CACurrentMediaTime()) }
            }
            RunLoop.main.add(timer, forMode: .common)
            stop = { timer.invalidate() }
        }
    }

    @available(macOS 14.0, *)
    @objc private func linkFired(_ link: CADisplayLink) { onFrame(link.targetTimestamp) }
}
