import Cocoa
import XCTest

/// Capture Active Window and Capture Full Screen Instantly, from the picture
/// on: ScreenCaptureKit needs Screen Recording. `FrontmostWindowSelectionTests`
/// covers which window is taken.
@MainActor
final class InstantCaptureTests: XCTestCase {

    private typealias Fixture = WindowShadowCaptureTests

    /// Quick Capture's "Do nothing" hands the picture over and leaves the
    /// clipboard and the save folder alone.
    private let plain: [String: Any?] = [
        "quickCaptureMode": QuickCaptureMode.doNothing.rawValue, "playCopySound": false,
        "lastSelectionRect": "{{1, 2}, {30, 40}}", "lastSelectionScreenFrame": "{{0, 0}, {800, 600}}",
        "beautifyEnabled": false, "effectsPreset": nil, "effectsBrightness": nil,
        "effectsContrast": nil, "effectsSaturation": nil, "effectsSharpness": nil,
    ]

    private var output: OutputRecorder!

    private func makeController() throws -> OverlayWindowController {
        let controller = OverlayWindowController(screen: try XCTUnwrap(NSScreen.main))
        output = OutputRecorder()
        controller.overlayDelegate = output
        addTeardownBlock { @MainActor in controller.tearDown() }
        return controller
    }

    /// The display's capture, one pixel per point: lines a pixel wide, which
    /// any resampling turns gray.
    private func displayCapture() throws -> CGImage {
        let size = try XCTUnwrap(NSScreen.main).frame.size
        return try XCTUnwrap(ImageProbe.makeImage(width: Int(size.width), height: Int(size.height)) { context in
            context.setFillColor(.white)
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(.black)
            context.fill(stride(from: 0, to: size.width, by: 2).map {
                CGRect(x: $0, y: 0, width: 1, height: size.height)
            })
        }.backingCGImage)
    }

    private func window() throws -> SnappedWindowCompositor.Window {
        SnappedWindowCompositor.Window(
            image: try Fixture.isolatedCapture(), frame: NSRect(x: 40, y: 30, width: 38, height: 26),
            shadowInsets: Fixture.insets, scale: 1, screen: nil)
    }

    // MARK: - Output

    func testTheWindowGoesOutOnItsOwnWithItsShadow() throws {
        try withDefaults(plain) {
            let controller = try makeController()
            controller.quickSaveWindow(try window(), id: 7)

            let image = try XCTUnwrap(output.images.first)
            XCTAssertEqual(output.images.count, 1)
            XCTAssertEqual(image.size, NSSize(width: 50, height: 44), "the window and its shadow")
            XCTAssertEqual(ImageProbe.pixelColor(image, x: 25, y: 19).map { Fixture.isWindowColor($0) }, true)
            let shadow = try XCTUnwrap(ImageProbe.pixelColor(image, x: 25, y: 40)).alphaComponent
            XCTAssertEqual(shadow, 0.4, accuracy: 0.02, "the desktop doesn't show through the shadow")
            XCTAssertFalse(output.sawAnOverlay)
        }
    }

    func testTheDisplayGoesOutPixelForPixel() throws {
        try withDefaults(plain) {
            let controller = try makeController()
            let capture = try displayCapture()
            controller.quickSaveDisplay(capture)

            let image = try XCTUnwrap(output.images.first)
            XCTAssertEqual(output.images.count, 1)
            XCTAssertEqual(image.size, try XCTUnwrap(NSScreen.main).frame.size)
            XCTAssertEqual(image.backingCGImage?.dataProvider?.data as Data?, capture.dataProvider?.data as Data?)
            XCTAssertFalse(output.sawAnOverlay)
        }
    }

    /// The pool keeps an overlay per display, and each remembers the look it
    /// was last used with. Nobody sees an instant capture before it is saved.
    func testTheLookIsTheOneSetNow() throws {
        try withDefaults(plain) {
            let defaults = UserDefaults.standard
            defaults.set(ImageEffectPreset.noir.rawValue, forKey: "effectsPreset")
            defaults.set(true, forKey: "beautifyEnabled")
            let controller = try makeController()

            defaults.set(ImageEffectPreset.none.rawValue, forKey: "effectsPreset")
            defaults.set(false, forKey: "beautifyEnabled")
            controller.quickSaveWindow(try window(), id: 7)
            let bare = try XCTUnwrap(output.images.last)
            XCTAssertEqual(bare.size, NSSize(width: 50, height: 44), "Beautify is off now")
            XCTAssertEqual(ImageProbe.pixelColor(bare, x: 25, y: 19).map { Fixture.isWindowColor($0) }, true,
                           "and so is the effect")

            defaults.set(ImageEffectPreset.noir.rawValue, forKey: "effectsPreset")
            controller.quickSaveWindow(try window(), id: 7)
            let gray = try XCTUnwrap(ImageProbe.pixelColor(try XCTUnwrap(output.images.last), x: 25, y: 19))
            XCTAssertEqual(gray.redComponent, gray.blueComponent, accuracy: 0.02, "the effect chosen since")
        }
    }

    // MARK: - Around it

    func testCaptureLastAreaKeepsTheAreaSomeoneSelected() throws {
        try withDefaults(plain) {
            let defaults = UserDefaults.standard
            let controller = try makeController()
            controller.quickSaveDisplay(try displayCapture())
            controller.quickSaveWindow(try window(), id: 7)
            XCTAssertEqual(defaults.string(forKey: "lastSelectionRect"), "{{1, 2}, {30, 40}}")
            XCTAssertEqual(defaults.string(forKey: "lastSelectionScreenFrame"), "{{0, 0}, {800, 600}}")

            // The same pooled overlay, now with somebody at it.
            let selection = NSRect(x: 20, y: 30, width: 200, height: 100)
            controller.setScreenshot(try displayCapture())
            controller.setAutoQuickSaveMode()
            controller.applySelection(selection)
            XCTAssertEqual(output.images.count, 3)
            XCTAssertEqual(defaults.string(forKey: "lastSelectionRect"), NSStringFromRect(selection))
        }
    }

    func testASavedMenuOrderGainsTheNewCapturesAtItsEnd() {
        let saved = ["quickCapture", "captureArea", "captureScreen", "captureOCR", "captureLastArea", "scrollCapture"]
        withDefaults([CaptureMenuItemID.userDefaultsKey: saved]) {
            XCTAssertEqual(CaptureMenuItemID.orderedItems().map(\.rawValue),
                           saved + ["captureActiveWindow", "captureFullScreenInstant"])
        }
    }
}

/// Keeps the pictures handed over, and whether an overlay was up meanwhile.
private final class OutputRecorder: OverlayWindowControllerDelegate {
    private(set) var images: [NSImage] = []
    private(set) var sawAnOverlay = false

    func overlayDidConfirm(_ controller: OverlayWindowController, capturedImage: NSImage?,
                           annotationData: CaptureAnnotationData?) {
        if let capturedImage { images.append(capturedImage) }
        if controller.isPresented { sawAnOverlay = true }
    }

    func overlayDidCancel(_ controller: OverlayWindowController) {}
    func overlayDidRequestPin(_ controller: OverlayWindowController, image: NSImage,
                              annotationData: CaptureAnnotationData?, source: PinSource?) {}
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
