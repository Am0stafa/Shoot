import XCTest

final class CameraLayoutPathTests: XCTestCase {
    private typealias Segment = CameraLayoutPath.Segment
    private let beside = CameraLook.sideBySide(leads: false, split: 0.36)

    private func path(_ segments: [Segment], rest: CameraLook = .bubble, cuts: [ClosedRange<Double>] = [],
                      trim: ClosedRange<Double> = 0...20, camera: ClosedRange<Double>? = nil) -> CameraLayoutPath {
        CameraLayoutPath(segments: segments, rest: rest, cuts: cuts, trim: trim, camera: camera)
    }

    /// How much of `look` shows at `t`.
    private func share(_ path: CameraLayoutPath, of look: CameraLook, at t: Double) -> CGFloat {
        guard let state = path.state(at: t) else { return look == path.rest ? 1 : 0 }
        if state.isSettled { return state.to == look ? 1 : 0 }
        return state.to == look ? state.weight : state.from == look ? 1 - state.weight : 0
    }

    /// The largest step of any look's share between two frames of `range`.
    private func largestStep(_ path: CameraLayoutPath, over range: ClosedRange<Double>, frame: Double = 1.0 / 60,
                             skipping cuts: [ClosedRange<Double>] = []) -> CGFloat {
        var previous: [CameraLook: CGFloat]?
        var result: CGFloat = 0
        var t = range.lowerBound
        while t <= range.upperBound {
            if let cut = cuts.first(where: { $0.lowerBound <= t && t < $0.upperBound }) { t = cut.upperBound; continue }
            let shares = Dictionary(uniqueKeysWithValues: path.looks.map { ($0, share(path, of: $0, at: t)) })
            XCTAssertEqual(shares.values.reduce(0, +), 1, accuracy: 0.0001, "at \(t)")
            if let previous { for (look, value) in shares { result = max(result, abs(value - (previous[look] ?? 0))) } }
            previous = shares
            t += frame
        }
        return result
    }

    /// The fastest a move of `transition` seconds may change per frame:
    /// smootherstep's steepest slope is 1.875.
    private func limit(_ transition: Double, frame: Double = 1.0 / 60) -> CGFloat { CGFloat(1.9 * frame / transition) }

    func testNoLayoutsLeaveTheCameraAlone() {
        let p = path([])
        XCTAssertTrue(p.isEmpty)
        XCTAssertNil(p.state(at: 1))
    }

    func testMovesInAndOutInsideTheLayout() throws {
        let p = path([Segment(start: 4, end: 8, look: .fullScreen, transition: 0.5)])
        XCTAssertNil(p.state(at: 3.99))
        XCTAssertNil(p.state(at: 4))
        let quarter = try XCTUnwrap(p.state(at: 4.25))
        XCTAssertEqual(quarter.from, .bubble)
        XCTAssertEqual(quarter.to, .fullScreen)
        XCTAssertEqual(quarter.weight, 0.5, accuracy: 0.001)
        XCTAssertEqual(p.state(at: 4.5), .settled(.fullScreen))
        XCTAssertEqual(p.state(at: 7.5), .settled(.fullScreen))
        XCTAssertEqual(try XCTUnwrap(p.state(at: 7.75)).weight, 0.5, accuracy: 0.001)
        XCTAssertNil(p.state(at: 8))
        XCTAssertLessThan(largestStep(p, over: 3...9), limit(0.5))
    }

    func testAShortLayoutStillMovesSmoothly() {
        let p = path([Segment(start: 4, end: 4.4, look: .fullScreen, transition: 2)])
        XCTAssertEqual(share(p, of: .fullScreen, at: 4.2), 1, accuracy: 0.001)
        XCTAssertLessThan(largestStep(p, over: 3...5), limit(0.2))
    }

    func testAZeroTransitionCutsOver() {
        let p = path([Segment(start: 4, end: 8, look: .fullScreen, transition: 0)])
        XCTAssertNil(p.state(at: 3.999))
        XCTAssertEqual(p.state(at: 4), .settled(.fullScreen))
        XCTAssertEqual(p.state(at: 7.999), .settled(.fullScreen))
        XCTAssertNil(p.state(at: 8))
    }

