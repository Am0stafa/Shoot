import XCTest

/// The Permissions page: it reads and never asks by itself, keeps current
/// while someone can see it, and costs nothing otherwise.
@MainActor
final class PermissionSettingsViewTests: XCTestCase {
    private var states: PermissionSettingsView.States = [:]
    private var reads = 0
    private var performed: [String] = []
    private var isOnScreen = true
    private var window: NSWindow!

    override func setUp() {
        states = Dictionary(uniqueKeysWithValues: AppPermission.allCases.map { ($0, .off) })
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() {
        window.contentView = nil
        window = nil
    }

    private func makeView() -> PermissionSettingsView {
        PermissionSettingsView(
            read: { self.reads += 1; return self.states },
            perform: { self.performed.append("\($0) \($1)") },
            isOnScreen: { _ in self.isOnScreen })
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { [$0 as? T].compactMap { $0 } + all(type, in: $0) }
    }

    private func texts(of view: NSView) -> [String] { all(NSTextField.self, in: view).map(\.stringValue) }

    // MARK: - Opening

    func testOpeningThePageOnlyReads() {
        states[.microphone] = .notAsked
        let view = makeView()
        XCTAssertEqual(reads, 0, "Settings builds every tab before one is shown")
        window.contentView = view
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(performed, [], "macOS must not ask because somebody looked")
        for permission in AppPermission.allCases {
            XCTAssertTrue(texts(of: view).contains(permission.title))
            XCTAssertTrue(texts(of: view).contains(permission.note(for: states[permission] ?? .off)))
        }
    }

    // MARK: - Staying current

    func testItReadsAgainWhenMacshotOrItsWindowComesForward() {
        let view = makeView()
        window.contentView = view
        states[.camera] = .granted
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(texts(of: view).filter { $0 == L("Allowed") }.count, 1)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertEqual(reads, 3)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: NSWindow())
        XCTAssertEqual(reads, 3, "another window's business")
    }

