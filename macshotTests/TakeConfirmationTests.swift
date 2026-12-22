import XCTest

/// Restart and Discard move the take to the Trash. A long take asks first,
/// and only the user can answer: a slip on a shortcut or a link a web page
/// opened must never cost the recording.
@MainActor
final class TakeConfirmationTests: XCTestCase {
    private let givingUp: [TakeAction] = [.restart, .discard]
    private var confirmation = TakeConfirmation()
    private var now: TimeInterval = 1_000

    private func request(_ action: TakeAction, from source: TakeActionSource, recorded: TimeInterval = 600,
                         showsControls: Bool = true) -> TakeConfirmation.Decision {
        confirmation.decide(action, from: source, recordedSeconds: recorded, showsControls: showsControls, at: now)
    }

    func testAShortTakeDoesEverythingAtOnce() {
        for source in TakeActionSource.allCases {
            for action in TakeAction.allCases {
                XCTAssertEqual(request(action, from: source, recorded: 30), .perform, "\(action) \(source)")
            }
        }
        for source in [TakeActionSource.click, .shortcut, .link] {
            for action in givingUp {
                confirmation.withdraw()
                XCTAssertEqual(request(action, from: source, recorded: 30.5), .ask, "\(action) \(source)")
            }
        }
    }

    /// Pausing, resuming, marking and stopping lose nothing.
    func testWhatKeepsTheTakeNeverAsks() {
        for source in TakeActionSource.allCases {
            for action in [TakeAction.stop, .pause, .resume, .togglePause, .markMoment] {
                XCTAssertEqual(request(action, from: source), .perform, "\(action) \(source)")
            }
        }
    }

    func testALongTakeIsGivenUpWithTheSecondClickOrPress() {
        for action in givingUp {
            for source in [TakeActionSource.click, .shortcut] {
                XCTAssertEqual(request(action, from: source), .ask)
                XCTAssertEqual(confirmation.question?.action, action)
                now += 3.9
                XCTAssertEqual(request(action, from: source), .perform, "\(action) \(source)")
                XCTAssertNil(confirmation.question)
            }
            XCTAssertEqual(request(action, from: .shortcut), .ask)
            XCTAssertEqual(request(action, from: .click), .perform, "a click on the button answers the shortcut")
            XCTAssertEqual(request(action, from: .secondClick), .perform, "the menu has asked by itself")
        }
    }

    func testAnAnswerThatComesTooLateIsANewQuestion() {
        for source in [TakeActionSource.click, .shortcut] {
            confirmation.withdraw()
            XCTAssertEqual(request(.discard, from: source), .ask)
            now += 4.1
            XCTAssertEqual(request(.discard, from: source), .ask, "\(source)")
        }
    }

    func testOnlyTheSameActionAgainIsAnAnswer() {
        XCTAssertEqual(request(.discard, from: .shortcut), .ask)
        XCTAssertEqual(request(.restart, from: .shortcut), .ask)
        XCTAssertEqual(confirmation.question?.action, .restart)
        XCTAssertEqual(request(.discard, from: .click), .ask)
        XCTAssertEqual(request(.togglePause, from: .click), .perform)
        XCTAssertNil(confirmation.question, "doing something else takes the question back")
        XCTAssertEqual(request(.discard, from: .click), .ask)
    }

    // MARK: - Links

    func testNoNumberOfLinksGivesALongTakeUp() {
        for action in givingUp {
            confirmation.withdraw()
            var decisions: [TakeConfirmation.Decision] = []
            for _ in 0..<40 {
                decisions.append(request(action, from: .link))
                now += 0.5
            }
            XCTAssertFalse(decisions.contains(.perform))
            XCTAssertEqual(decisions.filter { $0 == .ask }.count, 5, "20 seconds of links keep no question up past its 4")
            confirmation.withdraw()
            XCTAssertEqual(request(action, from: .link), .ask)
            XCTAssertEqual(request(action, from: .click), .perform, "a click in the controls answers")
        }
    }

    func testALinkAsksNothingWhileTheControlsAreHidden() {
        XCTAssertEqual(request(.discard, from: .link, showsControls: false), .ignore)
        XCTAssertNil(confirmation.question)
        XCTAssertEqual(request(.discard, from: .shortcut, showsControls: false), .ask)
        XCTAssertEqual(request(.discard, from: .shortcut, showsControls: false), .perform)
    }

    /// The page opens the link, the slip follows: together they are not two
    /// requests by the user.
    func testAPressAfterALinkIsOnlyTheFirstOne() {
        XCTAssertEqual(request(.discard, from: .link), .ask)
        XCTAssertEqual(request(.discard, from: .shortcut), .ask)
        XCTAssertEqual(request(.discard, from: .shortcut), .perform)
    }

    func testALinkLeavesTheUsersQuestionAlone() {
        for action in givingUp {
            XCTAssertEqual(request(.discard, from: .shortcut), .ask)
            let asked = confirmation.question
            now += 1
            XCTAssertEqual(request(action, from: .link), .ignore)
            XCTAssertEqual(confirmation.question, asked, "neither another question nor more time for this one")
            XCTAssertEqual(request(.discard, from: .shortcut), .perform)
        }
    }

    // MARK: - On screen

    func testTheQuestionIsShownAndTakenBackWhenNobodyAnswers() async {
        let gone = expectation(description: "taken back")
        var shown: [TakeAction?] = []
        let takeGuard = TakeGuard(patience: 0.05) { question in
            shown.append(question?.action)
            if question == nil { gone.fulfill() }
        }
        XCTAssertTrue(takeGuard.allows(.togglePause, from: .click, recordedSeconds: 600, showsControls: true))
        XCTAssertEqual(shown, [])
        XCTAssertFalse(takeGuard.allows(.discard, from: .shortcut, recordedSeconds: 600, showsControls: true))
        XCTAssertFalse(takeGuard.allows(.restart, from: .link, recordedSeconds: 600, showsControls: true))
        XCTAssertEqual(shown, [.discard])
        await fulfillment(of: [gone], timeout: 5)
        XCTAssertEqual(shown, [.discard, nil])
    }

    /// The user reads how to answer what they did themselves.
    func testTheInstructionNamesWhatAnswers() throws {
        var texts: Set<String> = []
        for source in [TakeActionSource.click, .shortcut] {
            for action in givingUp {
                confirmation.withdraw()
                XCTAssertEqual(request(action, from: source), .ask)
                texts.insert(try XCTUnwrap(confirmation.question).instruction)
            }
        }
        XCTAssertEqual(texts.count, 4)
        confirmation.withdraw()
        XCTAssertEqual(request(.discard, from: .link), .ask)
        XCTAssertEqual(try XCTUnwrap(confirmation.question).instruction,
                       L("Click again to move this recording to the Trash."), "only a click answers a link")
        for text in texts {
            let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width
            XCTAssertLessThanOrEqual(width + 20, RecordingHUDHintPanel.size.width, text)
        }
    }
}
