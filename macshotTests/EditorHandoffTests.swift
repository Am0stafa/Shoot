import Cocoa
import XCTest

/// Open in Editor (#525) used to crop the selection itself: from the
/// fractional drag rect, at the window's backing scale, with a truncated
/// size and default (interpolating) quality. Every edge in the editor, and
/// in everything saved from it, came out soft. The editor now gets exactly
/// the pixels Copy renders, and editable history matches them too.
@MainActor
final class EditorHandoffTests: XCTestCase {

    /// A trackpad drag lands between pixels on every edge.
    private let drag = NSRect(x: 10.3, y: 7.7, width: 50.6, height: 40.2)

    func testTheEditorGetsAnExactPixelCropOfTheSelection() throws {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        view.applySelection(drag)
        let snapped = view.pixelSnappedSelectionRect
        XCTAssertEqual(snapped, NSRect(x: 10.5, y: 7.5, width: 50.5, height: 40))

        let handoff = try XCTUnwrap(OverlayWindowController.editorHandoff(from: view, crossScreenImage: nil))
        XCTAssertEqual(handoff.image.size, snapped.size, "the editor's pixel scale stays exactly 2")
        let grid = try PixelGrid(handoff.image)
        XCTAssertEqual(grid.width, 101, "the snapped size at 2x, not a truncated one")
        XCTAssertEqual(grid.height, 80)
        // Pixel (21, 85) of the screenshot is the editor's top-left pixel, and
        // every pixel is pure black or white: nothing was resampled.
        try grid.assertCheckerboard(originX: 21, originY: 85)
    }

    func testTheEditorGetsTheSameImageAsCopyWithoutTheAnnotations() throws {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        view.applySelection(drag)
        view.annotations = [Annotation(tool: .filledRectangle, startPoint: NSPoint(x: 20, y: 20),
                                       endPoint: NSPoint(x: 30, y: 30), color: .red, strokeWidth: 2)]
        let handoff = try XCTUnwrap(OverlayWindowController.editorHandoff(from: view, crossScreenImage: nil))
        let copy = try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
        let editor = try PixelGrid(handoff.image)
        XCTAssertEqual(editor.width, copy.width)
        XCTAssertEqual(editor.height, copy.height)
        try editor.assertCheckerboard(originX: 21, originY: 85)
    }

    func testAnnotationsLandWhereTheyWereDrawn() throws {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        view.applySelection(drag)
        let arrow = Annotation(tool: .arrow, startPoint: NSPoint(x: 20.5, y: 30.5), endPoint: NSPoint(x: 50, y: 40),
                               color: .red, strokeWidth: 3)
        view.annotations = [arrow]

        let handoff = try XCTUnwrap(OverlayWindowController.editorHandoff(from: view, crossScreenImage: nil))
        let moved = try XCTUnwrap(handoff.annotations.first)
        XCTAssertFalse(moved === arrow, "the editor gets its own copy")
        XCTAssertEqual(moved.startPoint, NSPoint(x: 10, y: 23), "relative to the snapped corner the image starts at")
        XCTAssertEqual(moved.endPoint, NSPoint(x: 39.5, y: 32.5))
        XCTAssertEqual(arrow.startPoint, NSPoint(x: 20.5, y: 30.5), "the overlay's own annotation is untouched")
    }

    /// A two-circle loupe's small circle marks the pixels it magnifies. A
    /// drag moves only the lens, but the hand-over moves the image, so the
    /// source has to move with it or the editor magnifies the wrong place.
    func testATwoCircleLoupeKeepsMagnifyingTheSamePixels() throws {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        view.applySelection(drag)
        let loupe = Self.twoCircleLoupe()
        view.annotations = [loupe]

        let handoff = try XCTUnwrap(OverlayWindowController.editorHandoff(from: view, crossScreenImage: nil))
        let moved = try XCTUnwrap(handoff.annotations.first)
        XCTAssertEqual(moved.startPoint, NSPoint(x: 19.5, y: 22.5))
        XCTAssertEqual(moved.loupeSourceRect, NSRect(x: 39.5, y: 12.5, width: 10, height: 10),
                       "the source circle moves with the image")
        XCTAssertEqual(loupe.loupeSourceRect, NSRect(x: 50, y: 20, width: 10, height: 10),
                       "the overlay's own loupe is untouched")
    }

    /// Lens on the left, its source circle further right.
    private static func twoCircleLoupe() -> Annotation {
        let loupe = Annotation(tool: .loupe, startPoint: NSPoint(x: 30, y: 30), endPoint: NSPoint(x: 50, y: 50),
                               color: .white, strokeWidth: 2)
        loupe.loupeSourceRect = NSRect(x: 50, y: 20, width: 10, height: 10)
        return loupe
    }

    func testAStitchedCrossDisplayImageIsHandedOverAsIs() throws {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        view.applySelection(drag)
        let stitched = ImageProbe.solidImage(width: 300, height: 80)
        let handoff = try XCTUnwrap(OverlayWindowController.editorHandoff(from: view, crossScreenImage: stitched))
        XCTAssertTrue(handoff.image === stitched)
    }

