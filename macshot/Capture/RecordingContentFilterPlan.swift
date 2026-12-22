import CoreGraphics
import Foundation

/// What the user keeps out of recordings (Settings › Recording › Clean
/// recording). A take reads it once, when it starts, so a restarted take
/// follows what is set by then.
nonisolated struct CleanRecordingOptions: Equatable, Sendable {
    static let hidesDesktopItemsKey = "recordingHideDesktopItems"
    static let hidesNotificationsKey = "recordingHideNotifications"
    static let hidesPreviewsAndPinsKey = "recordingHideMacshotWindows"
    static let neverRecordedAppsKey = "recordingExcludedBundleIDs"

    /// Off by default: it changes what a full-screen recording shows.
    var hidesDesktopItems = false
    var hidesNotifications = true
    var hidesPreviewsAndPins = true
    /// Bundle IDs of the apps no recording ever shows or plays.
    var neverRecordedApps: Set<String> = []

    static func stored(in defaults: UserDefaults = .standard) -> CleanRecordingOptions {
        var options = CleanRecordingOptions()
        func setting(_ key: String, or value: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? value }
        options.hidesDesktopItems = setting(hidesDesktopItemsKey, or: options.hidesDesktopItems)
        options.hidesNotifications = setting(hidesNotificationsKey, or: options.hidesNotifications)
        options.hidesPreviewsAndPins = setting(hidesPreviewsAndPinsKey, or: options.hidesPreviewsAndPins)
        options.neverRecordedApps = Set(storedApps(in: defaults))
        return options
    }

    /// The never-record list in the order the user made it.
    static func storedApps(in defaults: UserDefaults = .standard) -> [String] {
        var seen: Set<String> = []
        return (defaults.array(forKey: neverRecordedAppsKey) ?? [])
            .compactMap { $0 as? String }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func store(apps bundleIDs: [String], in defaults: UserDefaults = .standard) {
        defaults.set(bundleIDs, forKey: neverRecordedAppsKey)
    }
}

/// What could be recorded at one moment: the parts of `SCShareableContent`
/// that decide what a take leaves out.
nonisolated struct RecordingContent: Equatable, Sendable {
    nonisolated struct App: Hashable, Sendable {
        let pid: pid_t
        let bundleID: String
    }

    nonisolated struct Window: Equatable, Sendable {
        let id: CGWindowID
        /// Nil for the window server's own windows, such as the menu bar.
        let owner: App?
        let layer: Int
    }

    var apps: Set<App> = []
    var windows: [Window] = []

    /// Adds what was found at another moment, which is newer.
    mutating func add(_ other: RecordingContent) {
        apps.formUnion(other.apps)
        let found = Set(other.windows.map(\.id))
        windows.removeAll { found.contains($0.id) }
        windows += other.windows
    }
}

/// Whether a take may show a window. It answers for any window, also one that
/// opens later in the take, and is the only place that decides it.
nonisolated struct RecordingExclusionRules: Equatable, Sendable {
    var options = CleanRecordingOptions()
    var ownPID: pid_t = getpid()
    /// macshot's own windows that must stay out: its controls and notes,
    /// previews and pins, and the overlays the editor redraws.
    var hiddenWindows: Set<CGWindowID> = []
    /// Overlays that are part of the picture: the camera, clicks and
    /// keystrokes of a take the editor doesn't redraw. They stay whatever
    /// else is left out.
    var keptWindows: Set<CGWindowID> = []
    /// Running processes that belong to a never-recorded app, also those with
    /// a bundle ID of their own (`NeverRecordedApps`).
    var neverRecordedProcesses: Set<pid_t> = []

    private static let finder = "com.apple.finder"
    static let notificationCenter = "com.apple.notificationcenterui"
    /// These draw the wallpaper, the Dock and the menu bar on one macOS or
    /// another. A take without them would lose those, so nothing can name them.
    static let alwaysRecorded: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.wallpaper.agent",
        "com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.MenuBarAgent",
    ]

    func hides(_ window: RecordingContent.Window) -> Bool {
        if keptWindows.contains(window.id) { return false }
        if hiddenWindows.contains(window.id) { return true }
        guard let owner = window.owner else { return false }
        if isNeverRecorded(owner) { return true }
        switch owner.bundleID {
        // Banners and desktop widgets are windows of the same app.
        case Self.notificationCenter: return Self.isOnDesktop(window) ? options.hidesDesktopItems : options.hidesNotifications
        case Self.finder: return Self.isOnDesktop(window) && options.hidesDesktopItems
        default: return false
        }
    }

    /// Whether windows the app opens from now on are hidden too: the take has
    /// to leave out the app then, not only the windows it has.
    func hidesNewWindows(of app: RecordingContent.App) -> Bool {
        isNeverRecorded(app) || (app.bundleID == Self.notificationCenter && options.hidesNotifications)
    }

    func isNeverRecorded(_ app: RecordingContent.App) -> Bool {
        !Self.alwaysRecorded.contains(app.bundleID)
            && (options.neverRecordedApps.contains(app.bundleID) || neverRecordedProcesses.contains(app.pid))
    }

    /// Whether a relaunch of the app in the middle of a take needs a new
    /// filter: the one in place names its old process and windows.
    func concerns(_ app: RecordingContent.App) -> Bool {
        isNeverRecorded(app)
            || (app.bundleID == Self.notificationCenter && (options.hidesNotifications || options.hidesDesktopItems))
            || (app.bundleID == Self.finder && options.hidesDesktopItems)
    }

    /// Above the wallpaper and below every ordinary window: desktop icons and
    /// widgets.
    private static func isOnDesktop(_ window: RecordingContent.Window) -> Bool {
        window.layer > Int(CGWindowLevelForKey(.desktopWindow)) && window.layer < Int(CGWindowLevelForKey(.normalWindow))
    }
}

