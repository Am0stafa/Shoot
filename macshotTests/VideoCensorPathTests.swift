import XCTest

/// Where a cover is while it follows what it hides, and what a correction by
/// the user does to the rest of its path.
@MainActor
final class VideoCensorPathTests: XCTestCase {
    private typealias Path = VideoCensorPath
    private typealias Key = VideoCensorPath.Key

    private func box(_ y: CGFloat, x: CGFloat = 0.2, width: CGFloat = 0.3, height: CGFloat = 0.05) -> CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    private func assertSame(_ a: CGRect, _ b: CGRect, _ message: String = "", line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.maxX, b.maxX), (a.maxY, b.maxY)] {
            XCTAssertEqual(x, y, accuracy: 1e-9, "\(message) \(a) \(b)", line: line)
        }
    }

    /// A page that scrolls up by 0.01 every 30th of a second, from 1 s to 2 s.
    private func scrolling(lost: [ClosedRange<Double>] = []) throws -> Path {
        try XCTUnwrap(Path(keys: (0..<30).map { Key(time: 1 + Double($0) / 30, rect: box(0.8 - CGFloat($0) * 0.01)) }, lost: lost, followed: 1...2))
    }

    // MARK: Where it is

    /// Every place it was in is covered in the frame of that place, and in the
    /// frames next to it: a frame's time can be a rounding error off.
    func testTheCoverIsWhereItsFrameIsWhateverTheRounding() throws {
        let path = try scrolling()
        for index in 0..<30 {
            for error in [0, 1e-9, -1e-9, 0.001, -0.001] {
                let covered = path.rect(at: 1 + Double(index) / 30 + error)
                XCTAssertTrue(covered.contains(box(0.8 - CGFloat(index) * 0.01)), "frame \(index), off by \(error)")
                XCTAssertLessThan(covered.height, 0.05 + 0.031, "not much longer than two frames move it")
            }
        }
        assertSame(path.rect(at: 0), box(0.8), "before it starts")
        XCTAssertEqual(path.rect(at: 100).minY, 0.8 - 0.29, accuracy: 1e-9, "after it ends")
        XCTAssertEqual(path.rect(at: .nan), path.bounds, "in doubt everywhere")
        XCTAssertEqual(path.spot(at: 1.5 + 0.001).minY, 0.8 - 0.15, accuracy: 1e-9)
    }

    /// Seconds without a new frame: what was on screen stays there.
    func testAPlaceHoldsUntilTheNext() throws {
        let path = try XCTUnwrap(Path(keys: [Key(time: 1, rect: box(0.2)), Key(time: 5, rect: box(0.7))]))
        assertSame(path.rect(at: 4.9), box(0.2))
        assertSame(path.rect(at: 4.99), box(0.2).union(box(0.7)))
        assertSame(path.rect(at: 5.1), box(0.7))
    }

    func testPlacesAreKeptInsideThePictureAndNeverEmpty() throws {
        let path = try XCTUnwrap(Path(keys: [
            Key(time: 0, rect: box(-0.03)), Key(time: 1, rect: box(-0.2)), Key(time: 2, rect: box(1.4, x: 0.9)),
            Key(time: .nan, rect: box(0.5)), Key(time: 3, rect: CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)),
        ]))
        XCTAssertEqual(path.keys.count, 3)
        XCTAssertEqual(path.keys[0].rect.minY, 0)
        XCTAssertEqual(path.keys[0].rect.height, 0.02, accuracy: 1e-9, "the part still in sight")
        for key in path.keys {
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1.000_001, height: 1.000_001).contains(key.rect), "\(key.rect)")
            XCTAssertGreaterThan(key.rect.width * key.rect.height, 0)
        }
        XCTAssertNil(Path(keys: []))
        XCTAssertNil(Path(keys: [Key(time: .infinity, rect: box(0.1))]))
    }

    func testFewerKeysCoverAtLeastTheSame() throws {
        let path = try scrolling()
        for count in [20, 7, 2, 0] {
            let small = path.coarsened(to: count)
            XCTAssertLessThanOrEqual(small.keys.count, max(2, count))
            for index in 0..<60 {
                let time = 1 + Double(index) / 60
                XCTAssertTrue(small.rect(at: time).insetBy(dx: -1e-9, dy: -1e-9).contains(path.rect(at: time)), "\(count) keys at \(time)")
            }
        }
        let long = try XCTUnwrap(Path(keys: (0..<9000).map { Key(time: Double($0) / 30, rect: box(CGFloat($0 % 90) / 100)) }))
        XCTAssertLessThanOrEqual(long.keys.count, Path.maxKeys)
    }

    /// Whether something is hidden can't depend on how a file rounds it, and one frame
    /// that shows it is enough.
    func testWhetherOneCoversAllOfAnother() throws {
        let path = try scrolling(), saved = try XCTUnwrap(Path(keys: path.keys.map { key in
            Key(time: (key.time * 10_000).rounded() / 10_000, rect: CGRect(x: key.rect.minX + 1e-6, y: key.rect.minY - 1e-6, width: key.rect.width, height: key.rect.height))
        }, followed: 1...2))
        XCTAssertTrue(path.isOver(path, in: 1...2))
        XCTAssertTrue(saved.isOver(path, in: 1...2))
        XCTAssertTrue(path.isOver(saved, in: 1...2))
        let large = path.coarsened(to: 5)
        XCTAssertTrue(large.isOver(path, in: 1...2))
        XCTAssertFalse(path.isOver(large, in: 1...2))
        // It goes ahead by a frame, or skips one.
        let early = try XCTUnwrap(Path(keys: path.keys.map { Key(time: $0.time - 1.0 / 30, rect: $0.rect) }))
        XCTAssertFalse(early.isOver(path, in: 1...2))
        XCTAssertTrue(early.isOver(path, in: 1.97...2), "it has arrived")
        var keys = path.keys
        keys.remove(at: 12)
        let skipping = try XCTUnwrap(Path(keys: keys))
        XCTAssertFalse(skipping.isOver(path, in: 1...2))
        XCTAssertTrue(skipping.isOver(path, in: 1.44...2))
        XCTAssertFalse(skipping.isOver(path, in: 1.41...1.41), "a single moment")
        XCTAssertTrue(skipping.isOver(path, in: 1.45...1.45))
    }

    // MARK: Correcting it

    /// The cover followed the row next to the right one. Since when is
    /// anybody's guess, so until the correction both are covered.
    func testDraggingTheBoxMovesTheRestAndKeepsWhatWasCoveredBefore() throws {
        var path = try scrolling()
        let before = path
        path.move(to: path.spot(at: 1.5).offsetBy(dx: 0, dy: 0.1), at: 1.5)
        for index in 0..<30 {
            let time = 1 + Double(index) / 30, right = before.spot(at: time).offsetBy(dx: 0, dy: 0.1)
            XCTAssertTrue(path.rect(at: time).insetBy(dx: -1e-9, dy: -1e-9).contains(right), "\(time)")
            if time < 1.46 { XCTAssertTrue(path.rect(at: time).contains(before.spot(at: time)), "\(time): what was covered stays covered") }
            if time > 1.6 { XCTAssertFalse(path.rect(at: time).intersects(before.spot(at: time)), "\(time): the wrong row is free again") }
        }
        XCTAssertEqual(Set(path.keys.filter(\.isUser).map(\.rect.minY)).count, 1)
    }

    /// The frame the user corrects shows the cover where it was put. Another
    /// one in the old place would look as if the correction hadn't worked.
    func testTheCorrectedFrameShowsTheCorrectionAlone() throws {
        var path = try XCTUnwrap(Path(keys: [Key(time: 1, rect: box(0.5))], followed: 1...3))
        path.move(to: box(0.3), at: 2)
        assertSame(path.rect(at: 2), box(0.3))
        assertSame(path.rect(at: 2.5), box(0.3))
        // In every frame before it, in both.
        for time in [1, 1.5, 2 - 1 / 30.0, 2 - 1 / 60.0, 2 - 1 / 120.0] { assertSame(path.rect(at: time), box(0.3).union(box(0.5)), "\(time)") }
        // Another try in the same frame replaces the first.
        path.move(to: box(0.7), at: 2)
        assertSame(path.rect(at: 2), box(0.7))
        XCTAssertEqual(Set(path.keys.filter(\.isUser).map(\.rect.minY)).count, 1)
    }

    /// Where the edge of the picture has cut a cover off, what it hides went on
    /// outside. Dragging the rest of the path inwards must not open a gap there.
    func testASideAtTheEdgeOfThePictureStaysThere() throws {
        var path = try XCTUnwrap(VideoCensorPath(keys: [
            .init(time: 0, rect: CGRect(x: 0.3, y: 0.5, width: 0.2, height: 0.1)),
            .init(time: 1, rect: CGRect(x: 0.3, y: 0, width: 0.2, height: 0.04)),
            .init(time: 2, rect: CGRect(x: 0.8, y: 0.9, width: 0.2, height: 0.1)),
        ]))
        path.move(to: CGRect(x: 0.27, y: 0.53, width: 0.2, height: 0.1), at: 0)
        assertSame(path.spot(at: 1), CGRect(x: 0.27, y: 0, width: 0.2, height: 0.07))
        assertSame(path.spot(at: 2), CGRect(x: 0.77, y: 0.93, width: 0.23, height: 0.07))
        // Out over the edge it goes along.
        path.move(to: CGRect(x: 0.33, y: 0.47, width: 0.2, height: 0.1), at: 0)
        assertSame(path.spot(at: 1), CGRect(x: 0.33, y: 0, width: 0.2, height: 0.01))
    }

    func testANewSizeCountsForAllOfThePath() throws {
        var path = try scrolling()
        let old = path.spot(at: 1.5)
        path.move(to: CGRect(x: old.minX - 0.1, y: old.minY, width: old.width + 0.15, height: old.height), at: 1.5)
        for index in 0..<30 {
            let time = 1 + Double(index) / 30, spot = path.spot(at: time + 0.001)
            XCTAssertEqual(spot.minX, 0.1, accuracy: 1e-9)
            XCTAssertEqual(spot.maxX, 0.55, accuracy: 1e-9)
            XCTAssertEqual(spot.minY, 0.8 - CGFloat(index) * 0.01, accuracy: 1e-9)
        }
    }

    /// A drag calls it for every step of the mouse. Each counts from the path
    /// the drag found, so nothing adds up.
    func testGoingBackInOneDragUndoesIt() throws {
        let segment = VideoCensorSegment(startTime: 1, endTime: 2)
        let start = try scrolling()
        segment.path = start
        let old = start.spot(at: 1.5)
        for offset in [0.05, 0.4, 0.9, -0.9, 0] {
            segment.move(to: old.offsetBy(dx: 0, dy: offset), at: 1.5, from: start)
        }
        for index in 0..<30 {
            let time = 1 + Double(index) / 30 + 0.001
            XCTAssertEqual(segment.spot(at: time).minY, start.spot(at: time).minY, accuracy: 1e-9)
            XCTAssertEqual(segment.spot(at: time).height, start.spot(at: time).height, accuracy: 1e-9)
        }
    }

    /// What the user has set once stays, whatever is corrected elsewhere.
    func testACorrectionReachesToTheNextPlaceTheUserHasSet() throws {
        var path = try scrolling()
        let original = path
        path.move(to: path.spot(at: 1.2).offsetBy(dx: 0.1, dy: 0), at: 1.2)
        let first = path
        path.move(to: path.spot(at: 1.8).offsetBy(dx: 0.1, dy: 0), at: 1.8)
        XCTAssertEqual(path.spot(at: 1.2), first.spot(at: 1.2))
        XCTAssertEqual(path.spot(at: 1.1), first.spot(at: 1.1))
        XCTAssertEqual(path.spot(at: 1.8).minX, 0.4, accuracy: 1e-9)
        XCTAssertEqual(path.spot(at: 1.95).minX, 0.4, accuracy: 1e-9)
        // Between the two it can be either.
        for time in stride(from: 1.25, to: 1.79, by: 0.05) {
            let y = original.spot(at: time).minY
            XCTAssertTrue(path.rect(at: time).insetBy(dx: -1e-9, dy: -1e-9).contains(CGRect(x: 0.3, y: y, width: 0.4, height: 0.05)), "\(time)")
        }
    }

    /// Following lost it from 1.4 s to 1.7 s. A correction in there says
    /// nothing about where it was seen for sure, and the other way around.
    func testACorrectionStopsWhereFollowingLostItsTarget() throws {
        var keys = (0..<13).map { Key(time: 1 + Double($0) / 30, rect: box(0.8 - CGFloat($0) * 0.01)) }
        keys += (21..<30).map { Key(time: 1 + Double($0) / 30, rect: box(0.8 - CGFloat($0) * 0.01)) }
        let path = try XCTUnwrap(Path(keys: keys, lost: [1.4...1.7], followed: 1...2))
        let held = path.spot(at: 1.5)
        XCTAssertEqual(held.minY, 0.68, accuracy: 1e-9)

        var inside = path
        inside.move(to: held.offsetBy(dx: 0, dy: -0.05), at: 1.55)
        for time in [1.0, 1.2, 1.35, 1.72, 1.9] { XCTAssertEqual(inside.spot(at: time), path.spot(at: time), "\(time)") }
        XCTAssertTrue(inside.rect(at: 1.45).contains(held.union(held.offsetBy(dx: 0, dy: -0.05)).insetBy(dx: 1e-9, dy: 1e-9)), "in both until then")
        XCTAssertEqual(inside.spot(at: 1.6).minY, 0.63, accuracy: 1e-9)

        // Followed up to 1.4 s, 0.1 too far left: where it waited then was, too.
        var outside = path
        outside.move(to: path.spot(at: 1.2).offsetBy(dx: 0.1, dy: 0), at: 1.2)
        XCTAssertEqual(outside.spot(at: 1.39).minX, 0.3, accuracy: 1e-9)
        XCTAssertEqual(outside.spot(at: 1.6).minX, 0.3, accuracy: 1e-9)
        XCTAssertEqual(outside.spot(at: 1.8).minX, 0.2, accuracy: 1e-9)
    }

    func testFollowingAgainReplacesOnlyItsPart() throws {
        var path = try scrolling(lost: [1.4...1.8])
        let old = path
        let again = try XCTUnwrap(Path(keys: [Key(time: 1.5, rect: box(0.1), isUser: true), Key(time: 1.6, rect: box(0.2))], lost: [1.65...1.7]))
        path.replace(1.5...1.7, with: again)
        for time in [1.0, 1.3, 1.49, 1.71, 1.9] { XCTAssertEqual(path.spot(at: time), old.spot(at: time), "\(time)") }
        assertSame(path.spot(at: 1.5), box(0.1))
        assertSame(path.spot(at: 1.65), box(0.2))
        XCTAssertEqual(path.lost, [1.4...1.5, 1.65...1.8])
    }

    // MARK: Where nobody has looked

    func testAnItemMadeLongerThanItWasFollowedSaysSo() throws {
        var path = try scrolling(lost: [1.4...1.5])
        XCTAssertEqual(path.unsure(in: 1...2), [1.4...1.5])
        XCTAssertEqual(path.unsure(in: 0.5...2.6), [0.5...1, 1.4...1.5, 2...2.6])
        XCTAssertEqual(path.unsure(in: 1.45...1.9), [1.45...1.5])
        path.confirm(0.5...2.6)
        XCTAssertEqual(path.unsure(in: 0.5...2.6), [])
        XCTAssertEqual(path.unsure(in: 0...3), [0...0.5, 2.6...3])
    }

    // MARK: In a project

    func testAPathSurvivesTheProjectFileAndCoversNoLess() throws {
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        let censor = VideoCensorSegment(startTime: 1, endTime: 2, style: .solid)
        let keys = (0..<40).map { Key(time: 1 + Double($0) / 40, rect: CGRect(x: 0.1 + 1 / 3.0, y: CGFloat($0) * 0.007, width: 0.2 / 3, height: 0.031), isUser: $0 == 7) }
        censor.path = Path(keys: keys, lost: [1.2...1.3], followed: 1...2)
        censor.group = UUID()
        censor.finding = "email"
        project.censors = [censor]
        let copy = try XCTUnwrap(project.copy()?.censors.first), path = try XCTUnwrap(copy.path)
        XCTAssertEqual(copy.group, censor.group)
        XCTAssertEqual(copy.finding, "email")
        XCTAssertEqual(path.keys.map(\.isUser), keys.map(\.isUser))
        XCTAssertEqual(path.lost, [1.2...1.3])
        XCTAssertEqual(path.followed, 1...2)
        for (stored, key) in zip(path.keys, keys) {
            XCTAssertEqual(stored.time, key.time, accuracy: 0.000_06)
            XCTAssertTrue(stored.rect.insetBy(dx: -1e-12, dy: -1e-12).contains(key.rect), "\(stored.rect) \(key.rect)")
            XCTAssertLessThan(stored.rect.width - key.rect.width, 0.000_003)
        }
        // Saving again and again changes nothing any more.
        XCTAssertEqual(try XCTUnwrap(project.copy()?.copy()).encoded(), try XCTUnwrap(project.copy()).encoded())
    }

    /// A cover without a path is everywhere it ever was: too much, never the
    /// wrong place. That holds for a build that knows no paths, too.
    func testABrokenPathCoversEverythingItEverCovered() throws {
        let censor = VideoCensorSegment(startTime: 1, endTime: 2, style: .solid)
        let path = try scrolling()
        censor.path = path
        XCTAssertTrue(censor.rect.insetBy(dx: -1e-9, dy: -1e-9).contains(path.bounds))
        let data = try JSONEncoder().encode(censor)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for broken in [["times": [1, 2, 3], "top": [1, 2]], ["times": []], ["times": "soon"], [:],
                       ["times": [1], "left": [5], "right": [4], "top": [1], "bottom": [2]],
                       ["times": [1], "left": [Int.min], "right": [4], "top": [1], "bottom": [2]]] as [[String: Any]] {
            json["path"] = broken
            let read = try JSONDecoder().decode(VideoCensorSegment.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertNil(read.path, "\(broken)")
            XCTAssertEqual(read.place(at: 1.5), censor.rect)
            XCTAssertEqual(read.startTime, 1)
        }
    }

    /// Nothing about an ordinary cover changes: not its file, not its place,
    /// not a fraction of a pixel.
    func testAnOrdinaryCoverIsAsItWas() throws {
        let censor = VideoCensorSegment(startTime: 1, endTime: 2, rect: CGRect(x: 0.101, y: 0.203, width: 0.307, height: 0.111), style: .pixelate)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(censor)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["id", "startTime", "endTime", "rect", "style", "fadeIn", "fadeOut"])
        let snapshot = VideoCensorSnapshot(censor)
        XCTAssertFalse(snapshot.isExact)
        let pixels = snapshot.pixels(at: 1.5, in: CGSize(width: 1919, height: 1081))
        XCTAssertEqual(pixels.minX, 0.101 * 1919); XCTAssertEqual(pixels.width, 0.307 * 1919)
        XCTAssertEqual(pixels.minY, (1 - censor.rect.maxY) * 1081); XCTAssertEqual(pixels.height, 0.111 * 1081)
        censor.move(to: CGRect(x: 0.5, y: 0.5, width: 0.001, height: 0.1), at: 1)
        XCTAssertEqual(censor.rect, VideoCensorSegment.clampedRect(CGRect(x: 0.5, y: 0.5, width: 0.001, height: 0.1)))
    }

    func testWhatWasFoundIsCoveredInWholePairsOfPixels() throws {
        let censor = VideoCensorSegment(startTime: 0, endTime: 2, style: .solid), size = CGSize(width: 640, height: 401)
        for (rect, expected) in [(CGRect(x: 101, y: 51, width: 60, height: 20), CGRect(x: 100, y: 50, width: 62, height: 22)),
                                 (CGRect(x: 100, y: 50, width: 60, height: 20), CGRect(x: 100, y: 50, width: 60, height: 20)),
                                 (CGRect(x: 100.4, y: 50.4, width: 1, height: 1), CGRect(x: 100, y: 50, width: 2, height: 2)),
                                 (CGRect(x: 630, y: 390, width: 10, height: 11), CGRect(x: 630, y: 390, width: 10, height: 11))] {
            censor.path = Path(keys: [Key(time: 0, rect: CGRect(x: rect.minX / 640, y: rect.minY / 401, width: rect.width / 640, height: rect.height / 401))])
            let project = VideoProject(sourceDuration: 10, look: VideoLook())
            project.censors = [censor]
            let pixels = VideoCensorSnapshot(try XCTUnwrap(project.copy()?.censors.first)).pixels(at: 1, in: size)
            XCTAssertEqual(pixels.minX, expected.minX, accuracy: 1e-6); XCTAssertEqual(pixels.width, expected.width, accuracy: 1e-6)
            XCTAssertEqual(401 - pixels.maxY, expected.minY, accuracy: 1e-6); XCTAssertEqual(pixels.height, expected.height, accuracy: 1e-6)
        }
    }

    /// A blur spreads what lies next to it. What a search has found is black
    /// before anything is blurred.
    func testWhatWasFoundIsPaintedOverBeforeABlurReadsAroundItself() throws {
        let blur = VideoCensorSegment(startTime: 0, endTime: 5, style: .blur), later = VideoCensorSegment(startTime: 1, endTime: 5, style: .solid)
        let found = VideoCensorSegment(startTime: 3, endTime: 4, style: .solid)
        found.finding = "email"
        XCTAssertEqual(VideoCensorSnapshot.ordered([later, found, blur].map(VideoCensorSnapshot.init)).map(\.id), [found.id, blur.id, later.id])
        XCTAssertEqual(VideoCensorSnapshot.ordered([later, blur].map(VideoCensorSnapshot.init)).map(\.id), [blur.id, later.id], "as before")
    }
}
