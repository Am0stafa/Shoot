import Cocoa
import XCTest

/// A beautified capture is written at the capture's own pixels. Drawn on
/// demand, it came out at whatever scale the main screen had: a Retina capture
/// lost half of its resolution beside a 1x monitor.
@MainActor
final class BeautifyScaleTests: XCTestCase {

    private static let points = NSSize(width: 100, height: 50)

    private let styles: [(name: String, config: BeautifyConfig)] = {
        // Square corners, so every pixel of the capture shows.
        let window = BeautifyConfig(mode: .window, cornerRadius: 0)
        let rounded = BeautifyConfig(mode: .rounded, cornerRadius: 0)
        let snapped = BeautifyConfig(isWindowSnap: true)
        var shadowed = snapped
        shadowed.windowShadowInsets = WindowShadowInsets(top: 6, left: 8, bottom: 14, right: 8)
        return [("window", window), ("rounded", rounded), ("window snap", snapped), ("shadowed window", shadowed)]
    }()

    private func checkerboard(scale: Int) -> NSImage {
        NSImage(cgImage: Checkerboard.cgImage(width: Int(Self.points.width) * scale,
                                              height: Int(Self.points.height) * scale), size: Self.points)
    }

    /// What copy, save and history write.
    private func written(_ image: NSImage, _ config: BeautifyConfig) throws -> CGImage {
        try HistoryImageSnapshot.Image(BeautifyRenderer.render(image: image, config: config)).pixels
    }

    func testEveryStyleKeepsTheCapturesPixels() throws {
        for (name, base) in styles {
            for scale in [1, 2, 3] {
                for padding: CGFloat in [16, 33.4] {
                    let label = "\(name), \(scale)x, padding \(padding)"
                    var config = base
                    config.padding = padding
                    let result = BeautifyRenderer.render(image: checkerboard(scale: scale), config: config)
                    let written = try HistoryImageSnapshot.Image(result).pixels
                    XCTAssertEqual(CGFloat(written.width), result.size.width * CGFloat(scale), accuracy: 0.01, label)
                    XCTAssertEqual(CGFloat(written.height), result.size.height * CGFloat(scale), accuracy: 0.01, label)

                    let content = BeautifyRenderer.contentRect(forImageSize: Self.points, config: config)
                    let crop = CGRect(x: (content.minX * CGFloat(scale)).rounded(),
                                      y: ((result.size.height - content.maxY) * CGFloat(scale)).rounded(),
                                      width: content.width * CGFloat(scale), height: content.height * CGFloat(scale))
                    let pixels = try PixelGrid(try XCTUnwrap(written.cropping(to: crop)))
                    XCTAssertTrue(pixels.isCheckerboard(originX: 0, originY: 0), "\(label): resampled or moved")
                }
            }
        }
    }

    /// A 300 dpi file opened in the editor has neither 1 nor 2 pixels a point.
    func testAnImageAtAnOddScaleKeepsItsPixels() throws {
        let image = NSImage(cgImage: Checkerboard.cgImage(width: 404, height: 202),
                            size: NSSize(width: 96.96, height: 48.48))
        var config = BeautifyConfig(mode: .rounded, cornerRadius: 0)
        config.padding = 40
        let output = try written(image, config)
        XCTAssertEqual(output.width, 404 + 333, "166.7 px of padding on each side")
        let pixels = try PixelGrid(try XCTUnwrap(output.cropping(to: CGRect(x: 167, y: 166, width: 404, height: 202))))
        XCTAssertTrue(pixels.isCheckerboard(originX: 0, originY: 0))
    }

    /// Core Graphics measures a bitmap's shadows in pixels: left alone, they
    /// would be half as deep on a Retina capture as in the preview.
    func testTheShadowIsAsDeepAtEveryScale() throws {
        for (name, base) in styles where base.windowShadowInsets == nil {
            var config = base
            config.backgroundEnabled = false
            config.shadowRadius = 40
            let content = BeautifyRenderer.contentRect(forImageSize: Self.points, config: config)
            let depths: [CGFloat] = [4, 16, 32]
            let alphas = try [1, 2].map { scale -> [Double] in
                let output = try written(checkerboard(scale: scale), config)
                let grid = try PixelGrid(output)
                return depths.map { depth in
                    let fromBottom = Int(content.minY - depth) * scale
                    return Double(grid.rgba(Int(content.midX) * scale, output.height - fromBottom)[3]) / 255
                }
            }
            for (one, two) in zip(alphas[0], alphas[1]) {
                XCTAssertEqual(one, two, accuracy: 0.03, name)
            }
            XCTAssertGreaterThan(alphas[1][1], 0.1, "\(name): there is a shadow to compare")
        }
    }

    func testTheOutputStaysInTheCapturesColorSpace() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(colorSpace: p3, components: [0, 1, 0, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let capture = NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: 20, height: 10))
        for (name, config) in styles {
            XCTAssertEqual(try written(capture, config).colorSpace?.name, p3.name, name)
        }
    }

    /// A long scroll capture is taller than any texture the mesh could fill.
    func testALongCaptureStillGetsItsMesh() throws {
        guard #available(macOS 15.0, *) else { return }
        let style = try XCTUnwrap(BeautifyRenderer.styles.firstIndex { $0.meshDef != nil })
        let long = NSImage(cgImage: Checkerboard.cgImage(width: 40, height: 20_000), size: NSSize(width: 20, height: 10_000))
        var config = BeautifyConfig(mode: .rounded, styleIndex: style, shadowRadius: 0)
        config.padding = 40
        let output = try written(long, config)
        XCTAssertEqual(output.height, 20_160)
        let grid = try PixelGrid(try XCTUnwrap(output.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 40))))
        // The mesh's corners differ in color; the plain gradient it would fall
        // back to runs along the canvas and barely changes across its top.
        let left = grid.rgba(2, 2), right = grid.rgba(157, 2)
        XCTAssertGreaterThan(zip(left, right).map { abs(Int($0) - Int($1)) }.max() ?? 0, 40)
    }
}