/// What the ScreenCaptureKit filter of a take has to name so that the take
/// shows what the rules allow. Every filter comes from here: the one a take
/// starts with, and each one that replaces it while the take runs.
nonisolated struct RecordingContentFilterPlan: Equatable, Sendable {
    /// Left out with every window they open and every sound they make. None:
    /// the filter only names windows (`initWithDisplay:excludingWindows:`).
    let excludedApps: Set<RecordingContent.App>
    /// The exceptions, in both directions: hidden windows of recorded apps,
    /// and shown windows of excluded apps.
    let exceptingWindows: Set<CGWindowID>
    /// A window of macshot's that has to stay out wasn't in the content, for
    /// instance because it opened a moment ago. No filter can name it then, so
    /// macshot is left out as a whole, and the exceptions name the windows of
    /// its that may be seen. The next plan can do better.
    let leavesOutMacshotForNow: Bool
    private let ownAppIsExcluded: Bool

    init(content: RecordingContent, rules: RecordingExclusionRules) {
        var excluded = content.apps.filter(rules.hidesNewWindows)
        leavesOutMacshotForNow = !rules.hiddenWindows.isSubset(of: content.windows.map(\.id))
        if leavesOutMacshotForNow {
            excluded.formUnion(content.apps.filter { $0.pid == rules.ownPID })
        }
        excludedApps = excluded
        ownAppIsExcluded = excluded.contains { $0.pid == rules.ownPID }
        exceptingWindows = Set(content.windows.filter { window in
            rules.hides(window) != (window.owner.map(excluded.contains) ?? false)
        }.map(\.id))
    }

    /// Whether a take with this filter shows `window`, as SCStream.h defines
    /// `initWithDisplay:excludingApplications:exceptingWindows:`. It captures
    /// "all windows not owned by the passed in SCRunningApplications. Any
    /// windows that are an exception to the filter will be shown if their
    /// owning application is in the provided list and will not be shown
    /// otherwise."
    func records(_ window: RecordingContent.Window) -> Bool {
        let ownerIsExcluded = window.owner.map(excludedApps.contains) ?? false
        return ownerIsExcluded == exceptingWindows.contains(window.id)
    }

    /// Whether the take leaves out this window of macshot's, also when the
    /// content the plan was made from didn't list it.
    func leavesOut(ownWindow id: CGWindowID) -> Bool {
        ownAppIsExcluded != exceptingWindows.contains(id)
    }
}
