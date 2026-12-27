import XCTest

/// What was read stays known for as long as it belongs to something that is there.
final class ScreenTextTests: XCTestCase {
    private typealias Text = (text: String, at: CGPoint)

    /// A screen, of which only what a test names is read.
    private final class Screen {
        static let size = CGSize(width: 640, height: 400)
        private let planes: PlaneFixture, detector = SensitiveTextDetector(kinds: SensitiveTextDetector.defaultKinds)
        let known: ScreenText
        private var lines: [Text], plane: LumaPlane, time = 0.0

        init(_ lines: [Text], mostGone: Int = 100) throws {
            planes = try PlaneFixture(Screen.size)
            planes.noise = 3
            known = ScreenText(mostGone: mostGone)
            self.lines = lines
            plane = try Self.plane(planes, lines, nil)
        }

        private static func plane(_ planes: PlaneFixture, _ lines: [Text], _ over: ((CGContext) -> Void)?) throws -> LumaPlane {
            try planes.plane { context in
                Sheet.fill(CGRect(origin: .zero, size: Screen.size), gray: 1, in: context)
                for line in lines { Sheet.write(line.text, at: line.at, in: context) }
                over?(context)
            }
        }

        /// The next frame, a tenth of a second later.
        /// - Returns: What has to be read again when it shows there.
        @discardableResult
        func show(_ lines: [Text], movedBy y: Int = 0, over: ((CGContext) -> Void)? = nil) throws -> [CGRect] {
            let next = try Self.plane(planes, lines, over)
            defer { (self.lines, plane, time) = (lines, next, time + 0.1) }
            return known.go(from: plane, at: time, to: next, shifts: y == 0 ? [] : [.init(x: 0, y: y)])
        }

        /// Reads some of the lines in a picture that ends where they end, or in `area`.
        func read(_ texts: String..., in area: CGRect? = nil, isSecondLook: Bool = false) {
            let wanted = lines.filter { texts.contains($0.text) }, rects = wanted.map { Sheet.rect($0.text, at: $0.at) }
            let picture = area ?? rects.reduce(CGRect.null) { $0.union($1) }
            known.add(zip(wanted, rects).compactMap { line, rect in
                let part = rect.intersection(picture), count = Int(CGFloat(line.text.count) * part.width / rect.width)
                guard !part.isNull, count > 0 else { return nil }
                let text = String(line.text.prefix(count)), whole = Sheet.width(text)
                func box(_ rect: CGRect) -> CGRect {
                    CGRect(x: (rect.minX - picture.minX) / picture.width, y: 1 - (rect.maxY - picture.minY) / picture.height,
                           width: rect.width / picture.width, height: rect.height / picture.height)
                }
                return ScreenText.Line(OCRTextObservation(text: text, boundingBox: box(part)) { range in
                    let left = Sheet.width(String(text[..<range.lowerBound])) / whole, right = Sheet.width(String(text[..<range.upperBound])) / whole
                    return box(CGRect(x: part.minX + part.width * left, y: part.minY, width: part.width * (right - left), height: part.height))
                }, in: picture)
            }, isSecondLook: isSecondLook)
        }

        /// What is private now, and what was before, each with whether its box is on it.
        func secrets(_ places: [Text] = [], line: UInt = #line) -> (now: [String], before: [(text: String, time: Double)]) {
            let found = known.secrets(by: detector)
            func name(_ text: FoundText, _ lines: [Text]) -> String {
                lines.first { Sheet.rect($0.text, at: $0.at).insetBy(dx: -2, dy: -2).contains(text.box) && FoundText.compared($0.text).contains(text.text) }?.text ?? "\(text)"
            }
            return (found.now.map { name($0, lines) }, found.before.map { (name($0.text, places), $0.time) })
        }
    }

    private static func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    private static let label: Text = ("Password", at(60, 100)), value: Text = ("swordfish", at(420, 100))
    private static let other: Text = ("Nothing to see in this line", at(60, 160))

