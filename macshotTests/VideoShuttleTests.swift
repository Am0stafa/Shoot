import XCTest

/// J, K, L and the loop, without a player.
final class VideoShuttleTests: XCTestCase {
    private var shuttle = VideoShuttle()
    private var clock = 100.0
    private var rate: Float = 0

    override func setUp() {
        shuttle = VideoShuttle()
        clock = 100
        rate = 0
    }

    /// Presses a key `after` seconds and lets the player do what it says.
    @discardableResult
    private func press(_ key: VideoShuttle.Key, after seconds: Double = 0.3, isRepeat: Bool = false, normalRate: Float = 1,
                       _ abilities: VideoShuttle.Abilities = .init()) -> VideoShuttle.Action? {
        clock += seconds
        let action = shuttle.press(key, at: clock, isRepeat: isRepeat, rate: rate, normalRate: normalRate, abilities: abilities)
        switch action {
        case .play(let new)?: rate = new
        case .stop?, .stopAndGoBackOneSecond?: rate = 0
        case nil: break
        }
        return action
    }

    // MARK: L

    func testLPlaysAndGetsFasterWithEachPress() {
        XCTAssertEqual(press(.forward), .play(rate: 1))
        XCTAssertEqual(press(.forward), .play(rate: 2))
        XCTAssertEqual(press(.forward), .play(rate: 4))
        XCTAssertNil(press(.forward), "there is nothing faster")
        XCTAssertEqual(press(.stop), .stop)
        XCTAssertEqual(press(.forward), .play(rate: 1), "the next run starts at the normal speed")
    }

    func testLStartsAtTheChosenPreviewSpeed() {
        XCTAssertEqual(press(.forward, normalRate: 1.5), .play(rate: 1.5))
        XCTAssertEqual(press(.forward, normalRate: 1.5), .play(rate: 2))
        rate = 2
        XCTAssertEqual(press(.forward, normalRate: 2), .play(rate: 4))
    }

    func testAVideoThatCannotPlayFasterStaysAtTwice() {
        let slow = VideoShuttle.Abilities(fastForward: false)
        press(.forward, slow)
        XCTAssertEqual(press(.forward, slow), .play(rate: 2))
        XCTAssertNil(press(.forward, slow))
    }

    func testHoldingLDoesNotRaceToTheFastestSpeed() {
        press(.forward)
        for _ in 0..<20 { XCTAssertNil(press(.forward, after: 0.03, isRepeat: true)) }
        XCTAssertEqual(rate, 1)
    }

    func testLTurnsARunBackwardsAround() {
        rate = -4
        XCTAssertEqual(press(.forward), .play(rate: 1))
    }

    // MARK: J

    func testOneJGoesBackASecondWhetherPausedOrPlaying() {
        XCTAssertEqual(press(.back), .stopAndGoBackOneSecond)
        rate = 4
        XCTAssertEqual(press(.back, after: 2), .stopAndGoBackOneSecond)
    }

    func testSeparateTapsOfJEachGoBackASecond() {
        for _ in 0..<5 { XCTAssertEqual(press(.back, after: 1), .stopAndGoBackOneSecond) }
    }

    func testJAgainRightAwayPlaysBackwardsAndGetsFaster() {
        XCTAssertEqual(press(.back), .stopAndGoBackOneSecond)
        XCTAssertEqual(press(.back), .play(rate: -1))
        XCTAssertEqual(press(.back), .play(rate: -2))
        XCTAssertEqual(press(.back), .play(rate: -4))
        XCTAssertNil(press(.back))
        XCTAssertEqual(press(.stop), .stop)
        XCTAssertEqual(press(.back), .stopAndGoBackOneSecond, "K ended the run: J starts over")
    }

    func testAnotherKeyBetweenTwoJsKeepsThemApart() {
        press(.back)
        press(.forward, after: 0.1)
        XCTAssertEqual(press(.back, after: 0.1), .stopAndGoBackOneSecond)
    }

    func testHoldingJGoesOnSteppingBack() {
        press(.back)
        for _ in 0..<10 { XCTAssertEqual(press(.back, after: 0.03, isRepeat: true), .stopAndGoBackOneSecond) }
        rate = -1
        XCTAssertNil(press(.back, after: 0.03, isRepeat: true), "but a run backwards doesn't get faster by itself")
    }

