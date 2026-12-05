import Cocoa
import XCTest

/// Image effects are applied to the capture on its way out, so a preset wired
/// to the wrong filter (or one that silently does nothing) ships in the file
/// the user shares.
@MainActor
final class ImageEffectsTests: XCTestCase {

    /// A photo-like image: flat colour can't show a tonal effect.
    private func sample() -> NSImage {
        ImageProbe.makeImage(width: 40, height: 40) { context in
            for x in 0..<40 {
                for y in stride(from: 0, to: 40, by: 2) {
                    context.setFillColor(CGColor(srgbRed: CGFloat(x) / 40,
                                                 green: CGFloat(y) / 40,
                                                 blue: 0.5, alpha: 1))
                    context.fill(CGRect(x: x, y: y, width: 1, height: 2))
                }
            }
        }
    }

    private func describe(_ image: NSImage) -> String { FieldDescriber.describe(image) }

    private func config(_ preset: ImageEffectPreset) -> ImageEffectsConfig {
        var config = ImageEffectsConfig()
        config.preset = preset
        return config
    }

    func testTheDefaultConfigIsIdentity() {
        XCTAssertTrue(ImageEffectsConfig().isIdentity)
    }

    func testAnyAdjustmentBreaksIdentity() {
        for change: (inout ImageEffectsConfig) -> Void in [
            { $0.preset = .noir }, { $0.brightness = 0.1 },
            { $0.contrast = 1.2 }, { $0.saturation = 0.5 }, { $0.sharpness = 0.4 },
        ] {
            var config = ImageEffectsConfig()
            change(&config)
            XCTAssertFalse(config.isIdentity)
        }
    }

    func testAnIdentityConfigReturnsTheSameImage() {
        let image = sample()
        XCTAssertTrue(ImageEffects.apply(to: image, config: ImageEffectsConfig()) === image)
    }

    func testEveryPresetChangesTheImage() {
        let image = sample()
        let original = describe(image)
        for preset in ImageEffectPreset.allCases where preset != .none {
            let result = describe(ImageEffects.apply(to: image, config: config(preset)))
            XCTAssertNotEqual(result, original, "\(preset.displayName) left the image untouched")
        }
    }

    func testEveryPresetProducesADistinctLook() {
        // Two presets rendering identically means one is wired to the wrong filter.
        var seen: [String: String] = [:]
        for preset in ImageEffectPreset.allCases where preset != .none {
            let rendered = describe(ImageEffects.apply(to: sample(), config: config(preset)))
            if let other = seen[rendered] {
                XCTFail("\(preset.displayName) renders identically to \(other)")
            }
            seen[rendered] = preset.displayName
        }
    }

    func testMonochromePresetsRemoveColour() throws {
        for preset in [ImageEffectPreset.noir, .mono] {
            let result = ImageEffects.apply(to: sample(), config: config(preset))
            let pixel = try XCTUnwrap(ImageProbe.pixelColor(result, x: 30, y: 10))
            XCTAssertEqual(pixel.redComponent, pixel.greenComponent, accuracy: 0.03, "\(preset.displayName)")
            XCTAssertEqual(pixel.greenComponent, pixel.blueComponent, accuracy: 0.03, "\(preset.displayName)")
        }
    }

    func testBrightnessMovesTheImageInTheRightDirection() throws {
        var brighter = ImageEffectsConfig()
        brighter.brightness = 0.3
        var darker = ImageEffectsConfig()
        darker.brightness = -0.3

        let source = sample()
        let base = try XCTUnwrap(ImageProbe.pixelColor(source, x: 20, y: 20)).redComponent
        let up = try XCTUnwrap(ImageProbe.pixelColor(ImageEffects.apply(to: source, config: brighter), x: 20, y: 20))
        let down = try XCTUnwrap(ImageProbe.pixelColor(ImageEffects.apply(to: source, config: darker), x: 20, y: 20))

        XCTAssertGreaterThan(up.redComponent, base)
        XCTAssertLessThan(down.redComponent, base)
    }