    func testNothingIsHandedOverWithoutASelection() {
        let view = Checkerboard.overlay(points: NSSize(width: 120, height: 90), scale: 2)
        XCTAssertNil(OverlayWindowController.editorHandoff(from: view, crossScreenImage: nil))
    }

    // MARK: - Editable history

    /// The raw image saved for re-editing is the snapped crop; annotations
    /// saved with it used to be placed against the unsnapped drag instead,
    /// so a capture reopened from history had them up to half a pixel off.
    func testEditableHistoryPlacesAnnotationsOnTheSnappedImage() throws {
        let screen = try XCTUnwrap(NSScreen.main, "no main screen in this environment")
        let controller = OverlayWindowController(screen: screen)
        defer { controller.tearDown() }
        let fixture = try XCTUnwrap(ImageProbe.quadrantImage(width: Int(screen.frame.width) * 2,
                                                             height: Int(screen.frame.height) * 2)
            .cgImage(forProposedRect: nil, context: nil, hints: nil))
        controller.setScreenshot(fixture)
        controller.applySelection(drag)
        let view = try XCTUnwrap(overlayView(of: controller), "the controller's view")
        view.annotations = [Annotation(tool: .arrow, startPoint: NSPoint(x: 20.5, y: 30.5),
                                       endPoint: NSPoint(x: 50, y: 40), color: .red, strokeWidth: 3),
                            Self.twoCircleLoupe()]
        let delegate = PinRecorder()
        controller.overlayDelegate = delegate

        withDefaults(["playCopySound": false]) { controller.overlayViewDidRequestPin() }

        let data = try XCTUnwrap(delegate.annotationData, "a pin with annotations keeps them editable")
        XCTAssertEqual(data.rawImage.size, NSSize(width: 50.5, height: 40), "the raw image is the snapped crop")
        XCTAssertEqual(data.annotations.first?.startPoint, NSPoint(x: 10, y: 23))
        let loupe = try XCTUnwrap(data.annotations.first { $0.tool == .loupe })
        XCTAssertEqual(loupe.loupeSourceRect, NSRect(x: 39.5, y: 12.5, width: 10, height: 10),
                       "a reopened loupe magnifies the pixels it did in the capture")
    }

    private func overlayView(of controller: OverlayWindowController) -> OverlayView? {
        let number = Int(controller.windowNumber)
        guard let window = NSApp.windows.first(where: { $0.windowNumber == number }),
              let root = window.contentView else { return nil }
        return find(OverlayView.self, in: root)
    }

    private func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = find(type, in: subview) { return found }
        }
        return nil
    }
}

/// Keeps what a pin request handed over; everything else is ignored.
@MainActor
private final class PinRecorder: OverlayWindowControllerDelegate {
    private(set) var annotationData: CaptureAnnotationData?

    func overlayDidRequestPin(_ controller: OverlayWindowController, image: NSImage,
                              annotationData: CaptureAnnotationData?, source: PinSource?) {
        self.annotationData = annotationData
    }

    func overlayDidCancel(_ controller: OverlayWindowController) {}
    func overlayDidConfirm(_ controller: OverlayWindowController, capturedImage: NSImage?,
                           annotationData: CaptureAnnotationData?) {}
    func overlayDidRequestOCR(_ controller: OverlayWindowController, result: OCRScanResult, image: NSImage?) {}
    func overlayDidRequestUpload(_ controller: OverlayWindowController, image: NSImage,
                                 annotationData: CaptureAnnotationData?) {}
    func overlayDidRequestStartRecording(_ controller: OverlayWindowController, rect: NSRect, screen: NSScreen) {}
    func overlayDidRequestStopRecording(_ controller: OverlayWindowController) {}
    func overlayDidRequestScrollCapture(_ controller: OverlayWindowController, rect: NSRect, screen: NSScreen) {}
    func overlayDidRequestStopScrollCapture(_ controller: OverlayWindowController) {}
    func overlayDidRequestCancelScrollCapture(_ controller: OverlayWindowController) {}
    func overlayDidRequestToggleAutoScroll(_ controller: OverlayWindowController) {}
    func overlayDidRequestAccessibilityPermission(_ controller: OverlayWindowController) {}
    func overlayDidRequestInputMonitoringPermission(_ controller: OverlayWindowController) {}
    func overlayDidBeginSelection(_ controller: OverlayWindowController) {}
    func overlayDidChangeSelection(_ controller: OverlayWindowController, globalRect: NSRect) {}
    func overlayDidRemoteResizeSelection(_ controller: OverlayWindowController, globalRect: NSRect) {}
    func overlayDidFinishRemoteResize(_ controller: OverlayWindowController, globalRect: NSRect) {}
    func overlayCrossScreenImage(_ controller: OverlayWindowController) -> NSImage? { nil }
    func overlayDidChangeSnapMode(_ controller: OverlayWindowController) {}
}
