import XCTest

/// What fits into a narrow item on the timeline, and where markers' flags go.
final class VideoTimelineLabelTests: XCTestCase {
    private typealias Label = VideoTimelineLabel

    // MARK: Items

    /// A zoom: its symbol is 13 pt wide, "1.8×" 24 and "  Auto" 30.
    private func zoom(_ width: CGFloat) -> Label { Label.fit(in: width, symbol: 13, title: 24, subtitle: 30) }

    func testAZoomSaysLessTheNarrowerItIs() {
        XCTAssertEqual(zoom(84), Label(showsSymbol: true, title: 24, showsSubtitle: true))
        XCTAssertEqual(zoom(83), Label(showsSymbol: true, title: 24), "the small words go first, never cut off")
        XCTAssertEqual(zoom(54), Label(showsSymbol: true, title: 24))
        XCTAssertEqual(zoom(53), Label(title: 24), "its level says more than the symbol")
        XCTAssertEqual(zoom(37), Label(title: 24))
        XCTAssertEqual(zoom(36), Label(showsSymbol: true), "never \"1…\"")
        XCTAssertEqual(zoom(19), Label(showsSymbol: true))
        XCTAssertEqual(zoom(18), Label())
        XCTAssertEqual(zoom(6), Label())
    }

    func testALongTitleIsCutOffAsLongAsItSaysSomething() {
        func text(_ width: CGFloat) -> Label { Label.fit(in: width, symbol: 13, title: 300) }
        XCTAssertEqual(text(200), Label(showsSymbol: true, title: 170))
        XCTAssertEqual(text(64), Label(showsSymbol: true, title: 34))
        XCTAssertEqual(text(63), Label(title: 50))
        XCTAssertEqual(text(47), Label(title: 34))
        XCTAssertEqual(text(46), Label(showsSymbol: true))
    }

    func testAnItemWithoutASymbolShowsItsWordsOrNothing() {
        XCTAssertEqual(Label.fit(in: 60, symbol: nil, title: 300), Label(title: 47))
        XCTAssertEqual(Label.fit(in: 40, symbol: nil, title: 300), Label())
        XCTAssertEqual(Label.fit(in: 30, symbol: nil, title: 15), Label(title: 15), "a short word that fits is shown")
        XCTAssertEqual(Label.fit(in: 60, symbol: nil, title: 15, subtitle: 30), Label(title: 15, showsSubtitle: true))
    }

    func testAnItemWithoutATitleShowsItsSymbol() {
        XCTAssertEqual(Label.fit(in: 200, symbol: 13, title: 0), Label(showsSymbol: true))
    }

    // MARK: Markers

    private typealias Flag = VideoMarkerFlags.Flag

    private func flags(_ markers: [(CGFloat, CGFloat)], end: CGFloat = 1000) -> [Flag] {
        VideoMarkerFlags.layout(markers.map { (x: $0.0, name: $0.1) }, end: end)
    }

    func testAFlagIsAsLongAsItsName() {
        XCTAssertEqual(flags([(100, 60), (300, 500), (600, 0)]),
                       [Flag(x: 99, width: 60, showsName: true), Flag(x: 299, width: 120, showsName: true), Flag(x: 599, width: 9, showsName: false)])
    }

    func testNoFlagCoversTheNextOne() {
        XCTAssertEqual(flags([(100, 60), (150, 60)]), [Flag(x: 99, width: 48, showsName: true), Flag(x: 149, width: 60, showsName: true)])
        XCTAssertEqual(flags([(100, 60), (130, 60)]).first, Flag(x: 99, width: 9, showsName: false), "28 pt of a name say nothing")
        XCTAssertEqual(flags([(100, 25), (130, 60)]).first, Flag(x: 99, width: 25, showsName: true), "but all of a short one does")
        XCTAssertEqual(flags([(100, 60), (107, 60)]).first, Flag(x: 99, width: 5, showsName: false))
        XCTAssertEqual(flags([(100, 60), (100, 60)]).first, Flag(x: 99, width: 4, showsName: false), "two at one moment")
    }

    func testTheLastFlagTurnsRoundAtTheEndOfTheTimeline() {
        XCTAssertEqual(flags([(960, 60)]), [Flag(x: 901, width: 60, showsName: true)])
        XCTAssertEqual(flags([(939, 60)]), [Flag(x: 938, width: 60, showsName: true)], "it just fits")
        XCTAssertEqual(flags([(890, 40), (960, 60)]).last, Flag(x: 959, width: 41, showsName: true), "another flag stands there")
        XCTAssertEqual(flags([(890, 40), (980, 60)]).last, Flag(x: 979, width: 9, showsName: false))
        XCTAssertEqual(flags([(890, 9), (980, 60)]).last, Flag(x: 921, width: 60, showsName: true))
        XCTAssertEqual(flags([(30, 120)], end: 60), [Flag(x: 29, width: 9, showsName: false)], "no room on either side")
    }

    func testFlagsNeverOverlapHoweverManyThereAre() {
        var generator = SystemRandomNumberGenerator()
        for count in [2, 30, 300] {
            let markers = (0..<count).map { _ in (CGFloat.random(in: 14...976, using: &generator), Bool.random(using: &generator) ? 0 : CGFloat.random(in: 13...200, using: &generator)) }
                .sorted { $0.0 < $1.0 }
            let flags = flags(markers)
            XCTAssertEqual(flags.count, count)
            for (index, flag) in flags.enumerated() {
                XCTAssertGreaterThanOrEqual(flag.width, 4)
                guard index + 1 < count, markers[index + 1].0 - markers[index].0 >= 6 else { continue }
                XCTAssertLessThanOrEqual(flag.x + flag.width, flags[index + 1].x + 0.001)
            }
        }
    }
}
