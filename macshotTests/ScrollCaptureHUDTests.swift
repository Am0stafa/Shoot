import Cocoa
import XCTest

/// The bar of a scroll capture: its buttons keep their place whatever it says,
/// every text fits in every language, and it follows the toolbar's colors.
@MainActor
final class ScrollCaptureHUDTests: XCTestCase {

    private func status(_ message: ScrollCaptureStatus.Message?, scrolling: Bool = false, canUndo: Bool = true) -> ScrollCaptureStatus {
        ScrollCaptureStatus(pixelSize: CGSize(width: 2400, height: 260_000), isAutoScrolling: scrolling, canUndo: canUndo, message: message)
    }

    private func subviews<View: NSView>(_ type: View.Type, of view: NSView) -> [View] { view.subviews.compactMap { $0 as? View } }

    // MARK: - Layout

    /// A message that comes or goes must not take a button away from under the
    /// pointer. It goes below the buttons, or above them where the screen ends.
    func testAMessageMovesNoButton() {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 982), visible = NSRect(x: 0, y: 60, width: 1512, height: 884)
        func layout(_ messageHeight: CGFloat?, isOnTop: Bool = false) -> ScrollCaptureHUDLayout {
            ScrollCaptureHUDLayout(infoWidth: 190, autoScrollWidth: 96, doneWidth: 60, messageHeight: messageHeight.map { height in { _ in height } },
                                   messageIsOnTop: isOnTop)
        }
        var places: Set<Bool> = []
        for bottom in [500, 110, 60] as [CGFloat] {
            let selection = NSRect(x: 300, y: bottom, width: 700, height: 880 - bottom)
            func buttons(_ messageHeight: CGFloat?) -> [NSRect] {
                let row = ScrollCaptureHUDPanel.hudFrame(size: layout(nil).size, selectionScreenRect: selection, screenFrame: screen,
                                                         visibleFrame: visible, topInset: 32)
                let (frame, isOnTop) = ScrollCaptureHUDPanel.grown(from: row, to: layout(messageHeight).size.height, in: visible)
                let parts = layout(messageHeight, isOnTop: isOnTop)
                XCTAssertTrue(visible.contains(frame), "\(frame)")
                if let message = parts.message {
                    places.insert(isOnTop)
                    XCTAssertTrue(NSRect(origin: .zero, size: frame.size).contains(message))
                    XCTAssertFalse([parts.info, parts.undo, parts.autoScroll, parts.done].contains { $0.intersects(message) })
                }
                return [parts.undo, parts.autoScroll, parts.done].map { $0.offsetBy(dx: frame.minX, dy: frame.minY) }
            }
            XCTAssertEqual(buttons(28), buttons(nil), "selection from \(bottom)")
        }
        XCTAssertEqual(places, [true, false])
    }

    /// The bar is as wide as the longest texts it can show, so nothing is cut off
    /// and it doesn't grow while the page scrolls.
    func testEveryTextFitsInEveryLanguage() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("macshot")
        let locales = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil).filter { $0.pathExtension == "lproj" }
        var checked = 0
        for locale in locales {
            guard let table = NSDictionary(contentsOf: locale.appendingPathComponent("Localizable.strings")) as? [String: String] else { continue }
            let code = locale.deletingPathExtension().lastPathComponent
            func text(_ key: String) -> String { table[key] ?? key }
            let hud = ScrollCaptureHUDView()
            // Until a message is translated, one as long as translations get stands in for it.
            hud.texts = .init(title: text("Scroll Capture"), autoScroll: text("Auto Scroll"), scrolling: text("Scrolling..."), done: text("Done"),
                              message: { let key = ScrollCaptureHUDView.text(for: $0); return table[key] ?? key + " " + key.prefix(key.count / 2) })
            let width = hud.frame.width
            XCTAssertLessThan(width, 640, "\(code): fits a small display")
            for message in [nil] + ScrollCaptureStatus.Message.allCases {
                for isScrolling in [false, true] {
                    hud.show(status(message, scrolling: isScrolling), backingScale: 1)
                    XCTAssertEqual(hud.frame.width, width, code)
                    let shown = hud.subviews.filter { !$0.isHidden }
                    for (index, view) in shown.enumerated() {
                        XCTAssertTrue(hud.bounds.contains(view.frame), "\(code): \(view)")
                        for other in shown[(index + 1)...] { XCTAssertFalse(view.frame.intersects(other.frame), "\(code): \(view) \(other)") }
                    }
                    for button in subviews(NSButton.self, of: hud) {
                        XCTAssertLessThanOrEqual(button.attributedTitle.size().width, button.frame.width - 16, "\(code): \(button.title)")
                    }
                    for label in subviews(NSTextField.self, of: hud) where !label.isHidden {
                        let needed = label.sizeThatFits(NSSize(width: label.frame.width, height: .greatestFiniteMagnitude))
                        XCTAssertLessThanOrEqual(needed.height, label.frame.height + 0.5, "\(code): \(label.stringValue)")
                        XCTAssertLessThanOrEqual(needed.width, label.frame.width + 0.5, "\(code): \(label.stringValue)")
                    }
                }
            }
            checked += 1
        }
        XCTAssertEqual(checked, 40)
    }

    // MARK: - Buttons

    func testTheButtonsAskForWhatTheySay() {
        let hud = ScrollCaptureHUDView()
        var asked: [ScrollCaptureHUDView.Control] = []
        hud.onControl = { asked.append($0) }
        hud.show(status(nil), backingScale: 2)
        subviews(NSButton.self, of: hud).forEach { $0.performClick(nil) }
        XCTAssertEqual(asked, [.undo, .autoScroll, .done])
        hud.show(status(nil, canUndo: false), backingScale: 2)
        subviews(NSButton.self, of: hud).forEach { $0.performClick(nil) }
        XCTAssertEqual(asked, [.undo, .autoScroll, .done, .autoScroll, .done], "nothing to undo")
    }

    /// macOS shows no tooltips for an app in the background, so the bar explains
    /// the button the pointer rests on itself, with its keys.
    func testRestingOnAButtonShowsWhatItDoesAndItsKeys() throws {
        let panel = ScrollCaptureHUDPanel(), hud = panel.hudView
        defer { panel.close() }
        hud.show(status(nil), backingScale: 2)
        panel.setFrame(NSRect(x: 300, y: 300, width: hud.frame.width, height: hud.frame.height), display: false)
        let buttons = subviews(NSButton.self, of: hud)
        func rest(on button: NSButton, at time: TimeInterval) {
            panel.pointerIs(at: panel.convertPoint(toScreen: hud.convert(NSPoint(x: button.frame.midX, y: button.frame.midY), to: nil)), now: time)
        }
        rest(on: buttons[1], at: 10)
        XCTAssertNil(panel.hintText, "not while the pointer passes over it")
        rest(on: buttons[1], at: 10.6)
        XCTAssertEqual(panel.hintText, "\(L("Auto Scroll")) (⌃⌥A)")
        hud.show(status(nil, scrolling: true), backingScale: 2)
        rest(on: buttons[1], at: 10.7)
        XCTAssertEqual(panel.hintText, "\(L("Stop Auto Scroll")) (⌃⌥A)")
        rest(on: buttons[0], at: 10.8)
        XCTAssertNil(panel.hintText)
        rest(on: buttons[0], at: 11.4)
        XCTAssertEqual(panel.hintText, "\(L("Undo last part")) (⌃⌥Z)")
        panel.pointerIs(at: NSPoint(x: 10, y: 10), now: 11.5)
        XCTAssertNil(panel.hintText)
    }

    // MARK: - Colors

    /// Contrast as WCAG has it, 1 to 21.
    private func contrast(_ a: NSColor, _ b: NSColor) throws -> CGFloat {
        func luminance(_ color: NSColor) throws -> CGFloat {
            let color = try XCTUnwrap(color.usingColorSpace(.sRGB))
            func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        let (x, y) = (try luminance(a), try luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// Dark, Light, and a light theme of the user's own, changed while the bar is up.
    func testEveryTextIsReadableInEveryPalette() throws {
        let hud = ScrollCaptureHUDView()
        let paper = NSColor(srgbRed: 0.98, green: 0.95, blue: 0.88, alpha: 1), ink = NSColor(srgbRed: 0.25, green: 0.15, blue: 0.1, alpha: 1)
        func archived(_ color: NSColor) throws -> Data { try NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: false) }
        let palettes: [(name: String, defaults: [String: Any?], isLight: Bool)] = [
            ("dark", [HUDAppearance.defaultsKey: HUDAppearance.dark.rawValue, "toolbarIconColor": nil, "toolbarBgColor": nil], false),
            ("light", [HUDAppearance.defaultsKey: HUDAppearance.light.rawValue, "toolbarIconColor": nil, "toolbarBgColor": nil], true),
            ("own", [HUDAppearance.defaultsKey: HUDAppearance.dark.rawValue, "toolbarIconColor": try archived(ink), "toolbarBgColor": try archived(paper)], true),
        ]
        for palette in palettes {
            try withDefaults(palette.defaults) {
                NotificationCenter.default.post(name: .toolbarColorsDidChange, object: nil)
                XCTAssertEqual(hud.appearance?.name, palette.isLight ? .aqua : .darkAqua, palette.name)
                for isScrolling in [false, true] {
                    hud.show(status(.covered, scrolling: isScrolling), backingScale: 2)
                    let bar = try XCTUnwrap(hud.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB))
                    XCTAssertEqual(bar, ToolbarLayout.bgColor.usingColorSpace(.sRGB), palette.name)
                    for label in subviews(NSTextField.self, of: hud) {
                        XCTAssertGreaterThan(try contrast(try XCTUnwrap(label.textColor), bar), 4.5, "\(palette.name): \(label.stringValue)")
                    }
                    for button in subviews(NSButton.self, of: hud) where button.attributedTitle.length > 0 {
                        let fill = try XCTUnwrap(button.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB))
                        let behind = try XCTUnwrap(bar.blended(withFraction: fill.alphaComponent, of: fill.withAlphaComponent(1)))
                        let text = try XCTUnwrap(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
                        XCTAssertGreaterThan(try contrast(text, behind), 4.5, "\(palette.name): \(button.attributedTitle.string)")
                    }
                }
            }
        }
        NotificationCenter.default.post(name: .toolbarColorsDidChange, object: nil)
    }
}