    func testAValueIsKnownByItsLabelThatWasReadBefore() throws {
        let screen = try Screen([Self.label, Self.other])
        screen.read("Password", "Nothing to see in this line")
        XCTAssertEqual(screen.secrets().now, [])
        try screen.show([Self.label, Self.value, Self.other])
        XCTAssertFalse(screen.known.hasNews)
        screen.read("swordfish")
        XCTAssertTrue(screen.known.hasNews)
        XCTAssertEqual(screen.secrets().now, ["swordfish"])
        XCTAssertFalse(screen.known.hasNews)
    }

    /// A table with a password in every row, and its head.
    private static func table(_ scroll: CGFloat, rows: Int = 24) -> [Text] {
        let words = ["swordfish", "hunter2", "sunflower", "lighthouse", "marmalade", "driftwood", "buttercup", "windmill"]
        let head: [Text] = [("User", at(60, 20 - scroll)), ("Password", at(200, 20 - scroll)), ("Role", at(420, 20 - scroll))]
        return head + (0..<rows).flatMap { row -> [Text] in
            let y = 46 + 26 * CGFloat(row) - scroll
            return [("jane\(row)", at(60, y)), (words[row % 8] + String(UnicodeScalar(UInt8(97 + row / 8))), at(200, y)), ("viewer", at(420, y))]
        }
    }

    private static func row(_ text: Text) -> [String] { [text.text] }

    /// The rows further down come into sight when the head is gone.
    func testTheHeadOfATableIsKnownAboveIt() throws {
        let screen = try Screen(Self.table(0))
        for line in Self.table(0) where line.at.y < 370 { screen.read(line.text) }
        XCTAssertEqual(screen.secrets().now.count, 13)
        for step in 1...8 {
            try screen.show(Self.table(CGFloat(step) * 26), movedBy: -26)
            // Only the row that has come.
            let new = Self.table(CGFloat(step) * 26).filter { (345...370).contains($0.at.y) }
            XCTAssertEqual(new.count, 3)
            for line in new { screen.read(line.text) }
            XCTAssertTrue(screen.secrets().now.contains(new[1].text), "\(step)")
        }
    }

    /// Someone looks at the end of a table first, and scrolls up.
    func testWhatWasThereBeforeItsLabelIsFoundWhereItWas() throws {
        let start = Self.table(260), screen = try Screen(start)
        for line in start where (0..<370).contains(line.at.y) { screen.read(line.text) }
        XCTAssertEqual(screen.secrets().now, [], "nothing says what they are")
        var found: [(text: String, time: Double)] = []
        for step in 1...10 {
            let lines = Self.table(260 - CGFloat(step) * 26)
            try screen.show(lines, movedBy: 26)
            for line in lines.filter({ (0..<22).contains($0.at.y) }) { screen.read(line.text) }
            let secrets = screen.secrets((0..<step).flatMap { Self.table(260 - CGFloat($0) * 26) })
            if step < 10 { XCTAssertEqual(secrets.now + secrets.before.map(\.text), []) } else { found = secrets.before }
            if step == 10 { XCTAssertEqual(secrets.now.count, 14) }
        }
        // Nine rows have left at the bottom, each in another frame.
        XCTAssertEqual(found.count, 9, "\(found)")
        XCTAssertEqual(Set(found.map { ($0.time * 10).rounded() }).count, 9)
        XCTAssertTrue(found.allSatisfy { !$0.text.contains("FoundText") }, "\(found)")
        XCTAssertEqual(screen.secrets().before.count, 0, "only once")
    }

    /// A tab with a form, another one that somebody scrolls in, and the form again.
    func testAnotherPageComesAndGoes() throws {
        let form: [Text] = [Self.label, Self.other, ("Name", Self.at(60, 60)), ("Jane", Self.at(420, 60))]
        func article(_ scroll: CGFloat) -> [Text] { (0..<30).map { ("Line \($0 * 7_919 % 977) of an article about nothing", Self.at(50, 12 + 27 * CGFloat($0) - scroll)) } }
        let screen = try Screen(form)
        for line in form { screen.read(line.text) }
        _ = screen.secrets()
        XCTAssertEqual(try screen.show(article(0)), [], "each of them is known in its place")
        for line in article(0) { screen.read(line.text) }
        for step in 1...5 { try screen.show(article(CGFloat(step) * 30), movedBy: -30) }
        XCTAssertEqual(screen.secrets().now, [])
        try screen.show(form + [Self.value])
        XCTAssertTrue(screen.known.hasNews)
        screen.read("swordfish")
        XCTAssertEqual(screen.secrets().now, ["swordfish"])
    }