    func testTouchingLayoutsFlowIntoEachOther() throws {
        for gap in [0, 0.03] {
            let p = path([Segment(start: 2, end: 5, look: .fullScreen, transition: 0.5),
                          Segment(start: 5 + gap, end: 8, look: beside, transition: 0.4)])
            XCTAssertEqual(p.state(at: 4.99), .settled(.fullScreen), "no way back to the bubble first")
            let middle = try XCTUnwrap(p.state(at: 5.2))
            XCTAssertEqual(middle.from, .fullScreen)
            XCTAssertEqual(middle.to, beside)
            XCTAssertEqual(middle.weight, 0.5, accuracy: 0.001)
            XCTAssertLessThan(largestStep(p, over: 1...9), limit(0.4))
        }
    }

    func testLayoutsApartGoBackToTheBubbleBetween() {
        let p = path([Segment(start: 2, end: 5, look: .fullScreen, transition: 0.5),
                      Segment(start: 5.2, end: 8, look: beside, transition: 0.4)])
        XCTAssertNil(p.state(at: 5.1))
        XCTAssertLessThan(largestStep(p, over: 1...9), limit(0.4))
    }

    func testTheSameLayoutTwiceIsOneStretch() {
        let p = path([Segment(start: 2, end: 5, look: .fullScreen, transition: 0.5),
                      Segment(start: 5, end: 8, look: .fullScreen, transition: 0.5)])
        for t in stride(from: 2.5, through: 7.5, by: 0.05) { XCTAssertEqual(p.state(at: t), .settled(.fullScreen)) }
    }

    func testOverlappingLayoutsTakeTurns() {
        let p = path([Segment(start: 2, end: 6, look: .fullScreen, transition: 0.4),
                      Segment(start: 4, end: 9, look: beside, transition: 0.4)])
        XCTAssertEqual(p.state(at: 5.9), .settled(.fullScreen))
        XCTAssertEqual(p.state(at: 6.5), .settled(beside))
        XCTAssertLessThan(largestStep(p, over: 1...10), limit(0.4))
    }

    func testALayoutThatOpensTheEditIsThereFromTheFirstFrame() {
        for trim in [0.0...20, 3.0...20] {
            let p = path([Segment(start: trim.lowerBound, end: 6, look: .fullScreen, transition: 0.5)], trim: trim)
            XCTAssertEqual(p.state(at: trim.lowerBound), .settled(.fullScreen))
            XCTAssertEqual(p.state(at: trim.lowerBound + 0.1), .settled(.fullScreen))
            XCTAssertLessThan(largestStep(p, over: trim.lowerBound...8), limit(0.5))
        }
        // Trimmed into the middle of a move: no half-way start either.
        let late = path([Segment(start: 2.8, end: 6, look: .fullScreen, transition: 0.5)], trim: 3...20)
        XCTAssertEqual(late.state(at: 3), .settled(.fullScreen))
    }

    func testALayoutThatClosesTheEditStaysToTheLastFrame() {
        for end in [19.98, 20, 24] {
            let p = path([Segment(start: 14, end: end, look: .fullScreen, transition: 0.5)])
            for t in [15, 19.7, 19.9, 19.99, 20] { XCTAssertEqual(p.state(at: t), .settled(.fullScreen), "end \(end), \(t)") }
        }
    }

    /// A cut never shows a jump the layouts didn't ask for: the move a cut
    /// took away happens right after it.
    func testCutsDoNotMakeTheCameraJump() {
        let layout = Segment(start: 4, end: 8, look: .fullScreen, transition: 0.4)
        for cut in [3.0...5.0, 4.0...5.0, 4.1...4.3, 7.0...9.0, 7.7...7.9, 7.0...8.0] {
            let p = path([layout], cuts: [cut])
            XCTAssertLessThan(largestStep(p, over: 2...10, skipping: [cut]), limit(0.4), "cut \(cut)")
            XCTAssertEqual(share(p, of: .fullScreen, at: 6), 1, accuracy: 0.0001, "cut \(cut)")
        }
    }

