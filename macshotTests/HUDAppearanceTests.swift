import Cocoa
import XCTest

final class HUDAppearanceTests: XCTestCase {

    private func brightness(_ color: NSColor) -> CGFloat {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        var value: CGFloat = 0
        rgb.getHue(nil, saturation: nil, brightness: &value, alpha: nil)
        return value
    }

    func testMissingAppearanceStaysOnTheDarkPalette() {
        withDefaults([HUDAppearance.defaultsKey: nil]) {
            XCTAssertEqual(HUDAppearance.current, .dark)
            let aqua = NSAppearance(named: .aqua)!
            XCTAssertEqual(HUDAppearance.current.resolved(using: aqua), .dark)
            let colors = ToolbarLayout.colors(using: aqua)
            XCTAssertEqual(brightness(colors.background), brightness(ToolbarLayout.defaultBgColor), accuracy: 0.001)
            XCTAssertLessThan(brightness(colors.background), 0.5)
            XCTAssertGreaterThan(brightness(colors.icon), 0.9)
            XCTAssertEqual(ToolbarLayout.appearance(matching: colors.background)?.name, .darkAqua)
        }
    }

    func testExplicitDarkKeepsStoredColors() {
        withDefaults([HUDAppearance.defaultsKey: HUDAppearance.dark.rawValue]) {
            let aqua = NSAppearance(named: .aqua)!
            XCTAssertEqual(HUDAppearance.dark.resolved(using: aqua), .dark)
            let colors = ToolbarLayout.colors(using: aqua)
            XCTAssertEqual(brightness(colors.background), brightness(ToolbarLayout.storedBgColor), accuracy: 0.001)
            XCTAssertEqual(brightness(colors.icon), brightness(ToolbarLayout.storedIconColor), accuracy: 0.001)
            XCTAssertLessThan(brightness(colors.background), 0.5)
        }
    }

    func testLightUsesFixedPaletteEvenWhenStoredIconIsWhite() {
        withDefaults([
            HUDAppearance.defaultsKey: HUDAppearance.light.rawValue,
            "toolbarIconColor": nil,
            "toolbarBgColor": nil,
        ]) {
            let darkAqua = NSAppearance(named: .darkAqua)!
            XCTAssertEqual(HUDAppearance.light.resolved(using: darkAqua), .light)
            XCTAssertGreaterThan(brightness(ToolbarLayout.storedIconColor), 0.9)
            let colors = ToolbarLayout.colors(using: darkAqua)
            XCTAssertGreaterThan(brightness(colors.background), 0.5)
            XCTAssertLessThan(brightness(colors.icon), 0.5)
            XCTAssertEqual(ToolbarLayout.appearance(matching: colors.background)?.name, .aqua)
        }
    }

    func testSystemFollowsTheInjectedAppearance() {
        withDefaults([HUDAppearance.defaultsKey: HUDAppearance.system.rawValue]) {
            let aqua = NSAppearance(named: .aqua)!
            let darkAqua = NSAppearance(named: .darkAqua)!
            XCTAssertEqual(HUDAppearance.system.resolved(using: aqua), .light)
            XCTAssertEqual(HUDAppearance.system.resolved(using: darkAqua), .dark)
            let light = ToolbarLayout.colors(using: aqua)
            let dark = ToolbarLayout.colors(using: darkAqua)
            XCTAssertGreaterThan(brightness(light.background), 0.5)
            XCTAssertLessThan(brightness(light.icon), 0.5)
            XCTAssertLessThan(brightness(dark.background), 0.5)
            XCTAssertGreaterThan(brightness(dark.icon), 0.9)
        }
    }

    /// Existing installs have no `hudAppearance` key: the chrome must paint
    /// exactly the stored theme colors, as before the setting existed.
    func testDefaultChromeColorsAreTheStoredTheme() {
        withDefaults([HUDAppearance.defaultsKey: nil]) {
            XCTAssertFalse(ToolbarLayout.usesLightPalette)
            XCTAssertEqual(ToolbarLayout.iconColor, ToolbarLayout.storedIconColor)
            XCTAssertEqual(ToolbarLayout.bgColor, ToolbarLayout.storedBgColor)
        }
    }

    func testUnknownStoredValueFallsBackToDark() {
        withDefaults([HUDAppearance.defaultsKey: "sepia"]) {
            XCTAssertEqual(HUDAppearance.current, .dark)
            XCTAssertFalse(ToolbarLayout.usesLightPalette)
        }
    }

    func testFixedLightUsesTheLightPaletteWithoutAnAppearance() {
        withDefaults([HUDAppearance.defaultsKey: HUDAppearance.light.rawValue]) {
            XCTAssertEqual(HUDAppearance.current.resolved, .light)
            XCTAssertTrue(ToolbarLayout.usesLightPalette)
            XCTAssertEqual(ToolbarLayout.bgColor, ToolbarLayout.lightBgColor)
            XCTAssertEqual(ToolbarLayout.iconColor, ToolbarLayout.lightIconColor)
            XCTAssertEqual(ToolbarLayout.appearance?.name, .aqua)
        }
    }

    /// The title of Done has the system's text color: on a dark Mac it was white on the light toolbar.
    @MainActor
    func testDoneCanBeReadWithEveryToolbarAndSystemAppearance() throws {
        func luminance(_ color: NSColor) throws -> CGFloat {
            let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
            func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        let cream = NSColor(srgbRed: 0.98, green: 0.94, blue: 0.85, alpha: 1)
        let toolbars: [(String, HUDAppearance, NSColor?)] = [("dark", .dark, nil), ("light", .light, nil), ("custom", .dark, cream)]
        for system in [NSAppearance.Name.aqua, .darkAqua] {
            for (name, look, custom) in toolbars {
                try withDefaults([HUDAppearance.defaultsKey: look.rawValue, "toolbarBgColor": nil]) {
                    if let custom { ToolbarLayout.saveBgColor(custom) }
                    let window = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 32))
                    window.appearance = NSAppearance(named: system)
                    let bar = EditorTopBarView(frame: window.bounds)
                    window.addSubview(bar)
                    bar.showDoneButton()
                    bar.layoutSubtreeIfNeeded()
                    let done = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSButton }.first { $0.title == L("Done") })
                    let picture = try XCTUnwrap(done.bitmapImageRepForCachingDisplay(in: done.bounds))
                    done.cacheDisplay(in: done.bounds, to: picture)

                    let background = try luminance(ToolbarLayout.bgColor)
                    var contrast: CGFloat = 1
                    for y in 0..<picture.pixelsHigh {
                        for x in 0..<picture.pixelsWide {
                            // The middle of a stroke, not its soft edges.
                            guard let color = picture.colorAt(x: x, y: y), color.alphaComponent > 0.8 else { continue }
                            let luminance = try luminance(color)
                            contrast = max(contrast, (max(luminance, background) + 0.05) / (min(luminance, background) + 0.05))
                        }
                    }
                    XCTAssertGreaterThan(contrast, 4.5, "\(name) toolbar, \(system.rawValue)")
                }
            }
        }
    }
}
