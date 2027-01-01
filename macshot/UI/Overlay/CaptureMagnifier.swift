import Cocoa

/// The pixel magnifier of a capture: the panel that follows the pointer from
/// display to display, the keys it answers and the color it copies.
///
/// Overlays are pooled and outlive a capture, so none of them owns any of
/// this. An overlay joins when it comes on screen and leaves when it is reset;
/// the event monitor exists only in between, so a pooled overlay takes no keys.
@MainActor
final class CaptureMagnifier {

    static var shared = CaptureMagnifier()

    /// A pixel picked with the arrow keys. The pointer only lands on whole
    /// points, two pixels wide on a Retina display, so the pixel itself is
    /// kept for as long as the pointer stays where it was put.
    private struct Aim {
        let pixel: CapturePixelGrid.Pixel
        /// Where the pointer was and where it was sent: the next key can come
        /// before it is there.
        let pointers: [NSPoint]

        func holds(at pointer: NSPoint) -> Bool {
            pointers.contains { hypot($0.x - pointer.x, $0.y - pointer.y) < 0.1 }
        }
    }

    private let overlays = NSHashTable<OverlayView>.weakObjects()
    private let panel = MagnifierPanelView()
    private var mode = MagnifierMode.off
    private var isOpen = false
    private var monitor: Any?
    private var tap = ModifierTap()
    private var aim: Aim?
    private var refreshIsScheduled = false

    // The pointer, the keys, the clipboard and the screen are the user's: tests
    // replace these.
    var pointerLocation: @MainActor () -> NSPoint = { NSEvent.mouseLocation }
    var isMouseButtonDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var heldModifiers: @MainActor () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    var movePointer: @MainActor (NSPoint) -> Void = CaptureMagnifier.warpPointer
    var pasteboard = NSPasteboard.general
    var confirmCopy: @MainActor (NSColor, String) -> Void = ColorCopyToastController.show

    // MARK: - Capture session

    /// `overlay` came on screen with its capture.
    func begin(on overlay: OverlayView) {
        if overlays.allObjects.isEmpty {
            mode = .current
            isOpen = mode == .always
            aim = nil
            tap = ModifierTap(held: heldModifiers())
            if mode != .off { startListening() }
        }
        overlays.add(overlay)
        refresh()
    }

    /// `overlay` is done with its capture and goes back to the pool, or away.
    func end(on overlay: OverlayView) {
        overlays.remove(overlay)
        if isShowing(on: overlay) { panel.removeFromSuperview() }
        guard overlays.allObjects.isEmpty else { return }
        isOpen = false
        aim = nil
        stopListening()
    }

    var isListening: Bool { monitor != nil }

    /// A monitor rather than the overlay's own `keyDown`: keys go to the key
    /// window, and the pointer can be on another display's overlay.
    private func startListening() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    // MARK: - Panel

    /// The overlay the magnifier is on: the one under the pointer, unless
    /// something there needs the pointer for itself.
    private var target: OverlayView? {
        guard isOpen, let overlay = overlayUnderPointer, overlay.allowsMagnifier,
              isMouseButtonDown() || !overlay.isPointOnChrome(pointerPoint(on: overlay)) else { return nil }
        return overlay
    }

    private var overlayUnderPointer: OverlayView? {
        let pointer = pointerLocation()
        return overlays.allObjects.first { overlay in
            overlay.window.map { NSMouseInRect(pointer, $0.frame, false) } ?? false
        }
    }

    func isShowing(on overlay: OverlayView) -> Bool {
        panel.superview != nil && panel.superview === overlay.superview
    }

    /// Reads the pixels under the pointer again. Cheap enough for every mouse
    /// event: the overlay under the panel doesn't redraw.
    func refresh() {
        guard let overlay = target, let parent = overlay.superview,
              let grid = overlay.capturePixelGrid, let pixel = pixel(on: overlay, in: grid) else {
            panel.removeFromSuperview()
            return
        }
        let crop = MagnifierRenderer.cropRect(centerPixelX: pixel.x, y: pixel.y)
        guard let pixels = overlay.capturedPixels(in: crop),
              let color = PixelColor(pixels, x: pixel.x - Int(crop.minX), y: pixel.y - Int(crop.minY)) else {
            panel.removeFromSuperview()
            return
        }
        let selection = overlay.state == .idle ? nil
            : grid.pixels(of: overlay.pixelSnappedSelectionRect).offsetBy(dx: -crop.minX, dy: -crop.minY)
        panel.content = MagnifierPanelView.Content(
            pixels: pixels, selection: selection,
            colorText: MagnifierColorFormat.current.format(color), coordinates: "\(pixel.x), \(pixel.y)",
            hints: hints(on: overlay))
        panel.frame = overlay.convert(
            MagnifierRenderer.panelRect(cursor: pointerPoint(on: overlay), viewBounds: overlay.bounds), to: parent)
        if panel.superview !== parent {
            parent.addSubview(panel, positioned: .above, relativeTo: overlay)
        }
    }

