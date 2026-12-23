import Accelerate
import CoreGraphics

/// Tells whether two pieces of the screen show the same.
///
/// The same thing never has quite the same pixels twice in a compressed movie,
/// and a line that is selected or fades in is still the same line. So it is
/// their shapes that are compared, whatever their brightness and contrast.
nonisolated final class LookComparison {
    typealias Shift = ScreenFollower.Shift

    /// From here on two pieces have the same shape. A letter that is another one
    /// is below it, the noise of a movie hardly ever.
    static let alike: Float = 0.95
    /// How far two pieces can be apart and still be the same, as a variance:
    /// less than anyone can see. What has less than this in it is empty.
    static let noise: Float = 12
    /// Pieces are compared in parts of at most this size, so that one letter in
    /// a line is noticed.
    static let partWidth = 32, partHeight = 8

    private let one: UnsafeMutablePointer<Float>, two: UnsafeMutablePointer<Float>

    init() {
        one = .allocate(capacity: Self.partWidth * Self.partHeight)
        two = .allocate(capacity: Self.partWidth * Self.partHeight)
        one.initialize(repeating: 0, count: Self.partWidth * Self.partHeight)
        two.initialize(repeating: 0, count: Self.partWidth * Self.partHeight)
    }

    deinit {
        one.deallocate()
        two.deallocate()
    }

    func isEmpty(_ plane: LumaPlane, _ x: Int, _ y: Int, width: Int = partWidth, height: Int = partHeight) -> Bool {
        strength(plane, x, y, width: width, height: height) < Self.noise
    }

    /// How much contrast there is in a part, as a variance.
    func strength(_ plane: LumaPlane, _ x: Int, _ y: Int, width: Int = partWidth, height: Int = partHeight) -> Float {
        let count = vDSP_Length(width * height)
        load(plane.bytes + y * plane.width + x, plane.width, width, height, into: one)
        var mean: Float = 0, squares: Float = 0
        vDSP_meanv(one, 1, &mean, count)
        vDSP_measqv(one, 1, &squares, count)
        return max(0, squares - mean * mean)
    }

    /// 1 for the same shape and 0 for shapes that have nothing in common; nil
    /// when there is nothing to tell them apart by.
    func likeness(_ a: UnsafePointer<UInt8>, _ aStride: Int, _ b: UnsafePointer<UInt8>, _ bStride: Int, width: Int, height: Int) -> Float? {
        let count = vDSP_Length(width * height)
        load(a, aStride, width, height, into: one)
        load(b, bStride, width, height, into: two)
        var meanA: Float = 0, meanB: Float = 0, squaresA: Float = 0, squaresB: Float = 0, dot: Float = 0
        vDSP_meanv(one, 1, &meanA, count)
        vDSP_meanv(two, 1, &meanB, count)
        vDSP_measqv(one, 1, &squaresA, count)
        vDSP_measqv(two, 1, &squaresB, count)
        vDSP_dotpr(one, 1, two, 1, &dot, count)
        let spreadA = squaresA - meanA * meanA, spreadB = squaresB - meanB * meanB, together = dot / Float(count) - meanA * meanB
        // In a single row of pixels the noise is less even.
        if spreadA + spreadB - 2 * together <= Self.noise * (height == 1 ? 2 : 1) { return nil }
        return spreadA > 0 && spreadB > 0 ? min(1, abs(together) / (spreadA * spreadB).squareRoot()) : 0
    }

    /// Whether one part shows the same as another one.
    func isSame(_ a: UnsafePointer<UInt8>, _ aStride: Int, _ b: UnsafePointer<UInt8>, _ bStride: Int, width: Int = partWidth, height: Int = partHeight) -> Bool {
        (likeness(a, aStride, b, bStride, width: width, height: height) ?? 1) >= Self.alike
    }

    /// Whether all of `area` in one frame is in the other one, that far away.
    func isSame(_ a: LumaPlane, _ area: CGRect, _ b: LumaPlane, movedBy shift: Shift = .zero) -> Bool {
        let from = area.integral
        guard from.width >= 1, from.height >= 1, a.bounds.contains(from), b.bounds.contains(from.offsetBy(dx: CGFloat(shift.x), dy: CGFloat(shift.y))) else { return false }
        let left = Int(from.minX), top = Int(from.minY), right = Int(from.maxX), bottom = Int(from.maxY)
        let width = min(Self.partWidth, right - left), height = min(Self.partHeight, bottom - top)
        for y in stride(from: top, to: bottom, by: height) {
            for x in stride(from: left, to: right, by: width) {
                // The last ones reach back over their neighbours.
                let partX = min(x, right - width), partY = min(y, bottom - height)
                guard isSame(a.bytes + partY * a.width + partX, a.width,
                             b.bytes + (partY + shift.y) * b.width + partX + shift.x, b.width, width: width, height: height) else { return false }
            }
        }
        return true
    }

    private func load(_ bytes: UnsafePointer<UInt8>, _ stride: Int, _ width: Int, _ height: Int, into buffer: UnsafeMutablePointer<Float>) {
        for row in 0..<height { vDSP_vfltu8(bytes + row * stride, 1, buffer + row * width, 1, vDSP_Length(width)) }
    }
}
