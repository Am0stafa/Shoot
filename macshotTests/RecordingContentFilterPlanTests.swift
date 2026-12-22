import CoreGraphics
import XCTest

/// What a take shows and what it leaves out, on a desktop laid out like a
/// real one. `RecordingContentFilterPlan.records` is the rule SCStream.h gives
/// for the filter, so every test here says what would be in the video.
final class RecordingContentFilterPlanTests: XCTestCase {
    private typealias App = RecordingContent.App
    private typealias Window = RecordingContent.Window

    private let macshot = App(pid: 100, bundleID: "com.example.macshot")
    private let finder = App(pid: 200, bundleID: "com.apple.finder")
    private let notificationCenter = App(pid: 300, bundleID: "com.apple.notificationcenterui")
    private let dock = App(pid: 400, bundleID: "com.apple.dock")
    private let windowManager = App(pid: 500, bundleID: "com.apple.WindowManager")
    private let chat = App(pid: 600, bundleID: "com.example.chat")
    private let browser = App(pid: 700, bundleID: "com.example.browser")

    /// The layers the window server reports, on macOS 27 as on earlier ones.
    private let wallpaperLayer = -2_147_483_624
    private let iconLayer = -2_147_483_603

    private lazy var desktop: KeyValuePairs<String, Window> = [
        "wallpaper": Window(id: 1, owner: windowManager, layer: wallpaperLayer),
        "wallpaper drawn by the Dock": Window(id: 2, owner: dock, layer: wallpaperLayer),
        "Dock": Window(id: 3, owner: dock, layer: 20),
        "menu bar": Window(id: 4, owner: nil, layer: 24),
        "desktop icons": Window(id: 5, owner: finder, layer: iconLayer),
        "Finder window": Window(id: 6, owner: finder, layer: 0),
        "widget": Window(id: 7, owner: notificationCenter, layer: iconLayer + 1),
        "banner": Window(id: 8, owner: notificationCenter, layer: 23),
        "chat": Window(id: 9, owner: chat, layer: 0),
        "browser": Window(id: 10, owner: browser, layer: 0),
        "recording bar": Window(id: 11, owner: macshot, layer: 27),
        "pin": Window(id: 12, owner: macshot, layer: 3),
        "camera bubble": Window(id: 13, owner: macshot, layer: 258),
        "macshot editor": Window(id: 14, owner: macshot, layer: 0),
    ]
    private var content: RecordingContent {
        RecordingContent(apps: [macshot, finder, notificationCenter, dock, windowManager, chat, browser],
                         windows: desktop.map(\.value))
    }

    private func rules(_ options: CleanRecordingOptions = CleanRecordingOptions(), hidden: Set<CGWindowID> = [11, 12],
                       kept: Set<CGWindowID> = [13], processes: Set<pid_t> = []) -> RecordingExclusionRules {
        RecordingExclusionRules(options: options, ownPID: macshot.pid, hiddenWindows: hidden, keptWindows: kept,
                                neverRecordedProcesses: processes)
    }

    /// What of the desktop is not in a take with these rules.
    private func missing(_ rules: RecordingExclusionRules, in content: RecordingContent? = nil) -> Set<String> {
        let plan = RecordingContentFilterPlan(content: content ?? self.content, rules: rules)
        return Set(desktop.filter { !plan.records($0.value) }.map(\.key))
    }

    private func options(icons: Bool = false, notifications: Bool = false, never: Set<String> = []) -> CleanRecordingOptions {
        CleanRecordingOptions(hidesDesktopItems: icons, hidesNotifications: notifications, neverRecordedApps: never)
    }

    // MARK: - Each option

    func testWithEverythingOffOnlyMacshotsOwnControlsAreMissing() {
        let off = rules(options())
        XCTAssertEqual(missing(off), ["recording bar", "pin"])
        XCTAssertTrue(RecordingContentFilterPlan(content: content, rules: off).excludedApps.isEmpty,
                      "the filter macshot has always used, which names windows only")
    }