    /// What is under a pointer that doesn't move can change too: undo, a tool
    /// that draws, an effect. Not from within the overlay's own drawing.
    func refreshAfterDrawing() {
        guard isOpen, !refreshIsScheduled else { return }
        refreshIsScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshIsScheduled = false
            self?.refresh()
        }
    }

    private func hints(on overlay: OverlayView) -> [String] {
        let keyboardOverlay = overlays.allObjects.first { $0.window?.isKeyWindow == true } ?? overlay
        var hints: [String] = []
        if !keyboardOverlay.hasToolShortcut(for: ["c"]) { hints.append(L("C copy")) }
        hints.append(L("⇧ format"))
        if mode == .optionToggle { hints.append(L("⌥ close")) }
        return hints
    }

    // MARK: - Pixel under the pointer

    private func pointerPoint(on overlay: OverlayView) -> NSPoint {
        guard let window = overlay.window else { return .zero }
        return overlay.convert(window.convertPoint(fromScreen: pointerLocation()), from: nil)
    }

    private func pixel(on overlay: OverlayView, in grid: CapturePixelGrid) -> CapturePixelGrid.Pixel? {
        if let aim, aim.holds(at: pointerLocation()) { return aim.pixel }
        aim = nil
        return grid.pixel(at: overlay.viewToCanvas(pointerPoint(on: overlay)))
    }

    /// A pixel's top left corner in the overlay's window.
    private func windowPoint(of pixel: CapturePixelGrid.Pixel, in grid: CapturePixelGrid,
                             on overlay: OverlayView) -> NSPoint {
        overlay.convert(overlay.canvasToView(grid.point(of: pixel)), to: nil)
    }

    /// Moves the pointer by whole pixels, and with it whatever follows it: the
    /// highlighted window, a selection being made, a tool's preview.
    private func moveAim(right dx: Int, down dy: Int, on overlay: OverlayView, event: NSEvent) {
        guard let window = overlay.window, let grid = overlay.capturePixelGrid,
              let from = pixel(on: overlay, in: grid) else { return }
        let pixel = grid.pixel(from, movedRight: dx, down: dy)
        let location = windowPoint(of: pixel, in: grid, on: overlay)
        let onScreen = window.convertPoint(toScreen: location)
        // The point the pixel is in: whole ones start at their top left.
        let pointer = NSPoint(x: onScreen.x.rounded(.down), y: onScreen.y.rounded(.up))
        aim = Aim(pixel: pixel, pointers: [pointerLocation(), pointer])
        movePointer(pointer)
        // Moving the pointer this way sends no event.
        if let moved = NSEvent.mouseEvent(
            with: .mouseMoved, location: location, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            overlay.mouseMoved(with: moved)
        }
        refresh()
    }

    private static func warpPointer(to point: NSPoint) {
        // Quartz counts down from the top of the primary display.
        guard let primary = NSScreen.screens.first else { return }
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primary.frame.maxY - point.y))
        // Otherwise the mouse itself does nothing for the next quarter second.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: - Events

    /// What is left of `event` for the rest of the app: nil when the magnifier
    /// has used it.
    func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .flagsChanged:
            modifiersChanged(event)
            return event
        case .keyDown:
            tap.interrupt()
            return takesKey(event) ? nil : event
        case .leftMouseDown, .rightMouseDown:
            tap.interrupt()
            return aimed(event)
        default:
            tap.interrupt()
            return event
        }
    }

    /// ⌥ on its own opens and closes the magnifier, ⇧ changes the format.
    private func modifiersChanged(_ event: NSEvent) {
        let tapped = tap.change(to: event.modifierFlags, at: event.timestamp,
                                duringDrag: isMouseButtonDown()
                                    || overlays.allObjects.contains(where: \.isSelectionFollowingPointer))
        guard let tapped, let overlay = overlayUnderPointer, overlay.allowsMagnifier,
              receiver(of: event, orElse: overlay)?.allowsMagnifier == true else { return }
        if tapped == .option, mode == .optionToggle {
            setOpen(!isOpen)
        } else if tapped == .shift, target != nil {
            MagnifierColorFormat.current = MagnifierColorFormat.current.next
            refresh()
        }
    }

    private func setOpen(_ open: Bool) {
        isOpen = open
        aim = nil
        refresh()
        // The Color Sampler shows its own preview only without the magnifier.
        for overlay in overlays.allObjects { overlay.needsDisplay = true }
    }

    /// The overlay a key goes to when the magnifier leaves it alone. nil for a
    /// key typed anywhere else, such as a popover's text field.
    private func receiver(of event: NSEvent, orElse overlay: OverlayView) -> OverlayView? {
        guard let window = event.window else { return overlay }
        return overlays.allObjects.first { $0.window === window }
    }

    /// The overlay's own keys come first; see each case.
    private func takesKey(_ event: NSEvent) -> Bool {
        guard let overlay = target, let receiver = receiver(of: event, orElse: overlay),
              receiver.allowsMagnifier else { return false }
        switch event.keyCode {
        case 53:  // Escape closes what ⌥ opened. The next one is the overlay's.
            // A drag and a selection started with a right-click take it first, and
            // so does a running redaction: an output may be waiting for it.
            guard mode == .optionToggle, !isMouseButtonDown(), !receiver.redactions.isBusy,
                  !overlays.allObjects.contains(where: \.isAnchoredSelecting) else { return false }
            setOpen(false)
            return true
        case 123...126:  // Arrows
            // They nudge selected annotations. With a selection made they are
            // the overlay's too, unless ⌥ opened the magnifier to aim.
            guard !isMouseButtonDown(), !receiver.hasSelectedAnnotations,
                  mode == .optionToggle || receiver.state != .selected,
                  KeyboardShortcutMatcher.modifiers(in: event).subtracting(.shift).isEmpty else { return false }
            let step = event.modifierFlags.contains(.shift) ? 10 : 1
            switch event.keyCode {
            case 123: moveAim(right: -step, down: 0, on: overlay, event: event)
            case 124: moveAim(right: step, down: 0, on: overlay, event: event)
            case 125: moveAim(right: 0, down: step, on: overlay, event: event)
            default: moveAim(right: 0, down: -step, on: overlay, event: event)
            }
            return true
        default:
            // C, unless the user gave it to a tool.
            guard KeyboardShortcutMatcher.matches(event, character: "c", modifiers: []),
                  !receiver.hasToolShortcut(for: KeyboardShortcutMatcher.toolCharacters(for: event))
            else { return false }
            copyColor(on: overlay)
            return true
        }
    }

    /// A click while the arrow keys' pixel stands is a click on that pixel, not
    /// on the whole point the pointer had to stop at.
    private func aimed(_ event: NSEvent) -> NSEvent {
        guard let aim, aim.holds(at: pointerLocation()), let overlay = target, event.window === overlay.window,
              let grid = overlay.capturePixelGrid else { return event }
        return NSEvent.mouseEvent(
            with: event.type, location: windowPoint(of: aim.pixel, in: grid, on: overlay),
            modifierFlags: event.modifierFlags, timestamp: event.timestamp, windowNumber: event.windowNumber,
            context: nil, eventNumber: event.eventNumber, clickCount: event.clickCount,
            pressure: event.pressure) ?? event
    }

    private func copyColor(on overlay: OverlayView) {
        guard let grid = overlay.capturePixelGrid, let pixel = pixel(on: overlay, in: grid),
              let picked = overlay.capturedPixels(in: CGRect(x: pixel.x, y: pixel.y, width: 1, height: 1)),
              let color = PixelColor(picked, x: 0, y: 0) else { return }
        let text = MagnifierColorFormat.current.format(color)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        confirmCopy(color.color, text)
        if overlays.allObjects.allSatisfy({ $0.state == .idle }) {
            // Nothing is selected on any display: the capture was for this color.
            overlay.overlayDelegate?.overlayViewDidCancel()
        } else if mode == .optionToggle {
            setOpen(false)
        }
    }
}
