import XCTest

/// Volumes as straight lines on the output clock.
final class VolumeCurveTests: XCTestCase {
    /// What a list of ramps plays at `time`; between two ramps, the later one.
    private func value(of ramps: [VolumeCurve.Ramp], at time: Double) -> Double? {
        ramps.last { $0.start <= time }.map { ramp in
            time >= ramp.end || ramp.end == ramp.start ? ramp.to
                : ramp.from + (ramp.to - ramp.from) * (time - ramp.start) / (ramp.end - ramp.start)
        }
    }

    func testAJumpBelongsToTheMomentItHappens() {
        let curve = VolumeCurve([(1, 0.2), (2, 0.2), (2, 0.8), (3, 1)])
        XCTAssertEqual(curve.value(after: 0), 0.2, "held before the first point")
        XCTAssertEqual(curve.value(before: 2), 0.2)
        XCTAssertEqual(curve.value(after: 2), 0.8)
        XCTAssertEqual(curve.value(after: 2.5), 0.9, accuracy: 1e-12)
        XCTAssertEqual(curve.value(after: 9), 1, "held after the last point")
    }

    func testFadesOfAShortSoundAreShortenedToIt() {
        let ramps = VolumeCurve.product(of: VolumeCurve.fades(in: 5, out: 0, over: 10...12), over: 10...12)
        XCTAssertEqual(ramps, [.init(start: 10, end: 12, from: 0, to: 1)])
        XCTAssertTrue(VolumeCurve.fades(in: 1, out: 1, over: 3...3).isEmpty)
    }

    /// Random curves: the ramps cover the range without gaps or overlaps and
    /// stay as close to the exact product as promised.
    func testRampsFollowTheProductWithoutGaps() {
        var random = SeededGenerator(seed: 7)
        for _ in 0..<200 {
            let curves = (0..<Int.random(in: 1...4, using: &random)).map { _ -> VolumeCurve in
                var time = Double.random(in: -2...2, using: &random)
                return VolumeCurve((0..<Int.random(in: 1...6, using: &random)).map { _ in
                    // Now and then two points at one time: a jump.
                    if Bool.random(using: &random) { time += Double.random(in: 0...3, using: &random) }
                    return (time, Double.random(in: 0...2, using: &random))
                })
            }
            let ramps = VolumeCurve.product(of: curves, over: 0...8)
            XCTAssertEqual(ramps.first?.start, 0)
            XCTAssertEqual(ramps.last?.end, 8)
            for (a, b) in zip(ramps, ramps.dropFirst()) { XCTAssertEqual(a.end, b.start) }
            for step in 0..<400 {
                let time = Double(step) * 0.02 + 0.000_1
                let exact = curves.reduce(1) { $0 * $1.value(after: time) }
                // 0.002 is what `product` promises; the rest is the jump at `time`.
                XCTAssertEqual(value(of: ramps, at: time) ?? -1, exact, accuracy: 0.002001, "at \(time)")
            }
        }
    }

    func testAConstantVolumeIsOneRampHoweverManyPointsItPasses() {
        let ducked = VolumeCurve((0..<50).map { (Double($0), 1.0) })
        XCTAssertEqual(VolumeCurve.product(of: [.constant(0.5), ducked], over: 0...100),
                       [.init(start: 0, end: 100, from: 0.5, to: 0.5)])
    }
}

