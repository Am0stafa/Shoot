import AppKit

/// Covers the editor while a voice-over is recorded. The video stays visible,
/// everything else is dimmed and out of reach, and the transport's place shows
/// what matters now: the microphone, the time, and how to stop.
final class VoiceoverOverlayView: NSView {
    var onStop: (() -> Void)?
    var onDiscard: (() -> Void)?

    private let session: VoiceoverSession
    /// Stays undimmed.
    private weak var stage: NSView?
    /// Where dragging still moves the window.
    private weak var titleBar: NSView?

    private let bar = NSView()
    private let dot = NSView()
    private let title = VideoEditorStyle.label("", size: 12.5, weight: .semibold)
    private let time = VideoEditorStyle.label("", size: 13)
    private let meter = VoiceoverLevelMeter()
    private let microphoneName: String
    private let detail = VideoEditorStyle.label("", size: 11.5, color: VideoEditorStyle.textSecondary)
    private let hears = NSButton(checkboxWithTitle: L("Hear the video"), target: nil, action: nil)
    private var discardButton: VideoPillButton!
    private var stopButton: VideoPillButton!
    /// The seconds until it starts, over the video.
    let count = VoiceoverCountView()

    init(session: VoiceoverSession, microphoneName: String, stage: NSView, transport: NSView, titleBar: NSView) {
        self.session = session
        self.microphoneName = microphoneName
        self.stage = stage
        self.titleBar = titleBar
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        discardButton = VideoPillButton(title: L("Cancel"), symbol: nil, target: self, action: #selector(discard))
        discardButton.toolTip = "Esc"
        stopButton = VideoPillButton(title: L("Stop"), symbol: "stop.fill", target: self, action: #selector(stop))
        stopButton.fill = Self.red
        stopButton.textColor = .white
        hears.target = self
        hears.action = #selector(hearsChanged)
        hears.state = session.hearsVideo ? .on : .off
        hears.attributedTitle = NSAttributedString(string: hears.title, attributes: [
            .font: VideoEditorStyle.font(12), .foregroundColor: VideoEditorStyle.textPrimary])
        hears.toolTip = L("Use headphones, or the microphone records the video's sound too.")
        hears.translatesAutoresizingMaskIntoConstraints = false
        time.font = VideoEditorStyle.mono(13, .semibold)
        layOut(over: stage, transport: transport)
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let red = NSColor(srgbRed: 0.90, green: 0.24, blue: 0.27, alpha: 1)

    /// Call it once it is in the view that holds the others.
    func attach(to root: NSView) {
        root.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: root.topAnchor), bottomAnchor.constraint(equalTo: root.bottomAnchor),
            leadingAnchor.constraint(equalTo: root.leadingAnchor), trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        NSLayoutConstraint.activate(placement)
    }

    private var placement: [NSLayoutConstraint] = []

    private func layOut(over stage: NSView, transport: NSView) {
        bar.wantsLayer = true
        bar.layer?.backgroundColor = VideoEditorStyle.panelRaised.cgColor
        bar.translatesAutoresizingMaskIntoConstraints = false
        dot.wantsLayer = true
        dot.layer?.backgroundColor = Self.red.cgColor
        dot.layer?.cornerRadius = 5
        dot.translatesAutoresizingMaskIntoConstraints = false
        for view in [title, time, detail] { view.setContentCompressionResistancePriority(.required, for: .horizontal) }
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let status = NSStackView(views: [dot, title, time, meter, detail])
        status.spacing = 10
        let actions = NSStackView(views: [hears, discardButton, stopButton])
        actions.spacing = 8
        actions.setCustomSpacing(18, after: hears)
        for stack in [status, actions] {
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(stack)
        }
        addSubview(bar)
        count.translatesAutoresizingMaskIntoConstraints = false
        addSubview(count)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 10), dot.heightAnchor.constraint(equalToConstant: 10),
            meter.widthAnchor.constraint(equalToConstant: 150), meter.heightAnchor.constraint(equalToConstant: 8),
            discardButton.heightAnchor.constraint(equalToConstant: 28), stopButton.heightAnchor.constraint(equalToConstant: 28),
            status.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            status.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            actions.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            actions.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            actions.leadingAnchor.constraint(greaterThanOrEqualTo: status.trailingAnchor, constant: 16),
            count.widthAnchor.constraint(equalToConstant: 148), count.heightAnchor.constraint(equalToConstant: 148),
        ])
        placement = [
            bar.leadingAnchor.constraint(equalTo: transport.leadingAnchor), bar.trailingAnchor.constraint(equalTo: transport.trailingAnchor),
            bar.topAnchor.constraint(equalTo: transport.topAnchor), bar.bottomAnchor.constraint(equalTo: transport.bottomAnchor),
            count.centerXAnchor.constraint(equalTo: stage.centerXAnchor), count.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
        ]
    }

    // MARK: What it shows

    func update() {
        let isRecording = session.state == .recording || session.state == .finishing
        meter.level = session.level
        dot.isHidden = !isRecording
        time.isHidden = !isRecording
        count.isHidden = true
        switch session.state {
        case .preparing: title.stringValue = L("Waiting for the microphone...")
        // The last number stays until the video moves: that is when to speak.
        case .countdown, .starting:
            title.stringValue = L("Get ready to speak")
            count.isHidden = false
            if case .countdown(let seconds) = session.state { count.number = seconds }
        case .recording, .finishing, .ended: title.stringValue = L("Recording voiceover")
        }
        time.stringValue = "\(VideoTransportBar.format(session.elapsed)) / \(VideoTransportBar.format(session.longest))"
        let isSilent = session.isSilent
        detail.stringValue = isSilent ? L("No sound from the microphone") : microphoneName
        detail.textColor = isSilent ? .systemOrange : VideoEditorStyle.textSecondary
        stopButton.isHidden = !isRecording
        discardButton.title = isRecording ? L("Discard") : L("Cancel")
    }

    @objc private func stop() { onStop?() }
    @objc private func discard() { onDiscard?() }
    @objc private func hearsChanged() { session.hearsVideo = hears.state == .on }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.5).setFill()
        let dimmed = NSBezierPath(rect: bounds)
        if let stage { dimmed.append(NSBezierPath(rect: convert(stage.bounds, from: stage))) }
        dimmed.windingRule = .evenOdd
        dimmed.fill()
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    // MARK: Keeps everything below out of reach

    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if let titleBar, titleBar.bounds.contains(titleBar.convert(event.locationInWindow, from: nil)) { window?.performDrag(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// The seconds until a voice-over starts, over the video.
final class VoiceoverCountView: NSView {
    var number = 0 {
        didSet {
            guard number != oldValue else { return }
            label.stringValue = "\(number)"
            setAccessibilityLabel(label.stringValue)
        }
    }
    private let label = VideoEditorStyle.label("", size: 84, weight: .bold, color: .white)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.6).cgColor
        layer?.cornerRadius = 30
        label.font = VideoEditorStyle.mono(84, .bold)
        label.alignment = .center
        addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// How loud the microphone is. Speech fills about two thirds of it.
private final class VoiceoverLevelMeter: NSView {
    var level: Float = 0 { didSet { if level != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// From 50 dB below full scale, where a quiet room is, to full scale.
    static func fill(for level: Float) -> CGFloat {
        guard level > 0 else { return 0 }
        return CGFloat(min(1, max(0, 1 + 20 * log10(level) / 50)))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let width = bounds.width * Self.fill(for: level)
        guard width > 0 else { return }
        // Red: louder than the microphone can record.
        let color = level >= 0.98 ? NSColor.systemRed : level > 0.7 ? NSColor.systemYellow : NSColor.systemGreen
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: max(bounds.height, width), height: bounds.height),
                     xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}
