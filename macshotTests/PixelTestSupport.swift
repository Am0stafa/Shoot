import Cocoa
import XCTest

/// A 1-px black and white checkerboard. Any resampling turns some of it
/// gray, and a shift by an odd number of pixels swaps every pixel.
enum Checkerboard {
    /// Pixel (x, y), counted from the top-left, is black when x + y is even.
    static func isBlack(x: Int, y: Int) -> Bool { (x + y) % 2 == 0 }

    static func cgImage(width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width where isBlack(x: x, y: y) {
                let i = (y * width + x) * 4
                bytes[i] = 0; bytes[i + 1] = 0; bytes[i + 2] = 0
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// An overlay whose full-screen screenshot is a checkerboard at `scale`.
    @MainActor
    static func overlay(points size: NSSize, scale: Int) -> OverlayView {
        let view = OverlayView()
        view.frame = NSRect(origin: .zero, size: size)
        view.screenshotImage = NSImage(cgImage: cgImage(width: Int(size.width) * scale,
                                                        height: Int(size.height) * scale), size: size)
        return view
    }
}

/// The exact pixels of an image the app rendered.
struct PixelGrid {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    /// Reads the bitmap itself: asking the NSImage for a CGImage with no
    /// hints lets AppKit re-render it for the main screen's scale.
    init(_ image: NSImage) throws {
        let rep = try XCTUnwrap(image.representations.first)
        let cgImage = try XCTUnwrap((rep as? NSBitmapImageRep)?.cgImage
            ?? rep.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: NSAffineTransform()]))
        try self.init(cgImage)
    }

    init(_ cgImage: CGImage) throws {
        width = cgImage.width
        height = cgImage.height
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try XCTUnwrap(context.data)
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                          count: width * height * 4))
    }

    /// RGBA of the pixel `x` from the left and `y` from the top.
    func rgba(_ x: Int, _ y: Int) -> [UInt8] {
        let i = (y * width + x) * 4
        return Array(bytes[i..<i + 4])
    }

    /// How many pixels differ from those of `other` by more than `tolerance` in
    /// any channel. Equal images, the usual case, take no time.
    func differences(from other: PixelGrid, by tolerance: Int = 0) -> Int {
        guard width == other.width, height == other.height else { return .max }
        if bytes == other.bytes { return 0 }
        return stride(from: 0, to: bytes.count, by: 4).filter { start in
            (start..<start + 4).contains { abs(Int(bytes[$0]) - Int(other.bytes[$0])) > tolerance }
        }.count
    }

    /// Every pixel in `columns` is the checkerboard pixel at
    /// (originX + x, originY + y): pure black or white, never shifted.
    func assertCheckerboard(originX: Int, originY: Int, columns: Range<Int>? = nil,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let mismatch = firstCheckerboardMismatch(originX: originX, originY: originY, columns: columns)
        XCTAssertNil(mismatch, "resampled or shifted pixels", file: file, line: line)
    }

    func isCheckerboard(originX: Int, originY: Int) -> Bool {
        firstCheckerboardMismatch(originX: originX, originY: originY, columns: nil) == nil
    }

    private func firstCheckerboardMismatch(originX: Int, originY: Int, columns: Range<Int>?) -> String? {
        for y in 0..<height {
            for x in columns ?? 0..<width {
                let expected: UInt8 = Checkerboard.isBlack(x: originX + x, y: originY + y) ? 0 : 255
                let pixel = rgba(x, y)
                if pixel != [expected, expected, expected, 255] {
                    return "(\(x), \(y)) is \(pixel), expected \(expected)"
                }
            }
        }
        return nil
    }
}
