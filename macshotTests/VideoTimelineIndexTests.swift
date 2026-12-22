import XCTest

final class VideoTimelineIndexTests: XCTestCase {

    func testItFindsWhatLookingAtEverythingFinds() {
        var generator = SystemRandomNumberGenerator()
        for count in [0, 1, 2, 7, 40, 200] {
            let spans = (0..<count).map { _ -> (start: Double, end: Double) in
                // Whole numbers, so that edges meet.
                let start = Double(Int.random(in: 0...100, using: &generator))
                return (start, start + Double(Int.random(in: 0...(Bool.random(using: &generator) ? 60 : 4), using: &generator)))
            }
            let index = VideoTimelineIndex(spans)
            for from in -2...165 {
                for length in [0, 1, 9] {
                    let range = Double(from)...Double(from + length)
                    XCTAssertEqual(index.touching(range),
                                   spans.indices.filter { spans[$0].start <= range.upperBound && spans[$0].end >= range.lowerBound }, "\(range)")
                }
            }
        }
    }

    func testAMoveOverAnHourOfItemsDoesNotWalkThem() {
        // One that lies over everything doesn't make every place a long search.
        let spans = [(start: 0.0, end: 20_000.0)] + (0..<20_000).map { (start: Double($0), end: Double($0) + 0.8) }
        let index = VideoTimelineIndex(spans)
        let started = ProcessInfo.processInfo.systemUptime
        for move in 0..<2000 { XCTAssertEqual(index.touching(Double(move * 10) + 0.5...Double(move * 10) + 0.6).count, 2) }
        // Looking at each of them would be forty million looks.
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 1)
    }
}
