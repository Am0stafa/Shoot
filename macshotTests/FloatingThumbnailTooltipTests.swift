import Cocoa
import XCTest

/// The corner buttons of a floating preview are symbols only, so each one
/// says what it does.
@MainActor
final class FloatingThumbnailTooltipTests: XCTestCase {

    private func card() -> ThumbnailView {
        let size = NSSize(width: 240, height: 160)
        let view = ThumbnailView(image: ImageProbe.solidImage(), thumbSize: size)
        view.frame = NSRect(origin: .zero, size: size)
        view.mouseEntered(with: NSEvent())
        return view
    }

    private func click(_ view: ThumbnailView, at point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    func testEveryCornerButtonDoesWhatItsTitleSays() throws {
        let view = card()
        var done: [String] = []
        view.onClose = { done.append(L("Dismiss")) }
        view.onPin = { done.append(L("Pin to Screen")) }
        view.onEdit = { done.append(L("Open in Editor")) }
        #if !OFFLINE
        view.onUpload = { done.append(L("Upload")) }
        #endif
        view.onBodyClick = { XCTFail("a button was clicked") }

        for button in view.cornerButtons {
            let rect = view.buttonRect(in: button.corner)
            XCTAssertTrue(view.bounds.contains(rect))
            try click(view, at: NSPoint(x: rect.midX, y: rect.midY))
        }
        XCTAssertEqual(done, view.cornerButtons.map { $0.title as String })
        XCTAssertEqual(Set(done).count, done.count)
    }

    /// A card can slide in under a pointer that doesn't move. Its buttons
    /// aren't drawn then.
    func testAButtonThatIsNotShownCanNotBeClicked() throws {
        let view = card()
        view.mouseExited(with: NSEvent())
        view.onClose = { XCTFail("the button isn't there") }
        view.onBodyClick = { XCTFail("nor does the card react") }
        let rect = view.buttonRect(in: .topLeft)
        try click(view, at: NSPoint(x: rect.midX, y: rect.midY))
    }
}
