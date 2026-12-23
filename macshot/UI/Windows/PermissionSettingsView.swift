import AppKit

/// Settings › Permissions: what each permission is for, whether macshot has
/// it, and a button that helps.
///
/// It only reads, so opening it never makes macOS ask. It reads again when
/// macshot or its window comes forward, and every second or so while it is on
/// screen, because a switch in System Settings can be flipped right beside it.
/// Behind another tab or in a closed window it does nothing.
final class PermissionSettingsView: NSStackView {
    typealias States = [AppPermission: AppPermission.State]

    private let read: @MainActor () -> States
    private let perform: @MainActor (AppPermission, AppPermission.Action) -> Void
    private let isOnScreen: @MainActor (NSWindow) -> Bool
    private var rows: [PermissionRow] = []
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    /// Whether it keeps reading.
    var isLive: Bool { timer != nil }

    init(read: @escaping @MainActor () -> States = { AppPermission.currentStates() },
         perform: @escaping @MainActor (AppPermission, AppPermission.Action) -> Void = { PermissionSettingsView.perform($0, $1) },
         isOnScreen: @escaping @MainActor (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }) {
        self.read = read
        self.perform = perform
        self.isOnScreen = isOnScreen
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 7

        add(note(L("macshot only needs Screen Recording. macOS asks for the others when you first use something that needs them.")))
        for permission in AppPermission.allCases {
            let row = PermissionRow(permission) { [weak self] action in
                self?.perform(permission, action)
                self?.update()
            }
            add(separator())
            add(row)
            rows.append(row)
        }
        add(separator())
        add(note(L("Is macshot already turned on in System Settings, but not here? Select it there, remove it with the minus button (−), then allow it here again.")))
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        timer?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func add(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    private func note(_ text: String) -> NSTextField {
        let note = NSTextField(wrappingLabelWithString: text)
        note.isSelectable = false
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        return note
    }

    private func separator() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    static func perform(_ permission: AppPermission, _ action: AppPermission.Action) {
        switch action {
        case .ask: permission.ask()
        case .askAndOpenSettings:
            permission.ask()
            permission.openSettings()
        case .showGuide: (NSApp.delegate as? AppDelegate)?.showOnboarding()
        case .openSettings: permission.openSettings()
        }
    }

    // MARK: - Staying current

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let window {
            for (name, object) in [(NSApplication.didBecomeActiveNotification, nil),
                                   (NSWindow.didBecomeKeyNotification, window),
                                   (NSWindow.didChangeOcclusionStateNotification, window)] as [(Notification.Name, Any?)] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                })
            }
        }
        // Also in a window that is still on its way up, or it would come up empty.
        update(evenHidden: window != nil)
    }

    private func update(evenHidden: Bool = false) {
        let isVisible = window.map(isOnScreen) ?? false
        if isVisible || evenHidden {
            let states = read()
            for row in rows { row.show(states[row.permission] ?? .off) }
        }
        guard isVisible != isLive else { return }
        timer?.invalidate()
        timer = !isVisible ? nil : .scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }
}

/// One permission: its name and purpose on the left, its state above the
/// button on the right.
private final class PermissionRow: NSStackView {
    let permission: AppPermission
    private let click: (AppPermission.Action) -> Void
    private var state: AppPermission.State?

    private let purpose = NSTextField(wrappingLabelWithString: "")
    private let stateIcon = NSImageView()
    private let stateLabel = NSTextField(labelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)