    func testSaturationCanRemoveColourEntirely() throws {
        var grey = ImageEffectsConfig()
        grey.saturation = 0
        let result = ImageEffects.apply(to: sample(), config: grey)
        let pixel = try XCTUnwrap(ImageProbe.pixelColor(result, x: 30, y: 10))
        XCTAssertEqual(pixel.redComponent, pixel.blueComponent, accuracy: 0.03)
    }

    func testEffectsKeepTheImageSize() {
        for preset in ImageEffectPreset.allCases {
            let result = ImageEffects.apply(to: sample(), config: config(preset))
            XCTAssertEqual(result.size, NSSize(width: 40, height: 40), "\(preset.displayName)")
        }
    }

    func testSharpnessIsApplied() {
        var sharp = ImageEffectsConfig()
        sharp.sharpness = 1.5
        XCTAssertNotEqual(describe(ImageEffects.apply(to: sample(), config: sharp)), describe(sample()))
    }

    func testDirectPixelsMatchTheFormerTIFFInputForEveryPreset() throws {
        let source = sample()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(source.tiffRepresentation)))
        let formerInput = NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: source.size)
        for preset in ImageEffectPreset.allCases where preset != .none {
            XCTAssertEqual(describe(ImageEffects.apply(to: source, config: config(preset))),
                           describe(ImageEffects.apply(to: formerInput, config: config(preset))))
        }
    }

    /// A Retina capture on a Display P3 screen: 160x120 pixels for 80x60 points.
    private func wideGamutRetinaSource() throws -> NSImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8,
            bytesPerRow: 160 * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let colorSpace = try XCTUnwrap(context.colorSpace)
        for (rect, color) in [
            (CGRect(x: 8, y: 6, width: 64, height: 64), [CGFloat(1), 0.2, 0.3, 0.4]),
            (CGRect(x: 60, y: 40, width: 30, height: 60), [CGFloat(0), 0.8, 0.1, 0.7]),
            (CGRect(x: 120, y: 20, width: 24, height: 40), [CGFloat(0.1), 0.2, 1, 1]),
        ] {
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: color)))
            context.fill(rect)
        }
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: CGSize(width: 80, height: 60))
    }

    private func rgbaBytes(_ image: NSImage) throws -> Data {
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let normalized = try HistoryImageSnapshot.Image.render(pixels, width: pixels.width, height: pixels.height)
        return try XCTUnwrap(normalized.dataProvider?.data) as Data
    }

    func testWideGamutRetinaEffectsMatchFormerTIFFInput() throws {
        let source = try wideGamutRetinaSource()
        let formerBitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(source.tiffRepresentation)))
        let formerInput = NSImage(cgImage: try XCTUnwrap(formerBitmap.cgImage), size: source.size)
        for preset in ImageEffectPreset.allCases where preset != .none {
            let config = ImageEffectsConfig(preset: preset)
            let actual = ImageEffects.apply(to: source, config: config)
            let expected = ImageEffects.apply(to: formerInput, config: config)
            let pixels = try XCTUnwrap(actual.cgImage(forProposedRect: nil, context: nil, hints: nil))
            XCTAssertEqual(actual.size, CGSize(width: 80, height: 60))
            XCTAssertEqual(pixels.width, 160)
            XCTAssertEqual(pixels.height, 120)
            XCTAssertEqual(pixels.colorSpace?.name, CGColorSpace(name: CGColorSpace.displayP3)?.name)
            let actualBytes = try rgbaBytes(actual), expectedBytes = try rgbaBytes(expected)
            XCTAssertEqual(actualBytes.count, expectedBytes.count)
            let largestDifference = zip(actualBytes, expectedBytes).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(largestDifference, 1, "\(preset) must match within one RGBA8 rounding step")
        }
    }

    func testEveryPresetHasADisplayName() {
        for preset in ImageEffectPreset.allCases {
            XCTAssertFalse(preset.displayName.isEmpty)
        }
    }

    func testADegenerateImageDoesNotCrashTheFilterChain() {
        var config = ImageEffectsConfig()
        config.preset = .vivid
        config.sharpness = 2
        _ = ImageEffects.apply(to: ImageProbe.solidImage(width: 1, height: 1), config: config)
        _ = ImageEffects.apply(to: NSImage(size: .zero), config: config)
    }
}
