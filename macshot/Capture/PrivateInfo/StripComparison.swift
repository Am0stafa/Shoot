import Accelerate
import CoreGraphics

/// Tells whether anything of a piece of the screen still looks out from under
/// what lies on it: the tops of its letters above the edge of a window, or the
/// first letters beside one.
///
/// What is cut off is cut off along a straight line. So the piece is taken
/// apart into thin strips, some lying and some upright. One that is there as it
/// was is enough, with everything above and below it when it is upright: a
/// single letter can be found nearly anywhere.
nonisolated final class StripComparison {
    private struct Strip { let x: Int, y: Int, width: Int, height: Int, values: Int, strength: Float }

    /// Of strips one row less high, one in a hundred can be found in any other text.
    private static let lying = (width: 48, height: 3), upright = (width: 12, height: 12)
    /// Strips that are this much alike show the same.
    private static let alike: Float = 0.94
    /// How strong it is, compared with what it was. What fades in over it takes a
    /// while to hide it.
    private static let least: Float = 0.12, most: Float = 1.2

    /// Any of these is enough, but all of its strips have to be there.
    private var groups: [[Strip]] = []
    private var values: [Float] = []
    private let buffer = UnsafeMutablePointer<Float>.allocate(capacity: 160)

    init(_ piece: CGRect, in plane: LumaPlane) {
        buffer.initialize(repeating: 0, count: 160)
        let rect = piece.integral.intersection(plane.bounds)
        guard !rect.isNull else { return }
        let left = Int(rect.minX), top = Int(rect.minY), width = Int(rect.width), height = Int(rect.height)
        let offset = (x: left - Int(piece.minX.rounded(.down)), y: top - Int(piece.minY.rounded(.down)))
        func strip(_ x: Int, _ y: Int, _ size: (width: Int, height: Int)) -> Strip? {
            guard let strength = load(plane, left + x, top + y, size.width, size.height), hasLetters(size.width, size.height) else { return nil }
            values.append(contentsOf: UnsafeBufferPointer(start: buffer, count: size.width * size.height))
            return Strip(x: offset.x + x, y: offset.y + y, width: size.width, height: size.height, values: values.count - size.width * size.height, strength: strength)
        }
        let lying = (width: min(Self.lying.width, width), height: Self.lying.height), upright = (width: Self.upright.width, height: min(Self.upright.height, height))
        if lying.width >= 24, height >= lying.height {
            for y in 0...height - lying.height {
                for x in stride(from: 0, through: width - lying.width, by: lying.width / 2) { if let strip = strip(x, y, lying) { groups.append([strip]) } }
            }
        }
        if width >= upright.width, upright.height >= 6 {
            for x in stride(from: 0, through: width - upright.width, by: 4) {
                let group = stride(from: 0, through: height - upright.height, by: 4).compactMap { strip(x, $0, upright) }
                if !group.isEmpty { groups.append(group) }
            }
        }
    }

    deinit { buffer.deallocate() }

    /// - Parameters:
    ///   - x: Where the piece's top-left corner would be now.
    ///   - level: How strong it has been since, compared with the frame it was taken from.
    func isAnyThere(at x: Int, _ y: Int, in plane: LumaPlane, level: Float = 1) -> Bool {
        values.withUnsafeBufferPointer { values in
            groups.contains { group in
                group.allSatisfy { strip in
                    let left = x + strip.x, top = y + strip.y
                    guard left >= 0, top >= 0, left + strip.width <= plane.width, top + strip.height <= plane.height,
                          let strength = load(plane, left, top, strip.width, strip.height),
                          strength >= Self.least * strip.strength, strength <= Self.most * level * strip.strength else { return false }
                    var dot: Float = 0
                    vDSP_dotpr(buffer, 1, values.baseAddress! + strip.values, 1, &dot, vDSP_Length(strip.width * strip.height))
                    return dot > Self.alike
                }
            }
        }
    }

    /// Puts a part of a frame into the buffer, with a mean of 0 and a length of 1.
    /// - Returns: How long it was; nil when it is empty but for noise.
    private func load(_ plane: LumaPlane, _ x: Int, _ y: Int, _ width: Int, _ height: Int) -> Float? {
        for row in 0..<height { vDSP_vfltu8(plane.bytes + (y + row) * plane.width + x, 1, buffer + row * width, 1, vDSP_Length(width)) }
        let count = vDSP_Length(width * height)
        var mean: Float = 0, squares: Float = 0
        vDSP_meanv(buffer, 1, &mean, count)
        mean = -mean
        vDSP_vsadd(buffer, 1, &mean, buffer, 1, count)
        vDSP_svesq(buffer, 1, &squares, count)
        guard squares > LookComparison.noise * Float(count) else { return nil }
        let length = squares.squareRoot()
        var scale = 1 / length
        vDSP_vsmul(buffer, 1, &scale, buffer, 1, count)
        return length
    }

    /// Whether there is more in the buffer than a line or an edge, which looks the
    /// same wherever it is.
    private func hasLetters(_ width: Int, _ height: Int) -> Bool {
        func explained(_ lines: Int, _ length: Int, _ step: Int, _ stride: Int) -> Float {
            var sum: Float = 0
            for line in 0..<lines {
                var part: Float = 0
                vDSP_sve(buffer + line * step, stride, &part, vDSP_Length(length))
                sum += part * part / Float(length)
            }
            return sum
        }
        // Lying strips are so thin that their columns always explain most of them.
        return explained(height, width, width, 1) < 0.6 && (height < 4 || explained(width, height, 1, width) < 0.9)
    }
}
