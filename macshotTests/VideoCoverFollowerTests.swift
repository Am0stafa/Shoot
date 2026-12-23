import AVFoundation
import XCTest

/// The job that lets a cover of an open project follow what it hides, and
/// what the timeline and the stage make of it.
@MainActor
final class VideoCoverFollowerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func follow(_ document: VideoEditorDocument, _ id: UUID, from time: Double, _ reach: VideoCoverFollower.Reach,
                        meanwhile: (VideoCoverFollower) -> Void = { _ in }) async throws -> VideoCoverFollower.Outcome {
        let follower = VideoCoverFollower(document: document), done = expectation(description: "it says how it went")
        var outcome: VideoCoverFollower.Outcome?
        follower.onFinish = { _, result in
            outcome = result
            done.fulfill()
        }
        follower.follow(id, from: time, reach: reach)
        XCTAssertEqual(follower.coverID, id)
        meanwhile(follower)
        await fulfillment(of: [done], timeout: 150)
        XCTAssertNil(follower.coverID)
        return try XCTUnwrap(outcome)
    }

    func testABoxDrawnOnceFollowsInOneStep() async throws {
        let page = SecretPage()
        let pair = try await TwinFixture.documents(in: directory, size: SecretPage.journeySize, frames: SecretPage.journeyFrames) { context, frame, showing in
            page.draw(SecretPage.journey(frame), showing: showing, in: context)
        }
        let document = pair.secret
        let cover = VideoCensorSegment(startTime: 1.2, endTime: 1.5, rect: page.journeyPlace(40), style: .solid)
        document.edit([.segments, .render]) { $0.censors = [cover] }
        let before = document.project.encoded()
        guard case .followed(let result) = try await follow(document, cover.id, from: 40.0 / 30 + 0.01, .whileVisible) else { return XCTFail("followed") }
        XCTAssertEqual(result.unsure, [])
        let followed = try XCTUnwrap(document.project.censors.first)
        XCTAssertEqual(result.span, followed.startTime...followed.endTime)
        XCTAssertLessThan(followed.startTime, Double(page.journeyInSight[0]) / 30, "the item starts before it comes into sight")
        XCTAssertGreaterThan(followed.endTime, Double(page.journeyInSight.last! + 1) / 30)
        XCTAssertGreaterThan(followed.path?.keys.count ?? 0, 20)
        // The same cover on the recording without the secret makes the same video.
        pair.clean.edit([.segments, .render]) { $0.censors = VideoProject.decode(document.project.encoded())?.censors ?? [] }
        let left = try TwinFixture.differences(document, pair.clean)
        XCTAssertTrue(left.all.isEmpty, "\(left.all.count) frames show some of it: \(left.all.prefix(4))")

        let after = document.project.encoded()
        document.undo()
        XCTAssertEqual(document.project.encoded(), before, "one step takes it back")
        document.redo()
        XCTAssertEqual(document.project.encoded(), after)
    }

    func testItIsLeftAloneWhenItWasChangedOrCancelled() async throws {
        let page = SecretPage(secretLine: 9)
        let movie = try await TwinFixture.movie(in: directory, size: SecretPage.journeySize, frames: 45) { context, frame in
            page.draw(.init(window: CGRect(x: 60, y: 50, width: 480, height: 300), scroll: CGFloat(2 * frame)), showing: true, in: context)
        }
        let document = try await ExportFixture.document(movie, in: directory)
        let place = page.place(.init(window: CGRect(x: 60, y: 50, width: 480, height: 300)))
        let cover = VideoCensorSegment(startTime: 0, endTime: 1.5, rect: CGRect(x: place.minX / 640, y: place.minY / 400, width: place.width / 640, height: place.height / 400))
        document.edit([.segments, .render]) { $0.censors = [cover] }
        let box = cover.rect

        var outcome = try await follow(document, cover.id, from: 0, .item) { _ in
            document.edit([.render]) { $0.censors[0].move(to: box.offsetBy(dx: 0.1, dy: 0), at: 0) }
        }
        XCTAssertEqual(outcome, .changedMeanwhile)
        XCTAssertNil(document.project.censors[0].path, "what the user did stays")
        XCTAssertEqual(document.project.censors[0].rect.minX, box.minX + 0.1, accuracy: 0.0001)

        outcome = try await follow(document, cover.id, from: 0, .item) { _ in document.edit([.segments]) { $0.censors[0].endTime = 1 } }
        XCTAssertEqual(outcome, .changedMeanwhile, "a new edge counts, too")

        outcome = try await follow(document, cover.id, from: 0, .item) { $0.cancel() }
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(document.project.censors[0].path)

        document.edit([.segments, .render]) { $0.censors[0].rect = box }
        // It comes while something else is dragged.
        guard case .followed(let result) = try await follow(document, cover.id, from: 0.5, .item, meanwhile: { _ in
            document.beginGesture()
            document.edit([.render]) { $0.fadeIn = 1 }
        }) else { return XCTFail("the next one works") }
        XCTAssertEqual(result, .init(span: 0...1, reach: .item))
        XCTAssertNotNil(document.project.censors[0].path)
        document.edit([.render]) { $0.fadeIn = 2 }
        document.endGesture()
        document.undo()
        XCTAssertEqual(document.project.fadeIn, 1)
        XCTAssertNotNil(document.project.censors[0].path, "undoing the rest of the drag doesn't uncover anything")
    }

    /// Following again from a corrected place changes nothing before the last
    /// place the user has set, and keeps what was known where it gets lost.
    func testFollowingAgainKeepsWhatWasRight() throws {
        func key(_ time: Double, _ x: CGFloat, user: Bool = false) -> VideoCensorPath.Key {
            .init(time: time, rect: CGRect(x: x, y: 0.4, width: 0.1, height: 0.05), isUser: user)
        }
        let cover = VideoCensorSegment(startTime: 0, endTime: 10)
        XCTAssertEqual(cover.reachOfFollowing(from: 4, in: 0...10), 0...10)
        cover.path = VideoCensorPath(keys: [key(0, 0.1), key(2, 0.2, user: true), key(5, 0.3)], lost: [6...10], followed: 0...10)
        let reach = cover.reachOfFollowing(from: 7, in: 0...10)
        XCTAssertEqual(reach.lowerBound, 2, accuracy: 0.01)
        XCTAssertEqual(reach.upperBound, 10)
        // The user puts it right at 7 and follows from there.
        cover.move(to: key(0, 0.5).rect, at: 7)
        let again = cover.reachOfFollowing(from: 7, in: 0...10)
        XCTAssertEqual(again.lowerBound, 2, accuracy: 0.01, "the place that was just set doesn't stop it")
        let found = CoverFollowing.Outcome(path: try XCTUnwrap(VideoCensorPath(keys: [key(2.1, 0.9), key(6.5, 0.45), key(7, 0.5, user: true), key(8, 0.6)],
                                                                               lost: [2.1...6.5], followed: again)), span: again)
        cover.follow(found, in: again, movesEdges: false)
        let path = try XCTUnwrap(cover.path)
        XCTAssertEqual(path.spot(at: 1).minX, 0.1, accuracy: 0.0001)
        XCTAssertEqual(path.spot(at: 4).minX, 0.2, accuracy: 0.0001, "known before, lost now")
        XCTAssertEqual(path.spot(at: 5.5).minX, 0.3, accuracy: 0.0001)
        XCTAssertEqual(path.spot(at: 6.7).minX, 0.45, accuracy: 0.0001)
        XCTAssertEqual(path.spot(at: 9).minX, 0.6, accuracy: 0.0001)
        let unsure = path.unsure(in: 0...10)
        XCTAssertEqual(unsure.count, 1, "\(unsure)")
        XCTAssertEqual(unsure[0].lowerBound, 6, accuracy: 0.01)
        XCTAssertEqual(unsure[0].upperBound, 6.5, accuracy: 0.01)
        XCTAssertEqual(cover.startTime...cover.endTime, 0...10)

        XCTAssertEqual(VideoCensorSegment.subtracting([2...3, 2.5...4, 9...12], from: 1...10), [1...2, 4...9])
        XCTAssertEqual(VideoCensorSegment.subtracting([], from: 1...2), [1...2])
        XCTAssertEqual(VideoCensorSegment.subtracting([0...5], from: 1...2), [])
    }

    /// What the user reads after following: how far the box goes, and where to
    /// look.
    func testTheStatusSaysWhereToLook() {
        func text(_ span: ClosedRange<Double>, unsure: [ClosedRange<Double>] = [], _ reach: VideoCoverFollower.Reach = .whileVisible, takes: Bool = false) -> String {
            VideoCoverFollower.Followed(span: span, unsure: unsure, reach: reach).message(of: 10, isOneOfSeveralTakes: takes) { String(Int($0)) }
        }
        XCTAssertEqual(text(2...8, unsure: [], .item), "The box follows from 2 to 8.")
        XCTAssertEqual(text(2...8), "The box follows from 2 to 8. What it hides wasn't found before or after that.")
        XCTAssertEqual(text(0...10), "The box follows from 0 to 10.")
        XCTAssertEqual(text(2...8, takes: true), "The box follows from 2 to 8. Only this take was searched.")
        XCTAssertEqual(text(2...8, unsure: [4...6]), "The box couldn't follow from 4 to 6. Check it there.")
        XCTAssertEqual(text(2...8, unsure: [4...8], .item), "The box couldn't follow from 4 on. Check it there.")
        XCTAssertEqual(text(2...8, unsure: [3...4, 5...6]), "The box couldn't follow in 2 places. Check it there.")
    }

    // MARK: Copies, nudges and edges

    /// Wherever a followed cover goes on the timeline, the way it takes goes
    /// with it. Its edges only show more or less of that way.
    func testTheWayGoesWithTheItem() async throws {
        let document = try await InsertFixture.document(in: directory), timeline = VideoTimelineView(document: document)
        defer { timeline.tearDown() }
        let cover = VideoCensorSegment(startTime: 0.5, endTime: 1.5, style: .solid), group = UUID()
        func key(_ time: Double, _ x: CGFloat) -> VideoCensorPath.Key { .init(time: time, rect: CGRect(x: x, y: 0.4, width: 0.1, height: 0.05)) }
        cover.path = VideoCensorPath(keys: [key(0.5, 0.1), key(0.8, 0.3), key(1.2, 0.6)], lost: [1.2...1.3], followed: 0.5...1.5)
        (cover.group, cover.finding) = (group, "email")
        document.edit([.segments, .render]) { $0.censors = [cover] }
        document.select(.censor(cover.id))
        let before = stride(from: 0.0, through: 1, by: 0.05).map { cover.place(at: 0.5 + $0) }
        func places(of cover: VideoCensorSegment) -> [CGRect] { stride(from: 0.0, through: 1, by: 0.05).map { cover.place(at: cover.startTime + $0) } }

        let copy = try XCTUnwrap(VideoItemCopies(document: document).duplicate(.censor(cover.id)))
        let copied = try XCTUnwrap(document.project.censors.first { .censor($0.id) == copy })
        XCTAssertEqual([copied.startTime, copied.endTime], [1.5, 2.5])
        for (place, expected) in zip(places(of: copied), before) { XCTAssertEqual(place.minX, expected.minX, accuracy: 0.0001) }
        XCTAssertEqual(copied.unsure.first?.lowerBound ?? 0, 2.2, accuracy: 0.0001)
        XCTAssertNil(copied.group, "removing what a search has found leaves the copy")
        XCTAssertNil(copied.finding)
        XCTAssertEqual(cover.group, group)
        XCTAssertEqual(places(of: cover), before, "the original stays as it was")

        document.select(.censor(cover.id))
        timeline.nudge(.censor(cover.id), by: 0.2)
        XCTAssertEqual([cover.startTime, cover.endTime], [0.7, 1.7])
        for (place, expected) in zip(places(of: cover), before) { XCTAssertEqual(place.minX, expected.minX, accuracy: 0.0001) }
        // The frame at its very end is covered, too, where the path ends.
        XCTAssertEqual(cover.opacity(at: 1.7), 1)
        XCTAssertEqual(VideoCensorSnapshot(cover).opacity(at: 1.7), 1)
        timeline.nudge(.censor(cover.id), by: -0.2)
        for (place, expected) in zip(places(of: cover), before) { XCTAssertEqual(place.minX, expected.minX, accuracy: 0.0001) }

        timeline.apply(selection: .censor(cover.id), start: 0.9, end: 1.5, edge: .start)
        XCTAssertEqual(cover.place(at: 1).minX, 0.3, accuracy: 0.0001, "what is left of the item is where it was")
        timeline.apply(selection: .censor(cover.id), start: 0.9, end: 1.1, edge: .end)
        timeline.apply(selection: .censor(cover.id), start: 0.5, end: 1.1, edge: .start)
        timeline.apply(selection: .censor(cover.id), start: 0.5, end: 1.5, edge: .end)
        for (place, expected) in zip(places(of: cover), before) { XCTAssertEqual(place.minX, expected.minX, accuracy: 0.0001, "nothing got lost") }
    }

    // MARK: The timeline and the stage

    private func covers(_ spans: [(Double, Double)], group: UUID?) -> [VideoCensorSegment] {
        spans.enumerated().map { index, span in
            let cover = VideoCensorSegment(startTime: span.0, endTime: span.1, style: .solid)
            cover.path = VideoCensorPath(keys: [.init(time: span.0, rect: CGRect(x: 0.1, y: 0.1 + CGFloat(index) * 0.1, width: 0.2, height: 0.04))])
            cover.group = group
            cover.finding = "email"
            return cover
        }
    }

    func testCoversOfOneSearchShareABar() async throws {
        let group = UUID(), found = covers([(1, 4), (2, 5), (4.5, 6), (6, 8), (9, 10), (9.5, 11)], group: group), own = covers([(1, 11)], group: nil)
        own[0].path = nil
        own[0].finding = nil
        let all = found + own
        var items = VideoTimelineView.coverItems(all, selected: nil).sorted { $0.start < $1.start || $0.start == $1.start && $0.end < $1.end }
        XCTAssertEqual(items.map(\.start), [1, 1, 6, 9])
        XCTAssertEqual(items.map(\.end), [6, 11, 8, 11], "together while they overlap, apart where one ends as the next starts")
        XCTAssertEqual(items.map(\.folded.count), [3, 0, 0, 2])
        XCTAssertEqual(items.map(\.staysInPlace), [true, false, true, true], "a box that follows nothing moves in time as ever")
        // The selected one has its own bar, with edges to drag.
        items = VideoTimelineView.coverItems(all, selected: .censor(found[1].id))
        let selected = try XCTUnwrap(items.first { $0.selection == .censor(found[1].id) })
        XCTAssertEqual([selected.start, selected.end], [2, 5])
        XCTAssertTrue(selected.folded.isEmpty)
        XCTAssertFalse(items.contains { $0.folded.contains(found[1].id) })
        XCTAssertEqual(Set(items.flatMap { $0.folded.isEmpty ? [$0.selection.id] : $0.folded }), Set(all.map(\.id)), "none is missing")
    }

    /// Clicking the shared bar goes through the covers that are there, from
    /// top to bottom; the ones to check come first.
    func testClickingASharedBarGoesThroughItsCovers() async throws {
        let movie = try await TwinFixture.movie(in: directory, size: CGSize(width: 64, height: 64), frames: 2) { _, _ in }
        let document = try await ExportFixture.document(movie, in: directory), timeline = VideoTimelineView(document: document)
        defer { timeline.tearDown() }
        let found = covers([(1, 4), (2, 5), (1.5, 6)], group: UUID())
        document.edit([.segments]) { $0.censors = found }
        var bar: VideoTimelineView.Item { VideoTimelineView.coverItems(document.project.censors, selected: nil)[0] }
        for expected in [found[0], found[1], found[2], found[0]] {
            timeline.selectCover(in: bar, at: 3)
            XCTAssertEqual(document.selection, .censor(expected.id))
        }
        document.select(nil)
        timeline.selectCover(in: bar, at: 1.2)
        XCTAssertEqual(document.selection, .censor(found[0].id), "the only one there")
        timeline.selectCover(in: bar, at: 1.2)
        XCTAssertEqual(document.selection, .censor(found[0].id))
        document.select(nil)
        document.edit([.segments]) { project in
            let path = project.censors[2].path!
            project.censors[2].path = VideoCensorPath(keys: path.keys, lost: [3...3.5], followed: 1.5...6)
        }
        XCTAssertEqual(bar.unsure, [3...3.5])
        timeline.selectCover(in: bar, at: 3)
        XCTAssertEqual(document.selection, .censor(found[2].id), "the one to look at")
    }

    func testTheStageDrawsEachPlaceOfTheWayOnce() throws {
        func key(_ time: Double, _ y: CGFloat, user: Bool = false) -> VideoCensorPath.Key {
            .init(time: time, rect: CGRect(x: 0.2, y: y, width: 0.1, height: 0.05), isUser: user)
        }
        var path = try XCTUnwrap(VideoCensorPath(keys: [key(0, 0.1), key(1, 0.2), key(2, 0.3), key(3, 0.4), key(8, 0.9)]))
        XCTAssertEqual(VideoStageOverlay.way(of: path, from: 1.5, to: 4).map(\.rect.minY), [0.2, 0.3, 0.4], "only while the item shows")
        path.move(to: key(0, 0.6).rect, at: 2.5)
        let way = VideoStageOverlay.way(of: path, from: 0, to: 9)
        XCTAssertEqual(way.filter(\.isUser).count, 1, "a dot where the user has put it: \(way)")
        XCTAssertEqual(way.first { $0.isUser }?.rect.minY ?? 0, 0.6, accuracy: 0.0001)
    }
}
