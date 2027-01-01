import AppKit
import XCTest

/// What the search has read of the screen while the recording goes on: every
/// place that shows something new is found, and nothing is read twice because
/// it moved, blinked or was under the pointer.
final class ReadMapTests: XCTestCase {
    private typealias View = SecretPage.View
    private static let size = CGSize(width: 800, height: 560), window = CGRect(x: 60, y: 30, width: 480, height: 480)
    private static let body = CGRect(x: 60, y: 58, width: 480, height: 452)

    private func planes() throws -> PlaneFixture { try PlaneFixture(Self.size) }

    /// A map and the frame that is up, gone through as the search does it.
    private final class Run {
        let map: ReadMap
        private(set) var plane: LumaPlane, time: Double
        private(set) var reads: [(time: Double, areas: [CGRect])] = [], missed: [CGRect] = [], flashed: [CGRect] = []

        /// - Parameter isRead: Everything on `plane` was read long ago.
        init(_ plane: LumaPlane, at time: Double = 10, scale: CGFloat = 1, isRead: Bool = true) throws {
            map = try XCTUnwrap(ReadMap(width: plane.width, height: plane.height, scale: scale))
            self.plane = plane
            self.time = time
            map.begin(with: plane, at: isRead ? time - 10 : time)
            guard isRead else { return }
            map.markRead([plane.bounds], on: plane, until: time - 5)
            XCTAssertFalse(map.isTimeToRead(until: time + 10))
        }

        /// The next frame comes at `time`. The one before is read if that has to be.
        @discardableResult
        func go(to next: LumaPlane, at time: Double, notKnowing places: [CGRect] = []) -> ReadMap.Step {
            map.findSlowChanges(in: plane, since: self.time, until: time)
            let step = map.compare(plane, with: next), reading = map.reading(until: time, before: step)
            if !reading.areas.isEmpty {
                reads.append((time, reading.areas))
                map.markRead(reading.areas, on: plane, until: time, isHurried: reading.isHurried)
            }
            missed += reading.missed
            flashed += reading.flashed
            map.go(step, from: plane, to: next, at: time, notKnowing: places)
            (plane, self.time) = (next, time)
            return step
        }

        /// Nothing changes until `time`.
        func rest(until time: Double) { go(to: plane, at: time) }

        /// Everything that nobody has read yet.
        var unread: [CGRect] { map.reading(until: time, before: nil).areas }
    }

    /// Cells inside `area` that show something and that no box takes in.
    private func uncovered(_ area: CGRect, by boxes: [CGRect], on plane: LumaPlane) -> Int {
        var count = 0
        for y in stride(from: Int(area.minY), to: Int(area.maxY) - 4, by: 4) {
            for x in stride(from: Int(area.minX), to: Int(area.maxX) - 8, by: 8) {
                let row = (0..<8).map { Int(plane.bytes[y * plane.width + x + $0]) }
                if row.max()! - row.min()! > 60, !boxes.contains(where: { $0.contains(CGPoint(x: x + 4, y: y)) }) { count += 1 }
            }
        }
        return count
    }

