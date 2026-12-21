import XCTest

/// Esc in the video editor used to cancel a running export before anything
/// else, so the reflex to deselect a timeline item threw away minutes of
/// rendering. It now only leaves Crop, then deselects, then passes through;
/// cancelling stays on the export progress panel.
final class VideoEditorEscapeTests: XCTestCase {
    func testEscapeLeavesCropFirst() {
        XCTAssertEqual(VideoEditorWindowController.escapeAction(isCropping: true, hasSelection: true), .exitCrop)
        XCTAssertEqual(VideoEditorWindowController.escapeAction(isCropping: true, hasSelection: false), .exitCrop)
    }

    func testEscapeThenDeselects() {
        XCTAssertEqual(VideoEditorWindowController.escapeAction(isCropping: false, hasSelection: true), .deselect)
    }

    func testEscapeWithNothingToDismissPassesThroughInsteadOfCancellingAnExport() {
        // Nothing about a running export takes part in the decision.
        XCTAssertEqual(VideoEditorWindowController.escapeAction(isCropping: false, hasSelection: false), .passThrough)
    }
}