    func testAVideoThatCannotPlayBackwardsStepsBackInstead() {
        let forwardOnly = VideoShuttle.Abilities(reverse: false, fastReverse: false)
        for _ in 0..<4 { XCTAssertEqual(press(.back, after: 0.2, forwardOnly), .stopAndGoBackOneSecond) }
    }

    func testAVideoThatOnlyPlaysBackwardsAtItsOwnPaceDoesThat() {
        let slow = VideoShuttle.Abilities(fastReverse: false)
        press(.back, slow)
        XCTAssertEqual(press(.back, slow), .play(rate: -1))
        XCTAssertNil(press(.back, slow))
    }

    // MARK: Where a run begins

    private let edit = 2.0...10.0

    func testPlayingStartsAtThePlayheadInsideTheEdit() {
        XCTAssertEqual(VideoShuttle.start(at: 5, rate: 1, in: edit, loops: false), 5)
        XCTAssertEqual(VideoShuttle.start(at: 5, rate: -2, in: edit, loops: false), 5)
        XCTAssertEqual(VideoShuttle.start(at: 2, rate: 1, in: edit, loops: false), 2)
    }

    func testPlayingFromTheEndOrOutsideStartsOver() {
        for time in [9.96, 10, 12, 1] { XCTAssertEqual(VideoShuttle.start(at: time, rate: 1, in: edit, loops: false), 2, "\(time)") }
    }

    func testPlayingBackwardsFromTheStartDoesNothingUnlessItLoops() {
        XCTAssertNil(VideoShuttle.start(at: 2.03, rate: -1, in: edit, loops: false))
        XCTAssertEqual(VideoShuttle.start(at: 2.03, rate: -1, in: edit, loops: true), 10)
        XCTAssertEqual(VideoShuttle.start(at: 11, rate: -1, in: edit, loops: false), 10, "behind the trim it starts at the edit's end")
        XCTAssertEqual(VideoShuttle.start(at: 10, rate: -1, in: edit, loops: false), 10)
    }

    // MARK: Where a run ends

    func testARunStopsAtTheEndItMovesTowards() {
        XCTAssertNil(VideoShuttle.end(at: 9.9, rate: 4, in: edit, loops: false))
        XCTAssertEqual(VideoShuttle.end(at: 10, rate: 1, in: edit, loops: false), .stop(at: 10))
        XCTAssertEqual(VideoShuttle.end(at: 10.07, rate: 4, in: edit, loops: false), .stop(at: 10), "a late tick still stops at the end")
        XCTAssertNil(VideoShuttle.end(at: 10, rate: -1, in: edit, loops: false), "a run backwards may start at the end")
        XCTAssertEqual(VideoShuttle.end(at: 1.95, rate: -2, in: edit, loops: false), .stop(at: 2))
        XCTAssertNil(VideoShuttle.end(at: 2, rate: 1, in: edit, loops: false))
    }

    func testALoopGoesOnFromTheOtherEnd() {
        XCTAssertEqual(VideoShuttle.end(at: 10, rate: 1, in: edit, loops: true), .goOn(from: 2))
        XCTAssertEqual(VideoShuttle.end(at: 2, rate: -1, in: edit, loops: true), .goOn(from: 10))
    }

    // MARK: What loops

    func testALoopPlaysTheSelectedItemAsFarAsTheEditShowsIt() {
        XCTAssertEqual(VideoShuttle.range(edit: edit, looping: nil), edit)
        XCTAssertEqual(VideoShuttle.range(edit: edit, looping: 4...6), 4...6)
        XCTAssertEqual(VideoShuttle.range(edit: edit, looping: 0...6), 2...6)
        XCTAssertEqual(VideoShuttle.range(edit: edit, looping: 9...14), 9...10)
    }

    func testAnItemWithNothingToWatchLoopsTheWholeEdit() {
        XCTAssertEqual(VideoShuttle.range(edit: edit, looping: 12...14), edit, "outside the trim")
        XCTAssertEqual(VideoShuttle.range(edit: edit, looping: 5...5), edit, "a moment")
        XCTAssertEqual(VideoShuttle.range(edit: edit, looping: 5...5.1), edit)
    }
}