    /// Banners and widgets are windows of the same app: either can go without
    /// the other.
    func testBannersAndWidgetsAreHiddenIndependently() {
        XCTAssertEqual(missing(rules(options(notifications: true))), ["recording bar", "pin", "banner"])
        XCTAssertEqual(missing(rules(options(icons: true))), ["recording bar", "pin", "desktop icons", "widget"])
        XCTAssertEqual(missing(rules(options(icons: true, notifications: true))),
                       ["recording bar", "pin", "desktop icons", "widget", "banner"])
    }

    func testANeverRecordedAppIsMissingAsAWhole() {
        XCTAssertEqual(missing(rules(options(never: [chat.bundleID]))), ["recording bar", "pin", "chat"])
        XCTAssertEqual(missing(rules(options(never: [finder.bundleID]))),
                       ["recording bar", "pin", "Finder window", "desktop icons"], "Finder draws the icons")
        XCTAssertEqual(missing(rules(options(never: [notificationCenter.bundleID]))), ["recording bar", "pin", "widget", "banner"])
    }

    /// A password manager's menu bar item can be an app of its own.
    func testAHelperOfANeverRecordedAppIsMissingToo() {
        XCTAssertEqual(missing(rules(options(never: ["com.example.vault"]), processes: [chat.pid])),
                       ["recording bar", "pin", "chat"])
    }

    // MARK: - What a take never loses

    func testTheDockTheWallpaperAndTheMenuBarAreAlwaysRecorded() {
        let everything = options(icons: true, notifications: true,
                                 never: Set(content.apps.map(\.bundleID)).union(RecordingExclusionRules.alwaysRecorded))
        let missing = missing(rules(everything, processes: [dock.pid, windowManager.pid]))
        for name in ["wallpaper", "wallpaper drawn by the Dock", "Dock", "menu bar"] {
            XCTAssertFalse(missing.contains(name), name)
        }
        XCTAssertTrue(missing.isSuperset(of: ["chat", "browser", "Finder window"]))
    }

    /// The camera, clicks and keystrokes of a take that isn't editable are
    /// part of its picture, even when macshot is on the list itself.
    func testOverlaysInThePictureStayWhateverIsHidden() {
        let listed = options(notifications: true, never: [macshot.bundleID])
        XCTAssertEqual(missing(rules(listed)), ["recording bar", "pin", "macshot editor", "banner"])
        XCTAssertFalse(missing(rules(listed, hidden: [11, 12, 13])).contains("camera bubble"))
        XCTAssertTrue(missing(rules(hidden: [11, 12, 13], kept: [])).contains("camera bubble"),
                      "an editable take keeps the camera in a file of its own")
    }

    // MARK: - The filter

    /// The two directions of `exceptingWindows`: named windows of excluded
    /// apps are shown, named windows of all others are hidden.
    func testExceptionsHideWindowsOfRecordedAppsAndShowWindowsOfExcludedOnes() {
        let plan = RecordingContentFilterPlan(content: content, rules: rules(options(notifications: true)))
        XCTAssertEqual(plan.excludedApps, [notificationCenter])
        XCTAssertEqual(plan.exceptingWindows, [11, 12, 7])
        XCTAssertTrue(plan.records(Window(id: 7, owner: notificationCenter, layer: iconLayer)), "excluded app, named: shown")
        XCTAssertFalse(plan.records(Window(id: 8, owner: notificationCenter, layer: 23)), "excluded app: hidden")
        XCTAssertFalse(plan.records(Window(id: 11, owner: macshot, layer: 27)), "recorded app, named: hidden")
        XCTAssertTrue(plan.records(Window(id: 14, owner: macshot, layer: 0)), "recorded app: shown")
        XCTAssertTrue(plan.records(Window(id: 4, owner: nil, layer: 24)))
    }

    /// Whatever is set, the filter shows a window exactly when the rules do.
    func testTheFilterAlwaysAgreesWithTheRules() {
        let lists: [Set<String>] = [[], [chat.bundleID], [macshot.bundleID], [finder.bundleID, notificationCenter.bundleID],
                                    [dock.bundleID], ["com.example.not-running"]]
        for icons in [false, true] {
            for notifications in [false, true] {
                for list in lists {
                    for hidden: Set<CGWindowID> in [[], [11], [11, 12], [11, 12, 13], [11, 999]] {
                        let rules = rules(options(icons: icons, notifications: notifications, never: list), hidden: hidden)
                        let plan = RecordingContentFilterPlan(content: content, rules: rules)
                        for (name, window) in desktop {
                            XCTAssertEqual(plan.records(window), !rules.hides(window), "\(name) with \(rules)")
                        }
                    }
                }
            }
        }
    }

