import Cocoa
import XCTest

/// Overlays are made at launch and kept. A capture must start with what was
/// picked since, in an editor window or in Settings, not with the settings of
/// the launch.
@MainActor
final class PooledOverlayDrawingSettingsTests: XCTestCase {

    private static let canvas = NSRect(x: 0, y: 0, width: 400, height: 300)
    private static let picked = NSColor(srgbRed: 1, green: 0x37 / 255, blue: 0x5F / 255, alpha: 1)

    private static func archived(_ color: NSColor) -> Data {
        try! NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: true)
    }

    /// Everything a drawing view remembers, each set to something other than
    /// its default. One key, one property.
    private static let otherSettings: [String: Any] = [
        "lastUsedColor": archived(picked), "lastUsedColorOpacity": 0.6, "customColors": ["FF375F", "", "00FF00"],
        "currentStrokeWidth": 8.0, "numberStrokeWidth": 5.0, "markerStrokeWidth": 11.0, "stampSize": 96.0,
        "numberStartAt": 4, "numberFormat": 1,
        "currentLineStyle": 1, "currentArrowStyle": 2, "arrowReversed": true,
        "currentRectFillStyle": 1, "currentRectCornerRadius": 12.0,
        "pencilSmoothMode": 0, "pencilPressureEnabled": true, "smartMarkerEnabled": true,
        "measureInPoints": true, "measureClampToSelection": false,
        "loupeSize": 200.0, "loupeMagnification": 3.0, "loupeOutlineEnabled": true, "loupeOutlineColor": archived(.blue),
        "textFontSize": 33.0, "textFontFamily": "Helvetica", "textBold": true, "textItalic": true, "textUnderline": true,
        "textStrikethrough": true, "textAlignment": "center", "textBgEnabled": true, "textBgColor": archived(.green),
        "textOutlineEnabled": true, "textOutlineColor": archived(.red),
        "textGlyphStrokeEnabled": true, "textGlyphStrokeColor": archived(.blue),
        "beautifyEnabled": true, "beautifyStyleIndex": 3, "beautifyMode": 1, "beautifyPadding": 20.0,
        "beautifyCornerRadius": 4.0, "beautifyShadowRadius": 5.0, "beautifyBackgroundEnabled": false,
        "beautifyBgBlur": 7.0,
        "effectsPreset": 1, "effectsBrightness": 0.2, "effectsContrast": 1.3, "effectsSaturation": 0.4,
        "effectsSharpness": 0.5,
    ]
    private static let noSettings: [String: Any?] = otherSettings.mapValues { _ in nil }

    /// Every stored property of a drawing view and of its text tool, described.
    private func properties(of view: OverlayView) -> [String: String] {
        Reflect.describedProperties(of: view).merging(
            Reflect.describedProperties(of: view.textEditor).map { ("textEditor.\($0)", $1) }) { own, _ in own }
    }

    func testAPooledOverlayStartsACaptureLikeANewOne() {
        withDefaults(Self.noSettings) {
            let pooled = OverlayView(frame: Self.canvas)
            let atLaunch = properties(of: pooled)
            let secondView = properties(of: OverlayView(frame: Self.canvas))
            for (key, value) in Self.otherSettings { UserDefaults.standard.set(value, forKey: key) }
            let new = properties(of: OverlayView(frame: Self.canvas))
            // Left out: what differs between any two views, such as identifiers.
            let remembered = new.keys.filter { atLaunch[$0] == secondView[$0] && new[$0] != atLaunch[$0] }.sorted()
            XCTAssertEqual(remembered.count, Self.otherSettings.count, "\(remembered)")

            pooled.prepareForSession()
            let started = properties(of: pooled)
            for name in remembered { XCTAssertEqual(started[name], new[name], name) }

            // Nothing stored any more: "Remember last tool" is off, or the settings were reset.
            for key in Self.otherSettings.keys { UserDefaults.standard.removeObject(forKey: key) }
            pooled.prepareForSession()
            let cleared = properties(of: pooled)
            for name in remembered { XCTAssertEqual(cleared[name], atLaunch[name], name) }
        }
    }

    /// It is chosen in an editor window, or comes with imported settings, while
    /// the overlay waits with the one before.
    func testACaptureHasTheBeautifyPictureChosenLast() throws {
        func picture(red: CGFloat, blue: CGFloat) -> Data {
            ImageProbe.solidImage(color: CGColor(srgbRed: red, green: 0, blue: blue, alpha: 1)).tiffRepresentation!
        }
        try withDefaults(Self.noSettings.merging([
            "beautifyStyleIndex": -1, "beautifyCustomBgImageData": picture(red: 1, blue: 0),
        ]) { $1 }) {
            let pooled = OverlayView(frame: Self.canvas)
            func startCapture() throws -> NSImage {
                pooled.prepareForSession()
                pooled.screenshotImage = ImageProbe.solidImage(width: 40, height: 30)
                return try XCTUnwrap(pooled.beautifyConfig.customBackgroundImage)
            }
            pooled.reset()  // the end of a capture
            let first = try startCapture()
            XCTAssertTrue(try startCapture() === first, "the same picture isn't read again")

            UserDefaults.standard.set(picture(red: 0, blue: 1), forKey: "beautifyCustomBgImageData")
            let color = try XCTUnwrap(ImageProbe.pixelColor(try startCapture(), x: 1, y: 1))
            XCTAssertEqual([color.redComponent, color.blueComponent], [0, 1])
        }
    }

    func testOpeningTheEditorFromAPooledOverlayKeepsTheColourPickedInAnother() {
        withDefaults(Self.noSettings) {
            let pooled = OverlayView(frame: Self.canvas)
            let editor = EditorView(frame: Self.canvas)
            editor.currentColor = Self.picked

            pooled.prepareForSession()
            let next = EditorView(frame: Self.canvas)
            next.currentColor = pooled.currentColor  // what "Open in Editor Window" hands over, and stores
            XCTAssertEqual(PresetColorPalette.hex(OverlayView(frame: Self.canvas).currentColor), "FF375F")
        }
    }

    func testTheToolLastUsedInAnEditorIsReadyButNotArmed() {
        withDefaults(["rememberLastTool": nil, "lastUsedTool": nil, "startCapturesInMoveMode": true,
                      "openEditorAfterSelection": false, "boundarySnapEnabled": false]) {
            defer { OverlayView.resetRememberedTool() }
            let pooled = OverlayView(frame: Self.canvas)
            EditorView(frame: Self.canvas).currentTool = .ellipse
            pooled.prepareForSession()
            XCTAssertEqual(pooled.currentTool, .ellipse)
            pooled.applySelection(NSRect(x: 50, y: 50, width: 200, height: 150))
            XCTAssertFalse(pooled.toolHasOptionsRow, "a capture still starts in move mode")
        }
    }
}