    /// A pointer or a menu lies on it. It is known again when that has gone, and what was
    /// read of it meanwhile doesn't count.
    func testWhatLiesOnALabelGoesAgain() throws {
        let screen = try Screen([Self.label, Self.other])
        screen.read("Password", "Nothing to see in this line")
        try screen.show([Self.label, Self.other]) { Sheet.fill(CGRect(x: 85, y: 96, width: 14, height: 20), gray: 0, in: $0) }
        XCTAssertFalse(screen.known.lines.contains { $0.observation.text == "Password" })
        screen.read("Password", in: CGRect(x: 40, y: 90, width: 45, height: 40))
        XCTAssertEqual(screen.known.lines.map(\.observation.text).filter { $0.hasPrefix("Pas") }.count, 1)
        try screen.show([Self.label, Self.value, Self.other])
        XCTAssertTrue(screen.known.lines.contains { $0.observation.text == "Password" })
        screen.read("swordfish")
        XCTAssertEqual(screen.secrets().now, ["swordfish"])
    }

    /// Something else is written in the place of a value that was none.
    func testANewValueInTheSamePlace() throws {
        let none: Text = ("None", Self.value.at)
        let screen = try Screen([Self.label, none, Self.other])
        screen.read("Password", "None", "Nothing to see in this line")
        XCTAssertEqual(screen.secrets().now, [])
        try screen.show([Self.label, Self.value, Self.other])
        screen.read("swordfish")
        XCTAssertEqual(screen.secrets().now, ["swordfish"])
        XCTAssertFalse(screen.known.lines.contains { $0.observation.text == "None" })
    }

    func testTheReadingWithMoreOfALineCounts() throws {
        let whole = Self.other.text, screen = try Screen([Self.other]), rect = Sheet.rect(whole, at: Self.other.at)
        func texts() -> [String] { screen.known.lines.map(\.observation.text) }
        screen.read(whole, in: rect.insetBy(dx: 40, dy: -10).offsetBy(dx: -40, dy: 0))
        XCTAssertEqual(texts().count, 1)
        XCTAssertNotEqual(texts(), [whole])
        // The picture ends in the middle of it. Then all of it is read, and then a part again.
        screen.read(whole, isSecondLook: true)
        XCTAssertNotEqual(texts(), [whole], "smaller pieces are read better")
        screen.read(whole)
        XCTAssertEqual(texts(), [whole])
        screen.read(whole, in: rect.insetBy(dx: 40, dy: -10).offsetBy(dx: -40, dy: 0))
        XCTAssertEqual(texts(), [whole])
    }

    /// Whatever it gives up has to be read again when it comes back.
    func testItSaysWhatItDoesNotKnowAnyMore() throws {
        let lines: [Text] = (0..<12).map { ("Line \($0 * 7_919 % 977) of an article", Self.at(60, 20 + 30 * CGFloat($0))) }
        func covered(_ places: [CGRect], _ line: Text) -> Bool { places.contains { $0.insetBy(dx: -2, dy: -2).contains(Sheet.rect(line.text, at: line.at).insetBy(dx: 2, dy: 2)) } }
        let screen = try Screen(lines, mostGone: 5)
        for line in lines { screen.read(line.text) }
        let scrolled = try screen.show(lines.map { ($0.0, Self.at(60, $0.1.y - 40)) }, movedBy: -40)
        XCTAssertTrue(lines.allSatisfy { covered(scrolled, $0) }, "nothing is where it was")
        let blank = try screen.show([])
        XCTAssertEqual(lines.map { ($0.0, Self.at(60, $0.1.y - 40)) }.filter { covered(blank, $0) }.count, 7, "five are still known")
    }
}
