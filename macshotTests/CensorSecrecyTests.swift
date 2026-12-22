import Cocoa
import XCTest

/// Pixelate and Blur show a coarse version of what they cover. The other modes
/// promise that nothing is left of it: whatever was there, the output is the
/// same, down to the last bit. So two captures that differ only in the pixels
/// a censor touches must not be told apart by their outputs.
@MainActor
final class CensorSecrecyTests: XCTestCase {

    static let settings: [String: Any?] = [
        "captureSnapMode": OverlayView.SnapMode.off.rawValue, "beautifyEnabled": false, "effectsPreset": nil,
        "effectsBrightness": nil, "effectsContrast": nil, "effectsSaturation": nil, "effectsSharpness": nil,
    ]
    static let size = NSSize(width: 100, height: 70)

    /// The modes that keep the promise.
    static let secretive = CensorMode.allCases.filter { $0 != .pixelate && $0 != .blur }

    static let places: [(String, NSRect)] = [
        ("whole points", NSRect(x: 20, y: 20, width: 40, height: 30)),
        ("between pixels", NSRect(x: 20.3, y: 20.7, width: 40.45, height: 30.6)),
        ("half a pixel off", NSRect(x: 20.25, y: 20.75, width: 40, height: 30)),
        ("a thin column", NSRect(x: 20.25, y: 10, width: 1.5, height: 45)),
        ("a thin row", NSRect(x: 12, y: 33.4, width: 70, height: 2.2)),
        ("over a corner", NSRect(x: 80.4, y: 50.6, width: 40, height: 40)),
        ("over a whole side", NSRect(x: -5, y: -5, width: 110, height: 30.5)),
        ("over everything", NSRect(x: -5, y: -5, width: 110, height: 80)),
    ]

    /// Random pixels everywhere. The seed only decides those that `rect` touches.
    static func capture(scale: Int, seed: UInt64, under rect: NSRect) -> NSImage {
        let width = Int(size.width) * scale, height = Int(size.height) * scale, s = CGFloat(scale)
        let columns = Int((rect.minX * s).rounded(.down))..<Int((rect.maxX * s).rounded(.up))
        let rows = Int(((size.height - rect.maxY) * s).rounded(.down))..<Int(((size.height - rect.minY) * s).rounded(.up))
        var outside = SeededGenerator(seed: 1), inside = SeededGenerator(seed: seed)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let around = outside.next(), covered = inside.next()
                let random = columns.contains(x) && rows.contains(y) ? covered : around
                for channel in 0..<3 {
                    bytes[(y * width + x) * 4 + channel] = UInt8(truncatingIfNeeded: random >> UInt64(8 * channel + 8))
                }
            }
        }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: image, size: size)
    }

    static func censor(_ mode: CensorMode, _ rect: NSRect) -> Annotation {
        let censor = Annotation(tool: .pixelate, startPoint: rect.origin,
                                endPoint: NSPoint(x: rect.maxX, y: rect.maxY), color: .black, strokeWidth: 2)
        censor.censorMode = mode
        censor.randomSeed = 1  // Scramble's pattern, the same for every censor here
        return censor
    }

    static func canvas(_ view: OverlayView, _ image: NSImage) -> OverlayView {
        view.frame = NSRect(origin: .zero, size: size)
        view.screenshotImage = image
        view.applySelection(NSRect(origin: .zero, size: size))
        return view
    }

    private func differences(_ a: PixelGrid, _ b: PixelGrid) -> Int {
        guard a.width == b.width, a.height == b.height else { return .max }
        var count = 0
        for y in 0..<a.height { for x in 0..<a.width where a.rgba(x, y) != b.rgba(x, y) { count += 1 } }
        return count
    }

    /// The censors of a finished drag, and those an output has to finish itself.
    func testOutputsCannotTellWhatWasCovered() throws {
        try withDefaults(Self.settings) {
            for (name, rect) in Self.places {
                for scale in [1, 2] {
                    let captures = [7, 8].map { Self.capture(scale: scale, seed: $0, under: rect) }
                    XCTAssertGreaterThan(differences(try PixelGrid(captures[0]), try PixelGrid(captures[1])), 0)
                    for mode in Self.secretive {
                        for isFinished in [true, false] {
                            for isEditor in [true, false] {
                                let outputs = try captures.map { image -> PixelGrid in
                                    let view = Self.canvas(isEditor ? EditorView() : OverlayView(), image)
                                    let censor = Self.censor(mode, rect)
                                    if isFinished { view.rebakeEffect(of: censor) }
                                    view.annotations = [censor]
                                    return try PixelGrid(try XCTUnwrap(view.captureSelectedRegion()))
                                }
                                XCTAssertEqual(outputs[0].width, Int(Self.size.width) * scale)
                                XCTAssertEqual(differences(outputs[0], outputs[1]), 0,
                                               "\(mode.label) \(name) at \(scale)x, finished: \(isFinished), editor: \(isEditor)")
                            }
                        }
                    }
                }
            }
        }
    }

    /// What is saved with an editable annotation is its cover.
    func testTheStoredCoverCannotTellEither() throws {
        for (name, rect) in Self.places {
            for scale in [1, 2] {
                for mode in Self.secretive {
                    let covers = try [UInt64(7), 8].map { seed -> Data in
                        let censor = Self.censor(mode, rect)
                        censor.sourceImage = Self.capture(scale: scale, seed: seed, under: rect)
                        censor.sourceImageBounds = NSRect(origin: .zero, size: Self.size)
                        censor.bakePixelate()
                        let cover = try XCTUnwrap(censor.bakedBlurNSImage?.backingCGImage, "\(mode.label) \(name)")
                        return try XCTUnwrap(NSBitmapImageRep(cgImage: cover).representation(using: .png, properties: [:]))
                    }
                    XCTAssertEqual(covers[0], covers[1], "\(mode.label) \(name) at \(scale)x")
                }
            }
        }
    }
}
