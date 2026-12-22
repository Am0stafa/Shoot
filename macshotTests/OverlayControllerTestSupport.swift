import Cocoa
import XCTest

/// Reaches the canvas inside a real overlay controller.
@MainActor
enum OverlayProbe {
    static func view(of controller: OverlayWindowController) -> OverlayView? {
        let number = Int(controller.windowNumber)
        guard let window = NSApp.windows.first(where: { $0.windowNumber == number }),
              let root = window.contentView else { return nil }
        return find(OverlayView.self, in: root)
    }

    private static func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = find(type, in: subview) { return found }
        }
        return nil
    }
}

/// Keeps what an overlay controller handed over, in order.
@MainActor
final class OverlayRequestRecorder: OverlayWindowControllerDelegate {
    /// What the other displays contribute, as the app delegate would stitch it.
    var crossScreenImage: NSImage?
    private(set) var requests: [String] = []
    private(set) var pinned: NSImage?
    private(set) var annotationData: CaptureAnnotationData?

    func overlayDidRequestPin(_ controller: OverlayWindowController, image: NSImage,
                              annotationData: CaptureAnnotationData?, source: PinSource?) {
        requests.append("pin")
        pinned = image
        self.annotationData = annotationData
    }

    func overlayDidCancel(_ controller: OverlayWindowController) { requests.append("cancel") }
    func overlayDidConfirm(_ controller: OverlayWindowController, capturedImage: NSImage?,
                           annotationData: CaptureAnnotationData?) { requests.append("confirm") }
    func overlayDidRequestOCR(_ controller: OverlayWindowController, result: OCRScanResult, image: NSImage?) {
        requests.append("ocr")
    }
    func overlayDidRequestUpload(_ controller: OverlayWindowController, image: NSImage,
                                 annotationData: CaptureAnnotationData?) { requests.append("upload") }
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
    func overlayCrossScreenImage(_ controller: OverlayWindowController) -> NSImage? { crossScreenImage }
    func overlayDidChangeSnapMode(_ controller: OverlayWindowController) {}
}
