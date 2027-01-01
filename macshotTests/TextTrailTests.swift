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

    /// Something lies on it for a while, and it is the same text afterwards. It is
    /// waited for as long as its page is there without it, but not forever, and not
    /// when another page is there.
    func testAPauseDoesNotEndIt() throws {
        let planes = try PlaneFixture(Self.size), open = try form(20, isFull: true, with: planes)
        // Its page is still there around the menu.
        let menu = try form(20, isFull: true, with: planes) { context in
            context.setFillColor(CGColor(gray: 0.9, alpha: 1))
            context.fill(CGRect(x: 190, y: 480 - 260, width: 220, height: 90))
        }
        let other = try planes.plane { context in
            context.setFillColor(CGColor(gray: 0.95, alpha: 1))
            context.fill(CGRect(origin: .zero, size: Self.size))
            for line in 0..<12 { Sheet.write("Another page, line \(line * 6_101 % 877)", at: CGPoint(x: 90, y: 20 + CGFloat(line) * 31), in: context) }
        }
        for (over, pause, goesOn) in [(menu, 0.6, true), (menu, 5, true), (menu, 21, false), (other, 0.2, false)] {
            let trail = try XCTUnwrap(TextTrail(place(20).insetBy(dx: -9, dy: -4), in: open, at: 0, isBackwards: false))
            XCTAssertTrue(try trail.look(at: open, at: 1))
            var isFollowed = true
            for time in stride(from: 2.0, to: 2 + pause, by: 0.1) where isFollowed { isFollowed = try trail.look(at: over, at: time) }
            if isFollowed { isFollowed = try trail.look(at: open, at: 2 + pause) }
            XCTAssertEqual(isFollowed, goesOn, "\(pause)")
            guard goesOn else { continue }
            XCTAssertEqual(trail.isInSight, true, "\(pause)")
            try trail.finish(at: 2.5 + pause)
            // What lay on it for long isn't covered because of it.
            let sight = trail.sight, sighting = try XCTUnwrap(Sighting(sight.places, from: 0, to: sight.end, seen: 0...trail.inSight))
            let parts = sighting.split(after: 1)
            XCTAssertEqual(parts.count, pause > 1 ? 2 : 1, "\(pause)")
            XCTAssertEqual(parts.first?.span.lowerBound, 0)
            XCTAssertEqual(parts.last?.span.upperBound, 2.5 + pause)
            guard pause > 1 else { continue }
            XCTAssertEqual(parts[0].span.upperBound, 2.3, accuracy: 0.001, "a little longer than it was in sight")
            XCTAssertEqual(parts[1].span.lowerBound, 1.7 + pause, accuracy: 0.001)
        }
    }

    /// A window fades in over a list and grows. Some of the list was read with the text in the
    /// window, so its box is too wide: in the first half there is nothing but what hardly shines
    /// through. That half is no rest of the text.
    func testAnEmptyPlaceIsNoRestOfAText() throws {
        let list = SecretPage(width: 1200, lines: 40, secretLine: 39, similar: true), view = SecretPage.View(window: CGRect(x: 40, y: 20, width: 1200, height: 760))
        let size = CGSize(width: 1280, height: 800), planes = try PlaneFixture(size), text = "4111 1111 1111 1111"
        func plane(_ open: Double) throws -> LumaPlane {
            try planes.plane { context in
                list.draw(view, showing: true, in: context)
                guard open > 0 else { return }
                let scale = 0.7 + 0.3 * open
                context.translateBy(x: 640, y: 400)
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -640, y: -400)
                context.setAlpha(open)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                Sheet.fill(CGRect(x: 60, y: 180, width: 1100, height: 440), gray: 1, in: context)
                Sheet.write(text, at: CGPoint(x: 340, y: 330), size: 21, in: context)
                context.endTransparencyLayer()
            }
        }
        let place = Sheet.rect(text, at: CGPoint(x: 340, y: 330), size: 21).insetBy(dx: -10, dy: -7)
        let box = CGRect(x: 120, y: place.minY, width: place.maxX - 120, height: place.height)
        let trail = try XCTUnwrap(TextTrail(box, in: plane(0.96), at: 4, isBackwards: true))
        var time = 4.0
        for open in [0.96, 0.9, 0.74, 0.58, 0.42, 0.26, 0.12] + [Double](repeating: 0, count: 30) {
            time -= 1 / 30
            guard try trail.look(at: plane(open), at: time) else { break }
        }
        XCTAssertFalse(trail.isInSight)
        XCTAssertGreaterThan(trail.inSight, 4 - 8.0 / 30, "it came with its window")
    }
}
