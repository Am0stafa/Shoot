import Cocoa
import XCTest

/// With a ratio or a fixed size active the selection doesn't follow the pointer. What it keeps
/// to shows before a drag, during it and beside the size, whether or not the capture
/// instructions are hidden. Freeform shows nothing.
@MainActor
final class PresetLockTests: XCTestCase {

    private let wide = OverlayView.PreSelectionPreset.ratio(16.0 / 9)
    private let start = NSPoint(x: 200, y: 200), end = NSPoint(x: 520, y: 380)  // 16 : 9 already

    private func settings(hidden: Bool) -> [String: Any?] {
        ["hideCaptureInstructions": hidden, "keepAspectRatio": false, "keepAspectRatioValue": 0,
         "captureSnapMode": OverlayView.SnapMode.off.rawValue, "magnifierMode": MagnifierMode.off.rawValue,
         "hudAppearance": nil, "doubleClickToCopy": false, "lastUsedTool": nil]
    }

    private func overlay(_ preset: OverlayView.PreSelectionPreset) -> OverlayView {
        let view = OverlayView()
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        view.screenshotImage = ImageProbe.solidImage(width: 800, height: 600)
        view.setPreSelectionPreset(preset)
        return view
    }

    private func send(_ type: NSEvent.EventType, at point: NSPoint, to view: OverlayView) {
        let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        default: view.mouseUp(with: event)
        }
    }

    @discardableResult
    private func drawn(_ view: OverlayView) throws -> PixelGrid {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try PixelGrid(XCTUnwrap(bitmap.cgImage))
    }

    private func button(on view: OverlayView) -> PreSelectionPresetButton? {
        view.subviews.compactMap { $0 as? PreSelectionPresetButton }.first { !$0.isHidden }
    }

    func testAnActivePresetShowsBeforeADrag() throws {
        for hidden in [true, false] {
            try withDefaults(settings(hidden: hidden)) {
                for (preset, name) in [(wide, "16 : 9"), (.resolution(w: 1920, h: 1080), "1920 × 1080")] {
                    let view = overlay(preset)
                    try drawn(view)
                    let button = try XCTUnwrap(self.button(on: view), "\(name), instructions hidden: \(hidden)")
                    XCTAssertTrue(button.title.contains(name))
                    XCTAssertGreaterThan(button.frame.width, button.attributedTitle.size().width)
                    XCTAssertTrue(view.bounds.contains(button.frame))

                    // Cleared, only the button of the instructions is left.
                    view.setPreSelectionPreset(.freeform)
                    try drawn(view)
                    XCTAssertEqual(self.button(on: view)?.title, hidden ? nil : "")
                }
            }
        }
    }

    func testADragSaysWhatItKeepsTo() throws {
        for hidden in [true, false] {
            try withDefaults(settings(hidden: hidden)) {
                let pictures = try [.freeform, wide].map { preset -> PixelGrid in
                    let view = overlay(preset)
                    send(.leftMouseDown, at: start, to: view)
                    send(.leftMouseDragged, at: end, to: view)
                    let picture = try drawn(view)
                    XCTAssertEqual(view.selectionRect, NSRect(x: 200, y: 200, width: 320, height: 180),
                                   "precondition: both select the same")
                    XCTAssertNil(button(on: view))
                    return picture
                }
                XCTAssertGreaterThan(pictures[0].differences(from: pictures[1], by: 40), 200, "hidden: \(hidden)")
                if hidden {
                    // The pill is below the selection. Without a preset there is only the dimmed picture.
                    let scale = pictures[0].width / 800
                    let below = (100 * scale..<700 * scale).map { pictures[0].rgba($0, (600 - 180) * scale) }
                    XCTAssertEqual(Set(below).count, 1, "freeform shows nothing")
                }
            }
        }
    }

    func testTheSizeBoxNamesThePreset() throws {
        try withDefaults(settings(hidden: true)) {
            let widths = try [.freeform, wide].map { preset -> CGFloat in
                let view = overlay(preset)
                view.showToolbars = true
                send(.leftMouseDown, at: start, to: view)
                send(.leftMouseDragged, at: end, to: view)
                send(.leftMouseUp, at: end, to: view)
                view.updateResolutionBox()
                let box = try XCTUnwrap(view.subviews.compactMap { $0 as? ResolutionBoxView }.first)
                let button = try XCTUnwrap(box.subviews.compactMap { $0 as? NSButton }.first)
                XCTAssertEqual(button.title.contains("16 : 9"), preset == wide)
                XCTAssertTrue(box.bounds.contains(button.frame), "the name fits in the box")
                XCTAssertGreaterThan(button.frame.width, button.attributedTitle.size().width)
                return box.frame.width
            }
            XCTAssertGreaterThan(widths[1], widths[0])
        }
    }
}