    func testItKeepsReadingWhileItIsOnScreen() {
        window.contentView = makeView()
        states[.accessibility] = .granted
        let view = window.contentView!
        let shown = expectation(description: "a switch flipped beside it shows")
        func check() {
            if texts(of: view).contains(L("Allowed")) { shown.fulfill() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: check) }
        }
        check()
        wait(for: [shown], timeout: 20)
    }

    func testItStopsWhenNobodyCanSeeIt() {
        let view = makeView()
        window.contentView = view
        XCTAssertTrue(view.isLive)

        window.contentView = NSView()
        XCTAssertFalse(view.isLive, "another tab")
        let before = reads
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        XCTAssertEqual(reads, before)

        window.contentView = view
        XCTAssertTrue(view.isLive)
        isOnScreen = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        XCTAssertFalse(view.isLive, "a closed or covered window")
        let covered = reads
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        XCTAssertEqual(reads, covered)

        isOnScreen = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        XCTAssertTrue(view.isLive, "back again")
    }

    /// Or it would come up empty and fill a moment later.
    func testAPageInAWindowThatIsStillHiddenIsFilledOnce() {
        isOnScreen = false
        let view = makeView()
        window.contentView = view
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(view.isLive)
        XCTAssertTrue(all(NSButton.self, in: view).allSatisfy { !$0.title.isEmpty })
    }

    func testAClosedPageGoesAway() {
        weak var gone: PermissionSettingsView?
        autoreleasepool {
            let view = makeView()
            window.contentView = view
            gone = view
            window.contentView = NSView()
        }
        XCTAssertNil(gone)
    }

    // MARK: - The buttons

    func testEachButtonDoesWhatItsStateCallsFor() {
        states = [.screenRecording: .refused, .accessibility: .off, .inputMonitoring: .notAsked,
                  .microphone: .off, .camera: .granted, .speechRecognition: .notAsked]
        let view = makeView()
        window.contentView = view
        let buttons = all(NSButton.self, in: view)
        XCTAssertEqual(buttons.count, AppPermission.allCases.count)
        for button in buttons { button.performClick(nil) }
        XCTAssertEqual(performed, ["screenRecording showGuide", "accessibility askAndOpenSettings", "inputMonitoring ask",
                                   "microphone openSettings", "camera openSettings", "speechRecognition ask"])

        states[.inputMonitoring] = .off
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        buttons[2].performClick(nil)
        XCTAssertEqual(performed.last, "inputMonitoring openSettings", "it was asked and said no")
    }

    func testTheAnswerShowsAtOnce() {
        states[.microphone] = .notAsked
        let view = PermissionSettingsView(read: { self.states }, perform: { permission, _ in self.states[permission] = .granted },
                                          isOnScreen: { _ in true })
        window.contentView = view
        all(NSButton.self, in: view)[3].performClick(nil)
        XCTAssertTrue(texts(of: view).contains(L("Allowed")))
    }

    // MARK: - What it says

    func testEveryRowHasItsOwnWordsAndPicture() {
        XCTAssertEqual(Set(AppPermission.allCases.map(\.title)).count, AppPermission.allCases.count)
        XCTAssertEqual(Set(AppPermission.allCases.map(\.purpose)).count, AppPermission.allCases.count)
        for permission in AppPermission.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: permission.symbolName, accessibilityDescription: nil), permission.symbolName)
            for state in AppPermission.State.allCases {
                XCTAssertNotNil(NSImage(systemSymbolName: permission.look(for: state).symbolName, accessibilityDescription: nil))
            }
        }
    }

    /// macshot runs on macOS 12, which shows nothing for a symbol it does not know.
    func testThePicturesExistOnTheOldestMacOS() throws {
        let list = URL(fileURLWithPath: "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist")
        let data = try? Data(contentsOf: list)
        let symbols = try data.flatMap { try PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?["symbols"]
        guard let years = symbols as? [String: String] else { throw XCTSkip("this macOS does not list its symbols") }
        for permission in AppPermission.allCases {
            for name in [permission.symbolName] + AppPermission.State.allCases.map({ permission.look(for: $0).symbolName }) {
                XCTAssertLessThan(try XCTUnwrap(years[name], name), "2022", "\(name) came with macOS 13")
            }
        }
    }

    /// The state is never told by a color alone.
    func testOnlyAGrantLooksAllowed() {
        for permission in AppPermission.allCases {
            let granted = permission.look(for: .granted)
            for state in AppPermission.State.allCases where state != .granted {
                let look = permission.look(for: state)
                XCTAssertNotEqual(look.text, granted.text, "\(permission) \(state)")
                XCTAssertNotEqual(look.symbolName, granted.symbolName, "\(permission) \(state)")
            }
        }
    }

    /// A new grant works after a restart only, so the row has to say so.
    func testARefusedCaptureTellsWhatToDo() {
        XCTAssertEqual(AppPermission.screenRecording.note(for: .refused),
                       L("Enable Screen Recording, then quit and reopen macshot"))
        XCTAssertEqual(AppPermission.screenRecording.note(for: .off), AppPermission.screenRecording.purpose)
    }

    // MARK: - Keyboard and VoiceOver

    func testEveryButtonCanBeReachedAndSaysWhatItIsFor() {
        let view = makeView()
        window.contentView = view
        let buttons = all(NSButton.self, in: view)
        XCTAssertTrue(buttons.allSatisfy { !$0.refusesFirstResponder && $0.isEnabled })
        let labels = buttons.map { $0.accessibilityLabel() ?? "" }
        for (label, permission) in zip(labels, AppPermission.allCases) { XCTAssertTrue(label.contains(permission.title), label) }

        let groups = view.arrangedSubviews.filter { $0.accessibilityRole() == .group && $0.isAccessibilityElement() }
        XCTAssertEqual(groups.map { $0.accessibilityLabel() }, AppPermission.allCases.map { $0.title })
        XCTAssertTrue(all(NSImageView.self, in: view).allSatisfy { !$0.isAccessibilityElement() }, "the words say it already")
    }

    // MARK: - Layout

    /// The states make a column that can be read at a glance.
    func testTheButtonsLineUpOnTheRight() {
        states[.camera] = .granted
        let view = makeView()
        view.frame = NSRect(x: 0, y: 0, width: 580, height: 480)
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 520))
        window.contentView?.addSubview(view)
        view.widthAnchor.constraint(equalToConstant: 580).isActive = true
        window.contentView?.layoutSubtreeIfNeeded()
        for button in all(NSButton.self, in: view) {
            XCTAssertEqual(button.convert(button.alignmentRect(forFrame: button.bounds), to: view).maxX, 580, accuracy: 1.5, button.title)
        }
    }

    /// A translation can be twice as long as the English text.
    func testLongTextsStayInsideThePage() {
        states[.camera] = .granted
        let view = makeView()
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 900))
        view.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(view)
        NSLayoutConstraint.activate([view.topAnchor.constraint(equalTo: page.topAnchor),
                                     view.leadingAnchor.constraint(equalTo: page.leadingAnchor),
                                     view.widthAnchor.constraint(equalToConstant: 580)])
        window.contentView = page
        let fields = all(NSTextField.self, in: view)
        for field in fields { field.stringValue += " " + field.stringValue }
        for button in all(NSButton.self, in: view) { button.title = "Systemeinstellungen jetzt öffnen" }
        page.layoutSubtreeIfNeeded()
        for control in fields as [NSControl] + all(NSButton.self, in: view) {
            let frame = control.convert(control.bounds, to: view)
            XCTAssertTrue(view.bounds.insetBy(dx: -3, dy: -1).contains(frame), "\(control.stringValue) at \(frame)")
            let needed = control.sizeThatFits(NSSize(width: control.bounds.width, height: .greatestFiniteMagnitude))
            XCTAssertGreaterThanOrEqual(control.bounds.height + 1, needed.height, "cut off: \(control.stringValue)")
        }
        for row in view.arrangedSubviews.compactMap({ $0 as? NSStackView }) {
            let frames = row.arrangedSubviews.map(\.frame)
            for (left, right) in zip(frames, frames.dropFirst()) { XCTAssertLessThanOrEqual(left.maxX, right.minX) }
        }
    }
}
