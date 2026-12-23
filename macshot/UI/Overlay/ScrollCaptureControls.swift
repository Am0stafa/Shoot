import Carbon
import Cocoa

/// What a running scroll capture takes from the rest of the Mac: a bar on the
/// screen, a few keys, and the pointer's movements. `stop()` gives all of it
/// back, whichever way the capture ends.
final class ScrollCaptureControls {

    deinit {}  // as in Annotation: goes with the overlay

    typealias Action = OverlayView.ScrollCaptureKeyAction

    /// How keys and movements are taken. Each returns how to give them back, or
    /// nil when macOS refuses. Tests bring their own, so that they never take a
    /// key from the Mac they run on.
    struct Sources {
        /// A key heard whichever app is active, and kept from it.
        var bindKey: (_ keyCode: UInt32, _ carbonModifiers: UInt32, _ pressed: @escaping () -> Void) -> (() -> Void)?
        /// Escape pressed in another app, which gets it as well.
        var watchEscape: (_ pressed: @escaping () -> Void) -> (() -> Void)?
        /// Keys pressed while macshot is active. The handler says which ones it used.
        var watchKeys: (_ handler: @escaping (NSEvent) -> Bool) -> (() -> Void)?
        /// Keeps the pointer's movements from the windows under it.
        var holdPointer: () -> (() -> Void)?

        static let live = Sources(
            bindKey: { keyCode, modifiers, pressed in
                guard let key = HotkeyManager.shared.registerTransient(keyCode: keyCode, modifiers: modifiers, callback: pressed)
                else { return nil }
                return { HotkeyManager.shared.unregisterTransient(key) }
            },
            watchEscape: { pressed in
                let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { if $0.keyCode == kVK_Escape { pressed() } }
                return monitor.map { monitor in { NSEvent.removeMonitor(monitor) } }
            },
            watchKeys: { handler in
                let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { handler($0) ? nil : $0 }
                return monitor.map { monitor in { NSEvent.removeMonitor(monitor) } }
            },
            holdPointer: { PointerMovementHold().map { hold in { hold.release() } } })
    }

    let panel = ScrollCaptureHUDPanel()
    private var giveBack: [() -> Void] = []

    init(sources: Sources = .live, perform: @escaping (Action) -> Void) {
        // The page being scrolled has the keyboard. These reach macshot anyway,
        // and only these: Return, Space and ⌘C mean something in the page.
        let everywhere: [(UInt32, Int, Action)] = [
            (Self.keyCode(typing: "a", otherwise: kVK_ANSI_A), controlKey | optionKey, .toggleAutoScroll),
            (Self.keyCode(typing: "z", otherwise: kVK_ANSI_Z), controlKey | optionKey, .undoLastPart),
        ]
        for (keyCode, modifiers, action) in everywhere {
            sources.bindKey(keyCode, UInt32(modifiers)) { perform(action) }.map { giveBack.append($0) }
        }
        // Another app can hold Escape. It still has to call the capture off then.
        (sources.bindKey(UInt32(kVK_Escape), 0) { perform(.cancel) } ?? sources.watchEscape { perform(.cancel) })
            .map { giveBack.append($0) }
        // While macshot has the keyboard, ⌘C must not fall through to the
        // overlay's own Copy, which would copy the first frame and leave the bar
        // up (#437).
        sources.watchKeys { event in
            guard let action = OverlayView.scrollCaptureKeyAction(for: event) else { return false }
            if !event.isARepeat { perform(action) }
            return true
        }.map { giveBack.append($0) }
        sources.holdPointer().map { giveBack.append($0) }
        panel.hudView.onControl = { control in
            switch control {
            case .undo: perform(.undoLastPart)
            case .autoScroll: perform(.toggleAutoScroll)
            case .done: perform(.stop)
            }
        }
    }

    /// The bar next to the captured area, which is `selection` in `window`.
    func show(_ status: ScrollCaptureStatus, nextTo selection: NSRect, in window: NSWindow) {
        panel.hudView.show(status, backingScale: window.backingScaleFactor)
        panel.position(relativeTo: selection, in: window)
        if !panel.isVisible { panel.orderFront(nil) }
    }

    func stop() {
        giveBack.forEach { $0() }
        giveBack = []
        panel.close()
    }

    /// The key that types `character` on the current layout, which is where the
    /// user looks for it. `otherwise` on layouts that don't have it.
    private static func keyCode(typing character: String, otherwise: Int) -> UInt32 {
        (0..<128).first { KeyboardShortcutMatcher.currentLayoutCharacter(for: $0) == character } ?? UInt32(otherwise)
    }
}

/// Keeps the pointer's movements from every app while it is held: a link or a
/// menu under the pointer looks different in every frame of a scrolling page.
/// The pointer itself still moves, and macshot's own events still arrive.
///
/// macOS allows this only with the permission to control other apps. Without it
/// the stitcher still leaves the pointer and what is right around it out.
private final class PointerMovementHold {

    deinit {}  // as in Annotation: goes with the capture

    private final class Tap {
        deinit {}  // as in Annotation
        var port: CFMachPort?
    }
    private let tap: Unmanaged<Tap>
    private let port: CFMachPort
    private let source: CFRunLoopSource

    init?() {
        guard AXIsProcessTrusted() else { return nil }
        let tap = Unmanaged.passRetained(Tap())
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.mouseMoved.rawValue),
            callback: { _, type, event, context in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    // macOS switches a tap off that answered late once.
                    if let context, let port = Unmanaged<Tap>.fromOpaque(context).takeUnretainedValue().port {
                        CGEvent.tapEnable(tap: port, enable: true)
                    }
                    return nil
                }
                return ScrollCaptureInput.isOwn(event) ? Unmanaged.passUnretained(event) : nil
            }, userInfo: tap.toOpaque()) else {
            tap.release()
            return nil
        }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            tap.release()
            return nil
        }
        tap.takeUnretainedValue().port = port
        self.tap = tap
        self.port = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func release() {
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(port)
        tap.release()
    }
}
