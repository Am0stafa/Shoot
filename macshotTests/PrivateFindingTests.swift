import XCTest

/// What a search hands on: where to look at a text, and covers that every step of Undo
/// can hold.
final class PrivateFindingTests: XCTestCase {

    private func cover(_ span: ClosedRange<Double>, keys: Int, at x: CGFloat = 0.1) throws -> CoverFollowing.Outcome {
        let length = span.upperBound - span.lowerBound
        return .init(path: try XCTUnwrap(VideoCensorPath(keys: (0..<keys).map { key in
            .init(time: span.lowerBound + length * Double(key) / Double(keys), rect: CGRect(x: x, y: 0.05 + 0.9 * CGFloat(key) / CGFloat(keys), width: 0.2, height: 0.03))
        }, followed: span)), span: span)
    }

    func testItCanBeReadWhereItWasRead() throws {
        let covers = [try cover(1...3, keys: 2), try cover(5...6, keys: 2), try cover(8...9, keys: 2)]
        let finding = PrivateFinding(kind: .email, covers: covers, readAt: [0.5, 1.4, 1.7, 8.9], picture: nil)
        XCTAssertEqual(covers.map(finding.moment), [1.4, 5.5, 8.9], "in the middle when it was only seen, but not read")
    }

    /// A page with a hundred addresses scrolls for a minute.
    func testAThousandPlacesAreAsGoodAsAHundredThousand() throws {
        let few = [PrivateFinding(kind: .email, covers: [try cover(0...60, keys: 1_800)], readAt: [1], picture: nil)]
        XCTAssertEqual(PrivateFinding.limited(few)[0].covers, few[0].covers, "nothing is taken from what fits")

        let many = try (0..<100).map { PrivateFinding(kind: .email, covers: [try cover(0...60, keys: 1_800, at: CGFloat($0) / 200)], readAt: [1], picture: nil) }
        let limited = PrivateFinding.limited(many)
        XCTAssertEqual(limited.map(\.id), many.map(\.id))
        XCTAssertLessThanOrEqual(limited.flatMap(\.covers).reduce(0) { $0 + $1.path.keys.count }, 12_500)
        for (before, after) in zip(many, limited) {
            XCTAssertEqual(after.covers.map(\.span), before.covers.map(\.span))
            XCTAssertTrue(after.covers[0].path.isOver(before.covers[0].path, in: 0...60), "it covers everything that it did")
        }
    }
}