    private func sheet(_ context: CGContext, _ texts: [(String, CGPoint)] = []) {
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: Self.size))
        for (text, point) in texts { Sheet.write(text, at: point, in: context) }
    }

    func testAllOfTheFirstFrameIsReadButForWhatIsEmpty() throws {
        let page = SecretPage(), plane = try planes().plane { page.draw(View(window: Self.window), showing: true, in: $0) }
        let run = try Run(plane, at: 5, isRead: false)
        run.rest(until: 5.1)
        XCTAssertTrue(run.reads.isEmpty, "it may be half of what is coming")
        run.rest(until: 5.2)
        let areas = try XCTUnwrap(run.reads.first?.areas), all = areas.reduce(CGRect.null) { $0.union($1) }
        XCTAssertEqual(uncovered(plane.bounds, by: areas, on: plane), 0)
        XCTAssertLessThan(all.maxX, 600, "nothing is on the desktop beside the window: \(areas)")
        run.rest(until: 20)
        XCTAssertEqual(run.reads.count, 1)
        XCTAssertNil(ReadMap(width: 20, height: 400), "too small for text")
    }

    /// The rows that come in are new, however far the page goes in a frame, and
    /// hardly anything besides.
    func testOnlyWhatScrollsInIsNew() throws {
        for similar in [false, true] {
            let page = SecretPage(lines: 200, similar: similar), planes = try planes()
            planes.noise = 4
            for (name, step, count) in [("creeping", 3, 36), ("by lines", 26, 12), ("fast", 131, 8), ("back up", -37, 12), ("nearly a page", 380, 4)] {
                var scroll: CGFloat = step > 0 ? 0 : 600
                func plane() throws -> LumaPlane { try planes.plane { page.draw(View(window: Self.window, scroll: scroll), showing: true, in: $0) } }
                let run = try Run(try plane())
                var came: CGFloat = 0
                for index in 1...count {
                    scroll += CGFloat(step)
                    came = min(Self.body.height, came + CGFloat(abs(step)))
                    // Not so slowly that something is read on the way.
                    let change = run.go(to: try plane(), at: 10 + Double(index) / 90)
                    // Of rows that differ by a letter, too few are left to tell. Then it is
                    // more that is read, never less.
                    let isClear = !similar || step < 200
                    if isClear { XCTAssertEqual(change.shifts.first, .init(x: 0, y: -step), "\(name), \(similar)") }
                    guard run.reads.isEmpty else { break }
                    let fresh = CGRect(x: Self.body.minX, y: step > 0 ? Self.body.maxY - came : Self.body.minY, width: Self.body.width, height: came)
                    let areas = run.unread
                    // Every line that came in, as far as there is anything on it.
                    XCTAssertEqual(uncovered(fresh, by: areas, on: run.plane), 0, "\(name), \(similar), frame \(index): \(areas) for \(fresh)")
                    guard isClear else { continue }
                    let extent = areas.reduce(CGRect.null) { $0.union($1) }
                    XCTAssertLessThan(extent.height, fresh.height + 100, "\(name), \(similar), frame \(index): \(areas) for \(fresh)")
                }
            }
        }
    }

    /// Reading it has failed. It isn't tried again, but the search has to say that it is
    /// there, for as long as any of it is, wherever it goes.
    func testWhatCouldNotBeReadIsKnownUntilItIsGone() throws {
        let page = SecretPage(lines: 200), planes = try planes()
        planes.noise = 3
        func plane(_ scroll: CGFloat) throws -> LumaPlane { try planes.plane { page.draw(View(window: Self.window, scroll: scroll), showing: true, in: $0) } }
        var last = try plane(0)
        let map = try XCTUnwrap(ReadMap(width: last.width, height: last.height))
        map.begin(with: last, at: 10)
        XCTAssertEqual(try XCTUnwrap(map.unreadSince(in: [last.bounds])), 10, accuracy: 0.11)
        // The window's title and its sides were read well.
        let text = CGRect(x: 64, y: 64, width: 448, height: 440)
        map.markRead([CGRect(x: 0, y: 0, width: 800, height: 64), CGRect(x: 0, y: 64, width: 64, height: 496), CGRect(x: 512, y: 64, width: 288, height: 496),
                      CGRect(x: 0, y: 504, width: 800, height: 56)], on: last, until: 10.5)
        map.markRead([text], on: last, until: 10.5, isLegible: false)
        XCTAssertTrue(map.hasIllegible)
        XCTAssertFalse(map.isTimeToRead(until: 20))
        XCTAssertTrue(map.reading(until: 20, before: nil).areas.isEmpty)
        for index in 1...14 {
            let next = try plane(40 * CGFloat(index)), time = 20 + Double(index)
            map.go(map.compare(last, with: next), from: last, to: next, at: time)
            last = next
            // What comes in is read, with the line above it.
            let areas = map.reading(until: time + 0.9, before: nil).areas
            XCTAssertFalse(areas.isEmpty)
            map.markRead(areas, on: last, until: time + 0.9)
            if CGFloat(index) * 40 < text.height - 80 { XCTAssertTrue(map.hasIllegible, "\(index)") }
            if CGFloat(index) * 40 > text.height + 20 { XCTAssertFalse(map.hasIllegible, "\(index)") }
        }
    }

    func testAWindowTakesWhatWasReadAlong() throws {
        let page = SecretPage(), planes = try planes()
        planes.noise = 3
        for (dx, dy) in [(9, 5), (-14, 3), (31, -17)] {
            var view = View(window: CGRect(x: 150, y: 60, width: 480, height: 380))
            let run = try Run(try planes.plane { page.draw(view, showing: true, in: $0) })
            for index in 1...3 {
                view.window.origin.x += CGFloat(dx)
                view.window.origin.y += CGFloat(dy)
                let change = run.go(to: try planes.plane { page.draw(view, showing: true, in: $0) }, at: 10 + Double(index) / 30)
                XCTAssertEqual(change.shifts.first, .init(x: dx, y: dy))
            }
            XCTAssertTrue(run.reads.isEmpty)
            // Its sides cut through cells, and what is in those may be read again.
            let inside = page.place(view).insetBy(dx: -40, dy: -40)
            XCTAssertFalse(run.unread.contains { $0.width > 120 && $0.intersects(inside) }, "\(dx) \(dy): \(run.unread)")
        }
    }

    /// A window with a few words in it, dragged over a page.
    func testAWindowWithLittleInItIsStillAWindow() throws {
        let planes = try planes()
        func plane(_ x: CGFloat) throws -> LumaPlane {
            try planes.plane { context in
                sheet(context, (0..<20).map { ("Line \($0 * 7_919 % 977) of a page that has many of them \($0 * 31)", CGPoint(x: 40, y: 10 + CGFloat($0) * 26)) })
                Sheet.fill(CGRect(x: x, y: 60, width: 260, height: 300), gray: 0.7, in: context)
                for line in 0..<10 { Sheet.write("Note \(line * 53)", at: CGPoint(x: x + 20, y: 70 + CGFloat(line) * 28), in: context) }
            }
        }
        let run = try Run(try plane(60))
        for index in 1...60 {
            let change = run.go(to: try plane(60 + 6 * CGFloat(index)), at: 10 + Double(index) / 30)
            XCTAssertEqual(change.shifts.first, .init(x: 6, y: 0), "frame \(index)")
        }
        XCTAssertTrue((run.missed + run.flashed).isEmpty, "\(run.missed) \(run.flashed)")
    }

    /// A page that comes out of the dark is read again once it is lighter: nobody
    /// can read it before, and it looks the same all the time.
    func testWhatWasReadInTheDarkIsReadAgain() throws {
        let page = SecretPage(), planes = try planes()
        planes.noise = 2
        for frames in [8, 60, 300] {
            func plane(_ light: CGFloat) throws -> LumaPlane {
                try planes.plane { context in
                    page.draw(View(window: Self.window), showing: true, in: context)
                    Sheet.fill(CGRect(origin: .zero, size: Self.size), gray: 0.1, alpha: 1 - light, in: context)
                }
            }
            let run = try Run(try plane(0))
            for index in 1...frames { run.go(to: try plane(CGFloat(index) / CGFloat(frames)), at: 10 + Double(index) / 30) }
            let full = run.time
            run.rest(until: full + 2)
            run.rest(until: full + 4)
            // When it was read last, it was light enough.
            let last = try XCTUnwrap(run.reads.last?.time), light = min(1, (last - 10) * 30 / Double(frames))
            XCTAssertGreaterThan(light, 0.55, "\(frames) frames: \(run.reads.map(\.time))")
            XCTAssertLessThan(run.reads.count, 12, "\(frames) frames: \(run.reads.map(\.time))")
            let areas = run.reads.filter { min(1, ($0.time - 10) * 30 / Double(frames)) > 0.55 }.flatMap(\.areas)
            XCTAssertEqual(uncovered(Self.body, by: areas, on: run.plane), 0, "\(frames) frames")
            XCTAssertTrue(run.unread.isEmpty)
        }
    }

    func testWhatIsTypedIsReadAsAWhole() throws {
        let planes = try planes(), text = "one two three four"
        func plane(_ count: Int) throws -> LumaPlane {
            try planes.plane { sheet($0, [("Card number", CGPoint(x: 100, y: 200)), (String(text.prefix(count)), CGPoint(x: 220, y: 200))]) }
        }
        let run = try Run(try plane(0))
        for count in 1...text.count { run.go(to: try plane(count), at: 10 + Double(count) * 0.2) }
        XCTAssertLessThan(run.reads.count, 5, "not for every letter: \(run.reads)")
        let typed = run.time
        run.rest(until: typed + 0.4)
        run.rest(until: typed + 2)
        let last = try XCTUnwrap(run.reads.last)
        XCTAssertGreaterThan(last.time, typed, "what was typed last")
        XCTAssertEqual(last.areas.count, 1)
        // The whole line, with the word in front of it.
        XCTAssertLessThan(last.areas[0].minX, 100)
        XCTAssertGreaterThan(last.areas[0].maxX, 340)
        XCTAssertLessThan(last.areas[0].height, 110)
        let reads = run.reads.count
        run.rest(until: typed + 20)
        XCTAssertEqual(run.reads.count, reads)

        // It is sent off before anybody has read the last letters.
        let quick = try Run(try plane(0))
        for count in 1...text.count { quick.go(to: try plane(count), at: 10 + Double(count) * 0.2) }
        quick.go(to: try plane(0), at: quick.time + 0.1)
        XCTAssertEqual(quick.reads.last?.time ?? 0, quick.time, "at the last moment")
        XCTAssertTrue(quick.missed.isEmpty)
    }

    /// A caret blinks for as long as nobody types, and a pointer comes and goes.
    func testWhatComesBackHasBeenRead() throws {
        let planes = try planes()
        planes.noise = 5
        func plane(caret: Bool = false, pointer: CGPoint? = nil) throws -> LumaPlane {
            try planes.plane { context in
                sheet(context, [("jane.roe@example.com", CGPoint(x: 100, y: 200)), ("Some other line of the same page", CGPoint(x: 100, y: 230))])
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                if caret { context.fill(CGRect(x: 262, y: 560 - 218, width: 2, height: 18)) }
                if let pointer { context.fillEllipse(in: CGRect(x: pointer.x, y: 560 - pointer.y, width: 14, height: 14)) }
            }
        }
        let caret = try Run(try plane())
        for index in 1...12 { caret.go(to: try plane(caret: index % 2 == 1), at: 10 + Double(index) * 0.5) }
        XCTAssertLessThan(caret.reads.count, 2, "the caret itself, once at most")

        // A pointer that passes leaves nothing to be read, and one that stays is
        // read with the line that it is on.
        let pointer = try Run(try plane())
        for index in 0...30 { pointer.go(to: try plane(pointer: CGPoint(x: 90 + index * 7, y: 216)), at: 10 + Double(index) / 10) }
        pointer.go(to: try plane(), at: 13.1)
        XCTAssertTrue(pointer.reads.isEmpty, "\(pointer.reads)")
        XCTAssertTrue(pointer.unread.isEmpty, "\(pointer.unread)")
        pointer.go(to: try plane(pointer: CGPoint(x: 150, y: 216)), at: 14)
        pointer.go(to: try plane(), at: 15)
        XCTAssertEqual(pointer.reads.count, 1)
        XCTAssertTrue(pointer.unread.isEmpty)
        // Where something private is, what comes back has to be read again.
        let place = CGRect(x: 100, y: 200, width: 150, height: 20)
        pointer.map.forget(place)
        for (index, there) in [true, false].enumerated() {
            pointer.go(to: try plane(pointer: there ? CGPoint(x: 150, y: 216) : nil), at: 20 + Double(index) / 2, notKnowing: [place])
        }
        XCTAssertFalse(pointer.unread.isEmpty)
        pointer.rest(until: 22)
        XCTAssertEqual(pointer.reads.count, 3, "with the pointer on it, and without")
    }

    /// The rows of a list are made of the same words. A new row is new, although
    /// each of its words is somewhere else on the page.
    func testARowOfKnownWordsIsNew() throws {
        let planes = try planes(), names = ["anna", "berta", "clara", "dora", "emma"], domains = ["first.test", "second.test", "third.test", "fourth.test", "fifth.test"]
        func plane(_ rows: [(Int, Int)], moved: CGFloat = 0) throws -> LumaPlane {
            try planes.plane { context in
                sheet(context, (0..<14).map { ("Another line of text \($0 * 7_919 % 977)", CGPoint(x: 480, y: 40 + CGFloat($0) * 26 - moved)) })
                for (row, (name, domain)) in rows.enumerated() {
                    Sheet.write(names[name], at: CGPoint(x: 64, y: 60 + CGFloat(row) * 26 - moved), in: context)
                    Sheet.write("at the host " + domains[domain], at: CGPoint(x: 160, y: 60 + CGFloat(row) * 26 - moved), in: context)
                }
            }
        }
        let rows = (0..<5).map { ($0, $0) }, run = try Run(try plane(rows))
        let change = run.go(to: try plane(rows + [(1, 3), (4, 0)], moved: 26), at: 11)
        XCTAssertEqual(change.shifts.first, .init(x: 0, y: -26))
        for row in 5..<7 {
            let place = CGRect(x: 64, y: 38 + CGFloat(row) * 26, width: 220, height: 10)
            XCTAssertTrue(run.unread.contains { $0.contains(place) }, "row \(row): \(run.unread)")
        }
        XCTAssertFalse(run.unread.contains { $0.minY < 100 }, "\(run.unread)")
        // Whoever knows that something was copied says so.
        let copy = CGRect(x: 64, y: 66, width: 200, height: 14)
        run.rest(until: 13)
        XCTAssertTrue(run.unread.isEmpty)
        run.map.renew(copy, at: 13)
        XCTAssertTrue(run.unread.contains { $0.contains(copy) })
    }

    /// A page that is replaced before anyone has read it is worth a last look.
    func testWhatGoesUnreadIsReadAtTheLastMoment() throws {
        let planes = try planes(), first = SecretPage(), second = SecretPage(lineHeight: 31, fontSize: 18, secretLine: 3, secret: "other")
        let a = try planes.plane { first.draw(View(window: Self.window), showing: true, in: $0) }
        let b = try planes.plane { second.draw(View(window: Self.window), showing: true, in: $0) }
        let run = try Run(a, isRead: false)
        run.go(to: b, at: 10.03)
        XCTAssertEqual(run.reads.count, 1)
        XCTAssertEqual(uncovered(a.bounds, by: run.reads.first?.areas ?? [], on: a), 0)
        // Once it has been read, nothing is lost.
        let read = try Run(a)
        read.go(to: b, at: 10.03)
        XCTAssertTrue(read.reads.isEmpty)
        // A page that fades may be about to go. Once it was read, it can.
        let faded = try planes.plane { context in
            first.draw(View(window: Self.window), showing: true, in: context)
            context.setFillColor(CGColor(gray: 0.5, alpha: 0.4))
            context.fill(CGRect(origin: .zero, size: Self.size))
        }
        let fading = try Run(a, isRead: false)
        fading.go(to: faded, at: 10.03)
        XCTAssertEqual(fading.reads.map(\.time), [10.03])
        fading.go(to: b, at: 10.06)
        XCTAssertEqual(fading.reads.count, 1)
        // Nor one that scrolls on, but for what leaves at the top.
        for distance in [40, 90, 260] {
            let scrolled = try planes.plane { first.draw(View(window: Self.window, scroll: CGFloat(distance)), showing: true, in: $0) }
            let run = try Run(a, isRead: false), step = run.go(to: scrolled, at: 10.03)
            XCTAssertEqual(step.shifts.first, .init(x: 0, y: -distance))
            XCTAssertEqual(run.reads.count, 1, "\(distance)")
        }
        // Pages that flash by can't all be read, and that is said.
        let flashing = try Run(a, isRead: false)
        for index in 1...60 {
            let page = SecretPage(lineHeight: 24 + CGFloat(index % 5) * 2, fontSize: 14 + CGFloat(index % 7), secretLine: index % 9 + 1, secret: "page \(index)")
            flashing.go(to: try planes.plane { page.draw(View(window: Self.window), showing: true, in: $0) }, at: 10 + Double(index) / 30)
        }
        XCTAssertLessThan(flashing.reads.count, 30)
        XCTAssertFalse((flashing.missed + flashing.flashed).isEmpty)
    }

    /// Right after a place was read, nobody looks there for a while. What is complete by
    /// then, and goes again, isn't missed for that.
    func testWhatComesAndGoesRightAfterAReadingIsReadBefore() throws {
        let planes = try planes(), text = "jane.roe@example.net", at = CGPoint(x: 220, y: 200)
        planes.noise = 3
        func plane(_ count: Int, over window: CGFloat? = nil) throws -> LumaPlane {
            try planes.plane { context in
                sheet(context, [("Your address:", CGPoint(x: 100, y: 200)), (String(text.prefix(count)), at)])
                if let window { Sheet.fill(CGRect(x: window, y: 100, width: 300, height: 200), gray: 0.8, in: context) }
            }
        }
        /// All but the last letters were read a moment ago, and the rest came since.
        func typed() throws -> Run {
            let run = try Run(try plane(0))
            run.go(to: try plane(text.count - 3), at: 10)
            run.go(to: try plane(text.count - 3), at: 10.2)
            XCTAssertEqual(run.reads.count, 1)
            run.go(to: try plane(text.count), at: 10.3)
            return run
        }
        func assertRead(_ run: Run, at time: Double, _ name: String, line: UInt = #line) {
            XCTAssertEqual(run.reads.map(\.time), [10.2, time], name, line: line)
            XCTAssertTrue(run.reads.last?.areas.contains { $0.contains(Sheet.rect(text, at: at)) } == true, name, line: line)
        }
        let rested = try typed()
        rested.rest(until: 10.9)
        XCTAssertEqual(rested.reads.count, 1, "there may be more to come")
        rested.rest(until: 11.25)
        assertRead(rested, at: 11.25, "nothing came for a while")
        // The last letter is a thin one.
        let deleted = try typed()
        for index in 1...8 { deleted.go(to: try plane(text.count - index), at: 10.5 + Double(index) / 30) }
        assertRead(deleted, at: 10.5 + 1 / 30.0, "before the first letter goes")
        let covered = try typed()
        for index in 0...20 { covered.go(to: try plane(text.count, over: 420 - 12 * CGFloat(index)), at: 10.5 + Double(index) / 30) }
        XCTAssertEqual(covered.reads.first { $0.time > 10.3 }?.areas.contains { $0.contains(Sheet.rect(text, at: at)) }, true)
        XCTAssertLessThan(covered.reads.first { $0.time > 10.3 }?.time ?? 99, 10.7, "before the window is over most of it")
        // Another page is no letter that somebody types.
        let page = SecretPage(), other = try typed(), next = try planes.plane { page.draw(View(window: Self.window), showing: true, in: $0) }
        other.go(to: next, at: 10.6)
        other.rest(until: 10.8)
        XCTAssertEqual(other.reads.last?.time, 10.8)
        XCTAssertEqual(uncovered(next.bounds, by: other.reads.last?.areas ?? [], on: next), 0)
    }

    func testItWaitsForThingsToSettleButNotForever() throws {
        let page = SecretPage(lines: 200), planes = try planes()
        var scroll: CGFloat = 0
        func plane() throws -> LumaPlane { try planes.plane { page.draw(View(window: Self.window, scroll: scroll), showing: true, in: $0) } }
        let run = try Run(try plane())
        // It scrolls for three seconds and then stands still.
        for index in 1...180 {
            if index <= 90 { scroll += 4 }
            run.go(to: try plane(), at: 10 + Double(index) / 30)
        }
        let whileMoving = run.reads.filter { $0.time < 13 }, after = run.reads.filter { $0.time >= 13 }
        XCTAssertTrue((2...4).contains(whileMoving.count), "\(run.reads)")
        XCTAssertTrue((1...2).contains(after.count), "\(run.reads)")
        XCTAssertLessThan(after.last?.time ?? 99, 14.5)
        XCTAssertTrue(run.missed.isEmpty)
        XCTAssertTrue(run.unread.isEmpty)
    }

    /// A film in the recording can't be read frame by frame. It is looked at
    /// now and then, and the rest is reported.
    func testAPictureThatNeverRestsIsLookedAtNowAndThen() throws {
        let planes = try planes()
        func plane(_ index: Int) throws -> LumaPlane {
            try planes.plane { context in
                sheet(context, [("The page beside it stays", CGPoint(x: 30, y: 40))])
                for row in 0..<10 { Sheet.write(String(UInt64(index * 31 + row) &* 0x9E37_79B9_7F4A_7C15, radix: 36), at: CGPoint(x: 300, y: 100 + CGFloat(row) * 24), in: context) }
            }
        }
        let run = try Run(try plane(0))
        for index in 1...450 { run.go(to: try plane(index), at: 10 + Double(index) / 30) }
        XCTAssertGreaterThan(run.reads.count, 2)
        XCTAssertLessThan(run.reads.count, 40, "of 450 frames: \(run.reads.map(\.time))")
        XCTAssertGreaterThan(run.flashed.count, 300)
        // Once it stops, it is read as soon as it has rested.
        let reads = run.reads.count
        run.rest(until: 25 + 4.1)
        XCTAssertEqual(run.reads.count, reads + 1)
    }

    /// A page that zooms in is another picture in every frame, like a film. The one it ends with
    /// is a page like any other: it was read seconds later, or never when it had gone by then.
    func testAPageThatCameWithAnAnimationIsReadBeforeItGoes() throws {
        // The title bar is the same on every page, and is read with the first one.
        let planes = try planes(), whole = CGRect(x: 60, y: 30, width: 480, height: 190), pages = 3
        let text = whole.divided(atDistance: SecretPage.titleBar, from: .minYEdge).remainder
        func zooming(_ index: Int) throws -> LumaPlane {
            try planes.plane { context in
                sheet(context)
                // Every place that the page needs shows something else in every frame.
                for row in 0..<11 {
                    let words = (0..<5).map { String(UInt64(index * 131 + row * 7 + $0 + 1) &* 0x9E37_79B9_7F4A_7C15, radix: 36) }
                    Sheet.write(words.joined(separator: " "), at: CGPoint(x: 58, y: 40 + CGFloat(row) * 17 + CGFloat(index * 5 % 9)), in: context)
                }
            }
        }
        func page(_ index: Int) throws -> LumaPlane {
            let page = SecretPage(lineHeight: 24 + CGFloat(index), fontSize: 14 + CGFloat(index % 3), secretLine: 3, secret: "page \(index)")
            return try planes.plane { page.draw(View(window: whole), showing: true, in: $0) }
        }
        let run = try Run(try page(0))
        var now = 10.0
        for index in 1...pages {
            for step in 1...15 { now += 1 / 60.0; run.go(to: try zooming(index * 100 + step), at: now) }
            now += 1 / 60.0
            let page = try page(index), since = now
            run.go(to: page, at: since)
            // A caret blinks, so there are other frames as well.
            for blink in 1...3 {
                now = since + Double(blink) * 0.25
                run.go(to: try planes.plane { context in
                    SecretPage(lineHeight: 24 + CGFloat(index), fontSize: 14 + CGFloat(index % 3), secretLine: 3, secret: "page \(index)").draw(View(window: whole), showing: true, in: context)
                    if blink % 2 == 1 { Sheet.fill(CGRect(x: 700, y: 300, width: 2, height: 18), gray: 0, in: context) }
                }, at: now)
            }
            if index == pages {
                XCTAssertEqual(uncovered(text, by: run.reads.filter { $0.time > since }.flatMap(\.areas) + run.map.reading(until: now + 0.05, before: nil).areas, on: page), 0, "the last one")
                continue
            }
            now += 0.1
            run.go(to: try zooming(index * 100 + 99), at: now)
            XCTAssertEqual(uncovered(text, by: run.reads.filter { $0.time > since }.flatMap(\.areas), on: page), 0, "page \(index)")
        }
        XCTAssertLessThan(run.reads.count, 30, "of \(pages * 19) frames")
    }

    /// One number dissolves into another one, digit over digit, a little more in every frame.
    func testATextThatDissolvesIntoAnotherOneIsNew() throws {
        let planes = try planes(), at = CGPoint(x: 220, y: 200)
        func number(_ digits: String, in context: CGContext) {
            Sheet.write("Your code:", at: CGPoint(x: 100, y: 200), in: context)
            for (index, digit) in digits.enumerated() { Sheet.write(String(digit), at: CGPoint(x: at.x + CGFloat(index) * 10, y: at.y), in: context) }
        }
        for steps in [14, 40, 90] {
            func plane(_ step: Int) throws -> LumaPlane {
                try planes.plane { context in
                    sheet(context)
                    number("86398530296", in: context)
                    Sheet.fill(CGRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height), gray: 1, alpha: CGFloat(step) / CGFloat(steps), in: context)
                    context.saveGState()
                    context.setAlpha(CGFloat(step) / CGFloat(steps))
                    context.beginTransparencyLayer(auxiliaryInfo: nil)
                    number("98630683859", in: context)
                    context.endTransparencyLayer()
                    context.restoreGState()
                }
            }
            let run = try Run(try plane(0))
            for step in 1...steps { run.go(to: try plane(step), at: 10 + Double(step) / 60) }
            for tenth in 1...20 { run.rest(until: 10 + Double(steps) / 60 + Double(tenth) / 10) }
            XCTAssertTrue(run.reads.contains { read in read.time > 10 + Double(steps) / 80 && read.areas.contains { $0.contains(CGRect(x: at.x, y: at.y + 3, width: 110, height: 12)) } },
                          "\(steps) steps: \(run.reads)")
        }
    }

    func testRowsAreFoundAgainHoweverFarTheyMoved() throws {
        for similar in [false, true] {
            let page = SecretPage(lines: 200, similar: similar), planes = try planes()
            for move in [1, 3, 26, 97, 260, 333, -5, -52, -200] {
                let a = try planes.plane { page.draw(View(window: Self.window, scroll: 700), showing: true, in: $0) }
                let b = try planes.plane { page.draw(View(window: Self.window, scroll: 700 + CGFloat(move)), showing: true, in: $0) }
                XCTAssertTrue(ReadMap.verticalMoves(from: a, to: b, in: Self.body).contains(-move), "\(similar) \(move): \(ReadMap.verticalMoves(from: a, to: b, in: Self.body))")
            }
        }
    }
}