    init(_ permission: AppPermission, click: @escaping (AppPermission.Action) -> Void) {
        self.permission = permission
        self.click = click
        super.init(frame: .zero)

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: permission.symbolName, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 17, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        icon.widthAnchor.constraint(equalToConstant: 26).isActive = true

        let title = NSTextField(labelWithString: permission.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        purpose.isSelectable = false
        purpose.font = .systemFont(ofSize: 11)
        purpose.textColor = .secondaryLabelColor
        purpose.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [title, purpose])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setHuggingPriority(.fittingSizeCompression, for: .horizontal)

        stateIcon.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        stateIcon.setAccessibilityElement(false)
        stateLabel.font = .systemFont(ofSize: 11)
        let status = NSStackView(views: [stateIcon, stateLabel])
        status.spacing = 4
        button.controlSize = .small
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        button.target = self
        button.action = #selector(clicked)
        let side = NSStackView(views: [status, button])
        side.orientation = .vertical
        side.alignment = .trailing
        side.spacing = 5
        side.setHuggingPriority(.required, for: .horizontal)

        orientation = .horizontal
        distribution = .fill
        alignment = .top
        spacing = 10
        for view in [icon, text, side] { addArrangedSubview(view) }
        setCustomSpacing(20, after: text)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(permission.title)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func clicked() {
        guard let state else { return }
        click(permission.action(for: state))
    }

    func show(_ state: AppPermission.State) {
        guard state != self.state else { return }
        self.state = state
        purpose.stringValue = permission.note(for: state)
        let look = permission.look(for: state)
        stateLabel.stringValue = look.text
        stateLabel.textColor = state == .granted ? .labelColor : .secondaryLabelColor
        stateIcon.image = NSImage(systemSymbolName: look.symbolName, accessibilityDescription: nil)
        stateIcon.contentTintColor = look.color
        button.title = permission.action(for: state).title
        // Tab goes from button to button, past the names beside them.
        button.setAccessibilityLabel("\(button.title) \(permission.title)")
    }
}

// MARK: - What a row says

extension AppPermission {
    /// The names System Settings uses.
    var title: String {
        switch self {
        case .screenRecording: return L("Screen Recording")
        case .accessibility: return L("Accessibility")
        case .inputMonitoring: return L("Input Monitoring")
        case .microphone: return L("Microphone")
        case .camera: return L("Camera")
        case .speechRecognition: return L("Speech Recognition")
        }
    }

    var purpose: String {
        switch self {
        case .screenRecording: return L("Needed for every screenshot and every recording.")
        case .accessibility: return L("Scrolls other apps for scroll capture, and finds the buttons and other parts of a window to snap to.")
        case .inputMonitoring: return L("Shows mouse clicks and pressed keys in recordings.")
        case .microphone: return L("Adds your voice to recordings.")
        case .camera: return L("Adds your webcam to recordings.")
        case .speechRecognition: return L("Turns what is said in a recording into captions, on this Mac.")
        }
    }

    var symbolName: String {
        switch self {
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .accessibility: return "figure.stand"
        case .inputMonitoring: return "keyboard"
        case .microphone: return "mic"
        case .camera: return "video"
        case .speechRecognition: return "captions.bubble"
        }
    }

    /// What System Settings calls its list, where nobody would look for `title`:
    /// macOS 27 made "Device Control and Data Access" out of Accessibility.
    /// System Settings is asked itself, so the name is right on every macOS and
    /// in the language it shows.
    func nameInSettings(from page: Bundle? = AppPermission.settingsPage) -> String? {
        let key = "ACCESSIBILITY"
        guard self == .accessibility, let name = page?.localizedString(forKey: key, value: nil, table: nil),
              name != key, name != title else { return nil }
        return name
    }

    /// The page of System Settings › Privacy & Security.
    nonisolated static var settingsPage: Bundle? { Bundle(path: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex") }

    /// A sentence for whoever looks for it there.
    var whereInSettings: String? { nameInSettings().map { String(format: L("System Settings calls it “%@”."), $0) } }

    /// The purpose, unless something more useful can be said.
    func note(for state: State) -> String {
        if state == .refused { return L("Enable Screen Recording, then quit and reopen macshot") }
        return [purpose, whereInSettings].compactMap { $0 }.joined(separator: "\n")
    }

    func look(for state: State) -> (text: String, symbolName: String, color: NSColor) {
        switch state {
        case .granted: return (L("Allowed"), "checkmark.circle.fill", .systemGreen)
        // Without this one nothing works; the others can stay off.
        case _ where self == .screenRecording: return (L("Not allowed"), "exclamationmark.triangle.fill", .systemOrange)
        case .notAsked: return (L("Not asked yet"), "questionmark.circle", .secondaryLabelColor)
        case .off, .refused: return (L("Not allowed"), "minus.circle", .secondaryLabelColor)
        case .restricted: return (L("Blocked on this Mac"), "lock.circle", .secondaryLabelColor)
        }
    }
}

extension AppPermission.Action {
    var title: String {
        switch self {
        case .ask, .askAndOpenSettings, .showGuide: return L("Allow…")
        case .openSettings: return L("Open System Settings")
        }
    }
}
