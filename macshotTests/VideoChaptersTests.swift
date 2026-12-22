import XCTest

/// Chapters for a video description, from an edit's markers. The times are
/// written out by hand: they are the finished video's.
@MainActor
final class VideoChaptersTests: XCTestCase {

    private func chapters(_ project: VideoProject) -> VideoChapters {
        VideoChapters(markers: project.markers,
                      pieces: VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd),
                      trim: project.trimStart...project.trimEnd, opening: "Intro", untitled: { "Chapter \($0)" })
    }

    private func project(_ duration: Double, _ markers: [(Double, String)]) -> VideoProject {
        let project = VideoProject(sourceDuration: duration, look: VideoLook())
        project.markers = markers.map { VideoMarker(time: $0.0, title: $0.1) }
        return project
    }

    func testMarkersBecomeLinesWithTheirTimes() {
        let list = chapters(project(300, [(0, "Welcome"), (42.9, "Setup"), (125, "Demo")]))
        XCTAssertEqual(list.text, "0:00 Welcome\n0:42 Setup\n2:05 Demo")
        XCTAssertTrue(list.tooShort.isEmpty)
        XCTAssertFalse(list.isTooFew)
    }

    func testTheFirstChapterAlwaysStartsAtZero() {
        XCTAssertEqual(chapters(project(300, [(42, "Setup"), (125, "Demo")])).text, "0:00 Intro\n0:42 Setup\n2:05 Demo")
        // Six seconds are no chapter of their own.
        XCTAssertEqual(chapters(project(300, [(6, "Setup"), (125, "Demo"), (200, "End")])).text, "0:00 Setup\n2:05 Demo\n3:20 End")
    }

    func testTimesAreTheFinishedVideosAfterCutsSpeedFreezesAndInserts() {
        let project = project(300, [(20, "A"), (60, "B"), (120, "C"), (200, "D")])
        project.trimStart = 10
        project.trimEnd = 280
        project.cuts = [VideoCutSegment(startTime: 30, endTime: 50)]
        project.speeds = [VideoSpeedSegment(startTime: 70, endTime: 110, speedFactor: 4)]
        project.freezes = [VideoFreezeSegment(atTime: 130, holdDuration: 5)]
        project.inserts = [VideoInsertSegment(kind: .card, atTime: 150, duration: 3)]
        // A: 10 trimmed. B: and 20 cut. C: and 40 s played in 10. D: and held 5, card 3.
        XCTAssertEqual(chapters(project).text, "0:00 Intro\n0:10 A\n0:30 B\n1:00 C\n2:28 D")
        XCTAssertTrue(chapters(project).tooShort.isEmpty)
    }

    func testACardAtAMarkerBelongsToItsChapter() {
        let project = project(100, [(0, "A"), (30, "B"), (60, "C")])
        project.inserts = [VideoInsertSegment(kind: .card, atTime: 0, duration: 4), VideoInsertSegment(kind: .card, atTime: 30, duration: 6)]
        XCTAssertEqual(chapters(project).text, "0:00 A\n0:34 B\n1:10 C")
    }

    func testAMarkerInsideACutStandsWhereTheCutWas() {
        let project = project(200, [(0, "A"), (52, "B"), (100, "C")])
        project.cuts = [VideoCutSegment(startTime: 40, endTime: 60)]
        XCTAssertEqual(chapters(project).text, "0:00 A\n0:40 B\n1:20 C")
    }

    func testOfTwoMarkersInOneSecondTheLaterOneNamesTheChapter() {
        let edit = project(200, [(0, "A"), (45, "B"), (55, "C"), (100, "D")])
        edit.cuts = [VideoCutSegment(startTime: 40, endTime: 60)]
        XCTAssertEqual(chapters(edit).text, "0:00 A\n0:40 C\n1:20 D")
        edit.markers[2].title = ""
        XCTAssertEqual(chapters(edit).text, "0:00 A\n0:40 B\n1:20 D", "a name says more than none")
    }

    func testMarkersTheVideoDoesNotReachAreLeftOut() {
        let project = project(200, [(5, "before"), (20, "A"), (60, "B"), (100, "C"), (150, "the end"), (170, "after")])
        project.trimStart = 20
        project.trimEnd = 150
        XCTAssertEqual(chapters(project).text, "0:00 A\n0:40 B\n1:20 C")
        project.cuts = [VideoCutSegment(startTime: 95, endTime: 150)]
        XCTAssertEqual(chapters(project).text, "0:00 A\n0:40 B", "nothing comes after the last one")
    }

    func testHoursAreShownForAllOnceOneNeedsThem() {
        let list = chapters(project(7300, [(0, "A"), (75, "B"), (3599.5, "C"), (3725, "D")]))
        XCTAssertEqual(list.text, "0:00:00 A\n0:01:15 B\n0:59:59 C\n1:02:05 D")
        XCTAssertEqual(chapters(project(4000, [(0, "A"), (75, "B"), (3599.5, "C")])).text, "0:00 A\n1:15 B\n59:59 C")
    }

    func testChaptersYouTubeWouldRefuseAreNamed() {
        let list = chapters(project(100, [(0, "A"), (30, "B"), (39, "C"), (95, "D")]))
        XCTAssertEqual(list.tooShort.map(\.title), ["B", "D"], "D lasts five seconds")
        XCTAssertTrue(chapters(project(100, [(0, "A"), (50, "B")])).isTooFew)
        XCTAssertFalse(chapters(project(100, [])).isTooFew, "nothing to explain without a marker")
    }

    func testTenSecondsAreEnoughWhateverTheClockRoundsTo() {
        let project = project(60, [(0, "A"), (20, "B"), (30, "C")])
        project.cuts = [VideoCutSegment(startTime: 0.4, endTime: 10.4)]
        let list = chapters(project)
        XCTAssertEqual(list.chapters.map(\.start), [0, 10, 20])
        XCTAssertTrue(list.tooShort.isEmpty)
    }

    func testUntitledMarkersAreCounted() {
        XCTAssertEqual(chapters(project(100, [(30, ""), (50, "Demo"), (70, "")])).text, "0:00 Intro\n0:30 Chapter 1\n0:50 Demo\n1:10 Chapter 3")
    }

    func testATitleStaysOnItsLine() {
        XCTAssertEqual(chapters(project(100, [(0, " Two\nlines "), (50, "B"), (70, "C")])).text, "0:00 Two lines\n0:50 B\n1:10 C")
    }

    func testWithoutMarkersThereIsNothingToCopy() {
        XCTAssertEqual(chapters(project(100, [])).text, "")
        XCTAssertTrue(chapters(project(100, [])).chapters.isEmpty)
    }
}
