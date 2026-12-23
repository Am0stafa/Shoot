import Cocoa
import UniformTypeIdentifiers

/// Where a pin opens when it comes straight from a capture selection. Pins
/// from history, the clipboard, thumbnails and the editor have no on-screen
/// origin and always open centered.
enum PinPlacement: Int, CaseIterable {
    case screenCenter = 0
    case captureLocation = 1

    static let userDefaultsKey = "pinPlacement"

    static var current: PinPlacement {
        get {
            PinPlacement(rawValue: UserDefaults.standard.integer(forKey: userDefaultsKey)) ?? .screenCenter
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: userDefaultsKey)
        }
    }

    var title: String {
        switch self {
        case .screenCenter:
            return L("Center of screen")
        case .captureLocation:
            return L("Original capture position")
        }
    }
}

/// Where a pin's pixels came from on screen.
struct PinSource: Equatable {
    /// The captured region, in global AppKit screen coordinates.
    var rect: NSRect
    /// Where that region sits inside the pinned image when it is larger than
    /// the region (beautify). Nil centers the image on the region.
    var contentOrigin: NSPoint? = nil
}

@MainActor
protocol PinWindowControllerDelegate: AnyObject {
    func pinWindowDidClose(_ controller: PinWindowController)
    /// The user moved or resized it.
    func pinWindowDidMove(_ controller: PinWindowController)
    /// It may have a new window, which isn't on the screen yet.
    func pinWindowDidChangeOptions(_ controller: PinWindowController)
}

/// One pinned picture: its window, where that is, and its menu.
@MainActor
final class PinWindowController: NSObject {

    weak var delegate: PinWindowControllerDelegate?

    let id: UUID
    private let createdAt: Date
    /// All of the picture, whatever the pin looks like: Copy, Save and Edit
    /// use this.
    let image: NSImage
    private(set) var window: NSPanel?
    let view: PinView
    /// False for a window capture that brings a shadow of its own.
    private let hasShadow: Bool
    private(set) var geometry: PinGeometry
    /// Where the user put it. While that place can't be reached, because its
    /// display is gone, `geometry` is somewhere else.
    private(set) var home: PinGeometry
    private(set) var options: PinOptions
    /// Put away with Hide All.
    var isHidden = false

    private(set) var hint = FloatingHintPanel()
    private var dragging: (edges: PinEdges, start: PinGeometry, pointer: NSPoint)?
    /// A new pin never covers more than this much of its screen.
    private nonisolated static let maxScreenFraction: CGFloat = 0.8

    /// What the menu bar and the Dock leave free of each display.
    static var displays: () -> [NSRect] = { NSScreen.screens.map(\.visibleFrame) }

    /// A pin of an earlier run of macshot.
    convenience init(_ kept: PinStore.KeptPin) {
        let record = kept.record
        self.init(image: NSImage(cgImage: kept.picture, size: record.size(of: kept.picture)), id: kept.id, createdAt: record.createdAt,
                  options: PinOptions(opacity: PinOptions.opacities.contains(record.opacity) ? record.opacity : 1,
                                      isLocked: record.isLocked, isHiddenFromCaptures: record.isHiddenFromCaptures))
        isHidden = record.isHidden
        if let x = record.x, let y = record.y {
            home = home.restored(origin: NSPoint(x: x, y: y), scale: record.scale)
            displaysDidChange()
        }
    }

    /// What is kept of it for the next one, next to its picture.
    var record: PinRecord {
        PinRecord(createdAt: createdAt, width: image.size.width, height: image.size.height,
                  x: home.origin.x, y: home.origin.y, scale: home.scale, opacity: options.opacity,
                  isLocked: options.isLocked, isHiddenFromCaptures: options.isHiddenFromCaptures, isHidden: isHidden)
    }

