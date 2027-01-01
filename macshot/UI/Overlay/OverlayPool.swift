import Cocoa

/// The overlays kept ready for the next capture, one per display. They live as
/// long as the app: each one's window stays alive in WindowServer, which is
/// what the first capture after a launch would otherwise wait for.
///
/// An overlay is made for the place its display has at that moment, and is
/// used only while its window is exactly where the display is now. The
/// NSScreen it was made for can't tell: AppKit keeps some of those objects
/// through a change and gives them a new frame, and replaces others though
/// nothing changed (#522).
@MainActor
final class OverlayPool {

    private var overlays: [OverlayWindowController] = []

    // Tests have displays of their own, and put no overlay on the screen.
    var connectedScreens: @MainActor () -> [NSScreen] = { NSScreen.screens }
    var makeOverlay: @MainActor (NSScreen) -> OverlayWindowController = { screen in
        let overlay = OverlayWindowController(screen: screen)
        overlay.warmPanel()
        return overlay
    }

    var count: Int { overlays.count }

    /// New overlays for every display, warmed ahead of the next capture.
    func rebuild() {
        tearDown()
        overlays = connectedScreens().map { makeOverlay($0) }
    }

    /// The overlay for a capture of `screen`. A display that changed since
    /// `rebuild()` gets a new one here, so a change that came at a moment when
    /// nothing could be rebuilt never shows.
    func overlay(for screen: NSScreen) -> OverlayWindowController {
        if let overlay = overlays.first(where: { $0.covers(screen.frame) }) {
            overlay.screen = screen
            return overlay
        }
        let misplaced = overlays.filter { !isInPlace($0) }
        overlays.removeAll { overlay in misplaced.contains { $0 === overlay } }
        for overlay in misplaced { overlay.tearDown() }
        let overlay = makeOverlay(screen)
        overlays.append(overlay)
        return overlay
    }

    /// Whether the overlay still covers a connected display.
    func isInPlace(_ overlay: OverlayWindowController) -> Bool {
        connectedScreens().contains { overlay.covers($0.frame) }
    }

    func tearDown() {
        for overlay in overlays { overlay.tearDown() }
        overlays.removeAll()
    }
}