    /// Nobody has to notice a banner or a chat window that opens in the
    /// middle of a take.
    func testWindowsThatOpenLaterFollowTheirApp() {
        let plan = RecordingContentFilterPlan(content: content,
                                              rules: rules(options(notifications: true, never: [chat.bundleID])))
        XCTAssertFalse(plan.records(Window(id: 501, owner: chat, layer: 0)))
        XCTAssertFalse(plan.records(Window(id: 502, owner: notificationCenter, layer: 23)))
        XCTAssertTrue(plan.records(Window(id: 503, owner: browser, layer: 0)))
        XCTAssertTrue(plan.records(Window(id: 504, owner: macshot, layer: 101)), "a menu of macshot's own editor")
    }

    /// ScreenCaptureKit may not list a window that has just opened. It must
    /// not be in the video for that, and the rest of macshot must not vanish.
    func testAnUnlistedWindowOfMacshotsStaysOutToo() {
        let notes = Window(id: 42, owner: macshot, layer: 27)
        let rules = rules(options(), hidden: [11, 12, notes.id])
        let plan = RecordingContentFilterPlan(content: content, rules: rules)
        XCTAssertFalse(plan.records(notes))
        XCTAssertTrue(plan.leavesOut(ownWindow: notes.id))
        XCTAssertEqual(missing(rules), ["recording bar", "pin"], "the editor and the camera are still there")

        var listed = content
        listed.windows.append(notes)
        let next = RecordingContentFilterPlan(content: listed, rules: rules)
        XCTAssertFalse(next.records(notes))
        XCTAssertTrue(next.leavesOut(ownWindow: notes.id))
        XCTAssertFalse(next.leavesOut(ownWindow: 14))
        XCTAssertTrue(next.excludedApps.isEmpty, "macshot is recorded again as soon as the window can be named")
    }

    /// A relaunched app has a new process and new windows, which the filter
    /// in place doesn't know.
    func testRelaunchesThatNeedANewFilter() {
        func concerned(_ options: CleanRecordingOptions) -> Set<String> {
            Set(content.apps.filter(rules(options).concerns).map(\.bundleID))
        }
        XCTAssertEqual(concerned(options()), [])
        XCTAssertEqual(concerned(options(notifications: true)), [notificationCenter.bundleID])
        XCTAssertEqual(concerned(options(icons: true)), [notificationCenter.bundleID, finder.bundleID])
        XCTAssertEqual(concerned(options(never: [chat.bundleID, dock.bundleID])), [chat.bundleID])
    }

    // MARK: - Settings

    func testDefaults() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "clean-recording")
        defer { ScratchDefaults.discard(name) }
        let options = CleanRecordingOptions.stored(in: defaults)
        XCTAssertFalse(options.hidesDesktopItems, "it changes what a full-screen recording shows")
        XCTAssertTrue(options.hidesNotifications)
        XCTAssertTrue(options.hidesPreviewsAndPins)
        XCTAssertEqual(options.neverRecordedApps, [])
    }

    func testStoredSettingsAreReadLeniently() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "clean-recording")
        defer { ScratchDefaults.discard(name) }
        defaults.set(true, forKey: "recordingHideDesktopItems")
        defaults.set(false, forKey: "recordingHideNotifications")
        defaults.set("maybe", forKey: "recordingHideMacshotWindows")
        defaults.set(["b.app", 7, "", "a.app", "b.app"] as [Any], forKey: "recordingExcludedBundleIDs")
        let options = CleanRecordingOptions.stored(in: defaults)
        XCTAssertTrue(options.hidesDesktopItems)
        XCTAssertFalse(options.hidesNotifications)
        XCTAssertTrue(options.hidesPreviewsAndPins, "an unreadable value is the default")
        XCTAssertEqual(CleanRecordingOptions.storedApps(in: defaults), ["b.app", "a.app"])
        XCTAssertEqual(options.neverRecordedApps, ["a.app", "b.app"])
    }
}