    /// `source` is only honored when the user chose `PinPlacement.captureLocation`.
    init(image: NSImage, source: PinSource? = nil, id: UUID = UUID(), createdAt: Date = Date(), options: PinOptions = PinOptions()) {
        self.image = image
        self.id = id
        self.createdAt = createdAt
        self.options = options

        let size = image.size
        // An initializer can't bail, and a pin is worth showing even if macOS
        // reports no display right now (it will land on one when a display
        // returns), so fall back to a plausible frame.
        let frame = Self.initialFrame(
            imageSize: size,
            source: source,
            placement: PinPlacement.current,
            screenFrames: NSScreen.screens.map(\.frame),
            preferredVisibleFrame: NSScreen.preferredVisibleFrame
        )
        // A window capture is already shaped: it brings its rounded corners
        // and maybe its own shadow, so the pin adds no frame, and no second
        // shadow over a real one.
        let shape = WindowShadowGeometry.shape(of: image)
        let picture = NSRect(origin: .zero, size: size)
        hasShadow = shape?.shadowInsets == nil
        home = PinGeometry(imageSize: size, content: shape?.shadowInsets?.inset(picture), frame: frame)
        geometry = home
        view = PinView(image: image, isWindowCapture: shape != nil)
        super.init()

        view.pin = self
        window = makeWindow()
        // A capture of the menu bar would open under the menu bar.
        place(home)
        home = geometry
    }

    private func makeWindow() -> NSPanel {
        let panel = PinPanel(
            contentRect: geometry.windowFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = hasShadow
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // A window that fades out is still in a capture that starts right away.
        panel.animationBehavior = .none
        panel.contentView = view
        applyOptions(to: panel)
        return panel
    }

    /// The pin's first window frame: centered on the preferred screen, or with
    /// `.captureLocation`, the captured content back over its region on the
    /// screen it came from.
    nonisolated static func initialFrame(
        imageSize size: NSSize,
        source: PinSource?,
        placement: PinPlacement,
        screenFrames: [NSRect],
        preferredVisibleFrame: NSRect
    ) -> NSRect {
        if placement == .captureLocation, let source, size.width > 0, size.height > 0,
           let frame = captureLocationFrame(imageSize: size, source: source, screenFrames: screenFrames) {
            return frame
        }

        // Center on screen, cap at 80% of screen size
        let screenFrame = preferredVisibleFrame
        let maxW = screenFrame.width * maxScreenFraction
        let maxH = screenFrame.height * maxScreenFraction
        let scale = min(1.0, min(maxW / size.width, maxH / size.height))
        let windowSize = NSSize(width: size.width * scale, height: size.height * scale)
        let origin = NSPoint(
            x: screenFrame.midX - windowSize.width / 2,
            y: screenFrame.midY - windowSize.height / 2
        )
        return NSRect(origin: origin, size: windowSize)
    }

    private nonisolated static func captureLocationFrame(imageSize size: NSSize, source: PinSource, screenFrames: [NSRect]) -> NSRect? {
        let rect = source.rect
        func area(_ screen: NSRect) -> CGFloat {
            let overlap = rect.intersection(screen)
            return overlap.width * overlap.height
        }
        // Like cross-screen stitching, a sliver under a point (pixel snapping
        // rounding past an edge) doesn't make a selection span that display.
        let overlapping = screenFrames.filter {
            let overlap = rect.intersection($0)
            return overlap.width >= 1 && overlap.height >= 1
        }
        // No overlap means the display it was captured from is gone.
        guard let screen = overlapping.max(by: { area($0) < area($1) }) else { return nil }

        // Align the content's center, not the image's, with the region's.
        let contentCenter = source.contentOrigin.map {
            NSPoint(x: $0.x + rect.width / 2, y: $0.y + rect.height / 2)
        } ?? NSPoint(x: size.width / 2, y: size.height / 2)

        func placed(scale: CGFloat) -> NSRect {
            NSRect(
                x: rect.midX - contentCenter.x * scale,
                y: rect.midY - contentCenter.y * scale,
                width: size.width * scale,
                height: size.height * scale
            )
        }

        // A selection spanning displays already lies exactly where it was
        // captured; fitting it onto one screen would move it.
        if overlapping.count > 1 {
            return placed(scale: 1)
        }

        // Same 80% cap as a centered pin; a larger capture shrinks around its
        // center. The clamp also absorbs pixel snapping past the screen edge.
        let maxW = screen.width * maxScreenFraction
        let maxH = screen.height * maxScreenFraction
        let scale = min(1.0, min(maxW / size.width, maxH / size.height))
        var frame = placed(scale: scale)
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - frame.height)
        return frame
    }

    // MARK: - On and off the screen

    var windowID: CGWindowID { CGWindowID(window?.windowNumber ?? 0) }
    var isOnScreen: Bool { window?.isVisible == true }