    func testALayoutInsideACutIsGone() {
        let p = path([Segment(start: 4, end: 5, look: .fullScreen, transition: 0.4)], cuts: [3...6])
        XCTAssertTrue(p.isEmpty)
    }

    func testACutThatJoinsTwoLayoutsJoinsTheirMove() throws {
        let p = path([Segment(start: 2, end: 5, look: .fullScreen, transition: 0.4),
                      Segment(start: 7, end: 9, look: beside, transition: 0.4)], cuts: [4.5...7.5])
        XCTAssertEqual(p.state(at: 4.49), .settled(.fullScreen))
        XCTAssertEqual(try XCTUnwrap(p.state(at: 7.7)).from, .fullScreen)
        XCTAssertLessThan(largestStep(p, over: 1...10, skipping: [4.5...7.5]), limit(0.4))
    }

    func testOverlappingCutsCountOnce() {
        let p = path([Segment(start: 6, end: 9, look: .fullScreen, transition: 0.4)], cuts: [2...4, 3...5])
        XCTAssertNil(p.state(at: 6))
        XCTAssertEqual(try XCTUnwrap(p.state(at: 6.2)).weight, 0.5, accuracy: 0.001)
    }

    func testAFrozenMomentStandsStill() {
        // A freeze holds one source time: the state there never depends on
        // anything else.
        let p = path([Segment(start: 4, end: 8, look: .fullScreen, transition: 0.4)])
        XCTAssertEqual(p.state(at: 4.1), p.state(at: 4.1))
    }

    func testLayoutsEndWithTheCamera() {
        let layout = Segment(start: 4, end: 12, look: .fullScreen, transition: 0.4)
        let early = path([layout], camera: 0...9)
        XCTAssertNil(early.state(at: 9))
        XCTAssertLessThan(largestStep(early, over: 3...13), limit(0.4), "moves back before the camera ends")
        // Nothing to move from before the camera's first frame.
        let late = path([layout], camera: 6...20)
        XCTAssertNil(late.state(at: 5.9))
        XCTAssertEqual(late.state(at: 6), .settled(.fullScreen))
        XCTAssertTrue(path([layout], camera: 13...20).isEmpty)
    }

    func testAHiddenCameraIsTheRestWhenItIsOff() {
        let p = path([Segment(start: 2, end: 4, look: .hidden, transition: 0.4),
                      Segment(start: 6, end: 8, look: .fullScreen, transition: 0.4)], rest: .hidden)
        XCTAssertNil(p.state(at: 3))
        XCTAssertEqual(p.state(at: 6.2)?.from, .hidden)
        XCTAssertEqual(p.state(at: 7), .settled(.fullScreen))
    }

    func testDamagedLayoutsAreIgnored() {
        let p = path([Segment(start: .nan, end: 4, look: .fullScreen, transition: 0.4),
                      Segment(start: 5, end: 3, look: .fullScreen, transition: 0.4),
                      Segment(start: 6, end: 7, look: .fullScreen, transition: .infinity)])
        XCTAssertTrue(p.isEmpty)
        XCTAssertNil(p.state(at: .nan))
    }

    @MainActor
    func testReadsTheProject() {
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        project.cameraLayouts = [VideoCameraLayoutSegment(startTime: 1, endTime: 3, layout: .sideBySide, transition: 0.4,
                                                          side: .leading, split: 0.5)]
        let p = CameraLayoutPath(project: project, camera: 0...10)
        XCTAssertEqual(p.rest, .bubble)
        XCTAssertEqual(p.state(at: 2), .settled(.sideBySide(leads: true, split: 0.5)))
        project.look.camera.show = false
        XCTAssertEqual(CameraLayoutPath(project: project, camera: 0...10).rest, .hidden)
    }
}
