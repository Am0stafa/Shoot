import AppKit
import XCTest

/// A text that was read is covered from its first letter to its last one,
/// however it comes and goes.
final class TextTrailTests: XCTestCase {
    private static let size = CGSize(width: 800, height: 480)
    private static let text = "jane.roe@example.com", at = CGPoint(x: 220, y: 200)

    /// Where the first `count` letters are.
    private func place(_ count: Int) -> CGRect {
        CGRect(x: Self.at.x, y: Self.at.y, width: Sheet.width(String(Self.text.prefix(count))), height: 18)
    }

    /// A form with a field in it, in which `count` letters are written.
    /// - Parameter isFull: With text all around the field.
    private func form(_ count: Int, isFull: Bool, with planes: PlaneFixture, over: (CGContext) -> Void = { _ in }) throws -> LumaPlane {
        try planes.plane { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: Self.size))
            if isFull {
                for line in 0..<18 where line != 8 {
                    Sheet.write("Line \(line * 7_919 % 977) of a page that has many of them \(line * 31)", at: CGPoint(x: 40, y: 8 + CGFloat(line) * 24), in: context)
                }
                Sheet.write("Your address:", at: CGPoint(x: 40, y: Self.at.y), in: context)
            }
            Sheet.write(String(Self.text.prefix(count)), at: Self.at, in: context)
            over(context)
        }
    }

    private func assertCovered(_ trail: TextTrail, _ frames: [(time: Double, count: Int)], name: String, line: UInt = #line) {
        let sight = trail.sight
        for (index, frame) in frames.enumerated() where frame.count > 0 {
            let until = index + 1 < frames.count ? frames[index + 1].time : frame.time + 1 / 30, middle = (frame.time + until) / 2
            let covers = (sight.places + sight.traces).filter { $0.start <= middle && $0.end >= middle }
            let cover = covers.reduce(CGRect.null) { $0.union($1.rect) }
            let pixels = CGRect(x: cover.minX * Self.size.width, y: cover.minY * Self.size.height, width: cover.width * Self.size.width, height: cover.height * Self.size.height)
            // Before the first of them the cover stays where it is.
            XCTAssertTrue(covers.isEmpty || pixels.contains(place(frame.count).insetBy(dx: 1, dy: 1)), "\(name), \(frame.count) letters at \(frame.time): \(pixels)", line: line)
        }
    }

    func testATextIsCoveredFromItsFirstLetterToItsLastOne() throws {
        let planes = try PlaneFixture(Self.size)
        planes.noise = 3
        for isFull in [true, false] {
            for (name, frames) in [("fast", 2), ("slow", 6)] {
                // An empty field, the letters, and a second in which nothing happens.
                let counts = [Int](repeating: 0, count: 20) + (1...Self.text.count).flatMap { [Int](repeating: $0, count: frames) } + [Int](repeating: Self.text.count, count: 30)
                let film = try counts.map { try form($0, isFull: isFull, with: planes) }
                let box = place(Self.text.count).insetBy(dx: -9, dy: -4), count = film.count
                func time(_ frame: Int) -> Double { Double(frame) / 30 }

                let typed = try XCTUnwrap(TextTrail(box, in: film[count - 1], at: time(count - 1), isBackwards: true))
                for frame in (0..<count - 1).reversed() where try !typed.look(at: film[frame], at: time(frame)) { break }
                try typed.finish(at: 0)
                XCTAssertLessThanOrEqual(typed.sight.end, time(20), "\(name), \(isFull): from the first letter on")
                XCTAssertGreaterThan(typed.sight.end, time(20) - 0.6, "\(name), \(isFull)")
                assertCovered(typed, counts.enumerated().map { (time($0.offset), $0.element) }, name: "typed \(name), \(isFull)")

                // Deleted the same way.
                let gone = Array(film.reversed()), left = Array(counts.reversed())
                let deleted = try XCTUnwrap(TextTrail(box, in: gone[0], at: 0, isBackwards: false))
                for frame in 1..<count where try !deleted.look(at: gone[frame], at: time(frame)) { break }
                try deleted.finish(at: time(count))
                XCTAssertGreaterThanOrEqual(deleted.sight.end, time(count - 20), "\(name), \(isFull): to the last letter")
                XCTAssertLessThan(deleted.sight.end, time(count - 20) + 0.6, "\(name), \(isFull)")
                assertCovered(deleted, left.enumerated().map { (time($0.offset), $0.element) }, name: "deleted \(name), \(isFull)")
            }
        }
    }

    /// Something opens over it for a moment. It is the same text afterwards,
    /// but not after a long time.
    func testAPauseDoesNotEndIt() throws {
        let planes = try PlaneFixture(Self.size), open = try form(20, isFull: true, with: planes)
        // Its page is still there around the menu.
        let menu = try form(20, isFull: true, with: planes) { context in
            context.setFillColor(CGColor(gray: 0.9, alpha: 1))
            context.fill(CGRect(x: 190, y: 480 - 260, width: 220, height: 90))
        }
        for (pause, goesOn) in [(0.6, true), (1.4, false)] {
            let trail = try XCTUnwrap(TextTrail(place(20).insetBy(dx: -9, dy: -4), in: open, at: 0, isBackwards: false))
            XCTAssertTrue(try trail.look(at: open, at: 1))
            var isFollowed = true
            for time in stride(from: 2.0, to: 2 + pause, by: 0.1) where isFollowed { isFollowed = try trail.look(at: menu, at: time) }
            if isFollowed { isFollowed = try trail.look(at: open, at: 2 + pause) }
            XCTAssertEqual(isFollowed, goesOn, "\(pause)")
        }
    }
}