    /// - Parameter present: Puts the window on screen. A pin that opens during
    ///   a take may have to be left out of it first.
    func show(_ present: @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() }) {
        if let window { present(window) }
    }

    func hide(_ dismiss: @MainActor (NSWindow) -> Void = { $0.orderOut(nil) }) {
        endDrag()
        showOnlyPicture()
        if let window { dismiss(window) }
    }

    /// Without the controls and the size, which are nothing to capture.
    func showOnlyPicture() {
        hint.hide()
        view.pointerIsGone()
    }

    @objc func close() {
        guard let window else { return }
        hide()
        window.close()
        self.window = nil
        delegate?.pinWindowDidClose(self)
    }

    // MARK: - Place and size

    /// Puts the window where `new` says, or as near to that as it can be
    /// reached.
    private func place(_ new: PinGeometry) {
        let displays = Self.displays()
        geometry = new.withinReach(on: displays)
        view.show(geometry, visiblePart: geometry.visiblePart(on: displays))
        window?.setFrame(geometry.windowFrame, display: true)
    }

    private func userPlaced(_ new: PinGeometry) {
        place(new)
        home = geometry
        delegate?.pinWindowDidMove(self)
    }

    /// A pin whose display is gone comes to one that is left, and goes back
    /// when its own returns.
    func displaysDidChange() {
        let displays = Self.displays()
        place(home.withinReach(on: displays) == home ? home : home.inside(displays))
    }

    /// macOS moves windows too. The next step starts where the pin is now.
    private func syncWithWindow() {
        guard let origin = window?.frame.origin else { return }
        let expected = geometry.windowFrame.origin
        guard origin != expected else { return }
        geometry = geometry.moved(by: NSPoint(x: origin.x - expected.x, y: origin.y - expected.y))
    }

    var isDragging: Bool { dragging != nil }
    var draggedEdges: PinEdges? { dragging?.edges }

    /// The button went down at `pointer`, a point on the screen.
    func beginDrag(_ edges: PinEdges, at pointer: NSPoint) {
        syncWithWindow()
        hint.hide()
        dragging = (edges, geometry, pointer)
    }

    func drag(to pointer: NSPoint) {
        guard let dragging else { return }
        let offset = NSPoint(x: pointer.x - dragging.pointer.x, y: pointer.y - dragging.pointer.y)
        if dragging.edges.isEmpty {
            place(dragging.start.moved(by: offset))
        } else {
            place(dragging.start.resized(dragging.edges, by: offset))
            showSize()
        }
    }

    func endDrag() {
        guard let dragging else { return }
        self.dragging = nil
        guard geometry != dragging.start else { return }
        userPlaced(geometry)
        if !dragging.edges.isEmpty { showSize() }
    }

    func zoom(by factor: CGFloat, around pointer: NSPoint) {
        guard !isDragging else { return }
        syncWithWindow()
        userPlaced(geometry.scaled(to: geometry.scale * factor, around: pointer))
        showSize()
    }

    @objc func showActualSize() {
        syncWithWindow()
        userPlaced(geometry.atActualSize(on: Self.displays()))
        showSize()
    }

    /// For as long as the pin is being resized, and a moment longer.
    private func showSize() {
        let pixels = UserDefaults.standard.bool(forKey: "resolutionUnitIsPoints") ? 1 : window?.backingScaleFactor ?? 1
        let size = geometry.contentFrame.size
        say("\(Int((size.width * pixels).rounded())) × \(Int((size.height * pixels).rounded())) · \(geometry.percent)%",
            for: isDragging ? nil : 0.8)
    }

    private func say(_ text: String, for seconds: TimeInterval?) {
        guard let window else { return }
        let displays = Self.displays()
        let part = geometry.visiblePart(on: displays)
        hint.show(text, in: FloatingHintPlacement.frame(
            size: FloatingHintPanel.size(for: text), over: part,
            visible: geometry.display(among: displays) ?? part), over: window, for: seconds)
    }

    // MARK: - Options

    func setOptions(_ new: PinOptions) {
        guard let window, new != options else { return }
        let old = options
        options = new
        hint.hide()
        if new.isHiddenFromCaptures != old.isHiddenFromCaptures {
            // A new window, because `sharingType` works only once: on macOS 27
            // a window that was hidden, then shown, can't be hidden again.
            // Whoever shows the pin next shows this one.
            hint = FloatingHintPanel()
            view.pointerIsGone()
            self.window = makeWindow()
            window.close()
        } else {
            applyOptions(to: window)
        }
        delegate?.pinWindowDidChangeOptions(self)
    }

    /// The one place where the options reach the window.
    private func applyOptions(to window: NSWindow) {
        window.ignoresMouseEvents = options.isLocked
        window.sharingType = options.isHiddenFromCaptures ? .none : .readOnly
        // For a take that shows pins too.
        window.takeRole = options.isHiddenFromCaptures ? .never : .previewOrPin
        view.opacity = options.opacity
        // The shadow is as dark as the picture is opaque.
        view.displayIfNeeded()
        window.invalidateShadow()
    }

    // MARK: - Menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: Selector, isOn: Bool = false) -> NSMenuItem {
            let item = ImageContextMenu.item(title: title, symbolName: symbol, action: action, target: self)
            item.state = isOn ? .on : .off
            menu.addItem(item)
            return item
        }
        _ = add(L("Copy"), "doc.on.doc", #selector(copyImage))
        _ = add(L("Save"), "square.and.arrow.down", #selector(saveImage))
        _ = add(L("Save As..."), "square.and.arrow.down.on.square", #selector(saveImageAs))
        _ = add(L("Open in Editor"), "pencil", #selector(edit))
        menu.addItem(.separator())
        add(L("Actual Size"), "1.magnifyingglass", #selector(showActualSize)).isEnabled = geometry.scale != 1
        let opacity = ImageContextMenu.item(title: L("Opacity"), symbolName: "circle.lefthalf.filled", action: nil, target: nil)
        let levels = NSMenu()
        for value in PinOptions.opacities {
            let item = NSMenuItem(title: "\(Int((value * 100).rounded()))%", action: #selector(chooseOpacity), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = value == options.opacity ? .on : .off
            levels.addItem(item)
        }
        opacity.submenu = levels
        menu.addItem(opacity)
        _ = add(L("Lock (click-through)"), "lock", #selector(lock))
        add(L("Hide from Screenshots and Recordings"), "eye.slash", #selector(toggleHiddenFromCaptures),
            isOn: options.isHiddenFromCaptures)
            .toolTip = L("macshot never captures this pin. Other apps are asked to leave it out, but some can still show it on recent versions of macOS.")
        menu.addItem(.separator())
        _ = add(L("Close"), "xmark", #selector(close))
        return menu
    }

    @objc private func copyImage() {
        ImageEncoder.copyToClipboard(image)
        playCopySound()
    }

    @objc private func saveImage() {
        ImageSaveService.save(image, panelLevel: .floating, completion: afterSaving())
    }

    @objc private func saveImageAs() {
        ImageSaveService.showSavePanel(for: image, panelLevel: .floating, completion: afterSaving())
    }

    private func afterSaving() -> (Bool) -> Void {
        let returnFocus = AppDelegate.borrowFocus()
        return { [weak self] success in
            returnFocus()
            if success { self?.playCopySound() }
        }
    }

    private func playCopySound() {
        if UserDefaults.standard.object(forKey: "playCopySound") as? Bool ?? true { CaptureSound.shared.play() }
    }

    @objc func edit() {
        // The picture has its frame and its effects already, and perhaps Pixelate or Blur.
        DetachedEditorWindowController.open(image: image, disableBeautify: true, isFaintlyCovered: true)
        close()
    }

    @objc private func chooseOpacity(_ item: NSMenuItem) {
        guard let opacity = item.representedObject as? Double else { return }
        var new = options
        new.opacity = opacity
        setOptions(new)
    }

    @objc private func lock() {
        var new = options
        new.isLocked = true
        setOptions(new)
        view.pointerIsGone()
        say(UserDefaults.standard.bool(forKey: "hideMenuBarIcon")
            ? L("To unlock it, open macshot again and choose Pins › Unlock All Pins in the menu bar")
            : L("To unlock it, choose Pins › Unlock All Pins in the macshot menu"), for: 4)
    }

    @objc private func toggleHiddenFromCaptures() {
        var new = options
        new.isHiddenFromCaptures.toggle()
        setOptions(new)
    }
}

/// Never key: a click on a pin leaves the keyboard with the app in front.
private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
