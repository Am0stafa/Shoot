import CoreGraphics
import Darwin
import Foundation

/// The bitmap a scroll capture grows in. Rows are added at its end in place, so
/// a strip costs that strip and not a copy of everything stitched so far.
///
/// Address space for the longest image is set aside once. macOS gives memory
/// only to rows that have been drawn, so a short capture stays small, and the
/// pixels never move or exist twice while the image grows.
///
/// Rows and rectangles count from the top left. Pixels are BGRA in memory.
/// Not thread-safe: use one instance from one place at a time.
nonisolated final class ScrollCanvas {

    let width: Int
    /// Rows that fit.
    let capacity: Int
    let colorSpace: CGColorSpace
    /// Rows drawn so far.
    private(set) var rows = 0

    var bytesPerRow: Int { width * 4 }

    private let base: UnsafeMutableRawPointer
    private let reservedBytes: Int
    /// The memory went to the finished image, which frees it.
    private var isHandedOver = false

    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// What a step replaced in the rows that were there before it.
    private struct Step {
        let rows: Int
        var replaced: [(rows: Range<Int>, pixels: Data)] = []
    }
    private var steps: [Step] = []

    /// - Parameter wanted: rows to make room for. It gets less when the address
    ///   space runs out, and then has no room for what doesn't fit.
    init(width: Int, capacity wanted: Int, colorSpace: CGColorSpace?) {
        let bytesPerRow = max(1, width) * 4
        var room = max(1, min(wanted, Int.max / bytesPerRow / 2)), memory: UnsafeMutableRawPointer?
        while memory == nil, room > 0 {
            let mapped = mmap(nil, Self.pageAligned(room * bytesPerRow), PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0)
            if mapped != MAP_FAILED { memory = mapped } else { room /= 2 }
        }
        self.width = max(1, width)
        capacity = room
        base = memory ?? UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow, alignment: 16)
        reservedBytes = room > 0 ? Self.pageAligned(room * bytesPerRow) : 0
        // The frames' own space when a bitmap can have it, so nothing is converted.
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let first = base
        self.colorSpace = [colorSpace, srgb].compactMap { $0 }.first { space in
            CGContext(data: first, width: max(1, width), height: 1, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                      space: space, bitmapInfo: Self.bitmapInfo) != nil
        } ?? srgb
    }

    deinit {
        if reservedBytes == 0 { base.deallocate() } else if !isHandedOver { munmap(base, reservedBytes) }
    }

    private static func pageAligned(_ bytes: Int) -> Int {
        let page = Int(getpagesize())
        return (bytes + page - 1) / page * page
    }

    // MARK: - Drawing

    /// Adds `strip` below the last row. False when it doesn't fit.
    @discardableResult
    func append(_ strip: CGImage) -> Bool {
        guard strip.width == width, rows + strip.height <= capacity, !isHandedOver else { return false }
        let top = rows
        rows += strip.height
        draw(strip, at: CGRect(x: 0, y: top, width: width, height: strip.height))
        return true
    }

    /// Draws `image` over what is at `rect`, a whole number of pixels inside the rows drawn so far.
    func draw(_ image: CGImage, at rect: CGRect) {
        let span = Int(rect.minY)..<Int(rect.maxY)
        withContext(rows: span) { context in
            context.draw(image, in: CGRect(x: rect.minX, y: 0, width: rect.width, height: CGFloat(span.count)))
        }
    }

    func fill(_ color: CGColor, columns: Range<Int>, rows span: Range<Int>) {
        withContext(rows: span) { context in
            context.setFillColor(color)
            context.fill(CGRect(x: columns.lowerBound, y: 0, width: columns.count, height: span.count))
        }
    }

    /// Removes the rows from `count` on.
    func truncate(to count: Int) {
        guard count >= 0, count < rows else { return }
        keepForUndo(count..<rows)
        rows = count
    }

    /// A context over `span` alone: drawing can't reach any other row.
    private func withContext(rows span: Range<Int>, _ body: (CGContext) -> Void) {
        guard !isHandedOver, !span.isEmpty, span.lowerBound >= 0, span.upperBound <= rows else { return }
        keepForUndo(span)
        guard let context = CGContext(data: base + span.lowerBound * bytesPerRow, width: width, height: span.count,
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace,
                                      bitmapInfo: Self.bitmapInfo) else { return }
        body(context)
    }

    // MARK: - Reading

    /// Brightness (0...255) of a pixel in the rows drawn so far.
    func luma(row: Int, x: Int) -> Int {
        let pixel = (base + row * bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
        return (Int(pixel[2]) * 299 + Int(pixel[1]) * 587 + Int(pixel[0]) * 114) / 1000
    }

    /// Lends `span` as an image without copying it. The image is only good inside `body`.
    func withImage(rows span: Range<Int>, _ body: (CGImage) -> Void) {
        guard !isHandedOver, !span.isEmpty, span.lowerBound >= 0, span.upperBound <= rows,
              let provider = CGDataProvider(dataInfo: nil, data: base + span.lowerBound * bytesPerRow, size: span.count * bytesPerRow,
                                            releaseData: { _, _, _ in }),
              let image = image(rows: span.count, provider: provider) else { return }
        body(image)
    }

    /// The finished image. It takes over the pixels instead of copying them, so
    /// the canvas can't be used afterwards.
    func handOver() -> CGImage? {
        guard !isHandedOver, rows > 0 else { return nil }
        // Address space that was never drawn into isn't part of the image.
        let used = Self.pageAligned(rows * bytesPerRow)
        guard let provider = CGDataProvider(dataInfo: nil, data: base, size: rows * bytesPerRow, releaseData: { _, data, size in
            munmap(UnsafeMutableRawPointer(mutating: data), ScrollCanvas.pageAligned(size))
        }) else { return nil }
        isHandedOver = true
        if used < reservedBytes { munmap(base + used, reservedBytes - used) }
        return image(rows: rows, provider: provider)
    }

    private func image(rows count: Int, provider: CGDataProvider) -> CGImage? {
        CGImage(width: width, height: count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider, decode: nil, shouldInterpolate: true,
                intent: .defaultIntent)
    }

    // MARK: - Steps back

    /// Everything drawn from here on can be taken back with `undoStep()`.
    func beginStep() { steps.append(Step(rows: rows)) }

    /// Puts back exactly the rows and pixels there were when the last step began.
    func undoStep() {
        guard !isHandedOver, let step = steps.popLast() else { return }
        for (span, pixels) in step.replaced {
            pixels.withUnsafeBytes { bytes in
                guard let source = bytes.baseAddress else { return }
                (base + span.lowerBound * bytesPerRow).copyMemory(from: source, byteCount: bytes.count)
            }
        }
        rows = step.rows
    }

    /// The oldest step can no longer be taken back.
    func forgetOldestStep() {
        guard !steps.isEmpty else { return }
        steps.removeFirst()
    }

    /// Memory held to take steps back.
    var stepBytes: Int { steps.reduce(0) { $0 + $1.replaced.reduce(0) { $0 + $1.pixels.count } } }

    /// Copies the rows of `span` that were there before the current step, unless it has them already.
    private func keepForUndo(_ span: Range<Int>) {
        guard let step = steps.last else { return }
        var missing = [span.clamped(to: 0..<step.rows)]
        for kept in step.replaced.map(\.rows) {
            missing = missing.flatMap { part -> [Range<Int>] in
                guard part.overlaps(kept) else { return [part] }
                return [part.lowerBound..<max(part.lowerBound, kept.lowerBound), min(part.upperBound, kept.upperBound)..<part.upperBound]
            }
        }
        for part in missing where !part.isEmpty {
            let pixels = Data(bytes: base + part.lowerBound * bytesPerRow, count: part.count * bytesPerRow)
            steps[steps.count - 1].replaced.append((part, pixels))
        }
    }
}
