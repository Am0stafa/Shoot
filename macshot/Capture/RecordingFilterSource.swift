import CoreGraphics
import ScreenCaptureKit

/// Where a take's exclusions get what could be recorded, and put the filter
/// that leaves things out of it.
@MainActor
protocol RecordingFilterSource: AnyObject {
    /// Everything that could be recorded, or only what is on screen.
    func loadContent(onScreenOnly: Bool) async throws -> RecordingContent
    /// Replaces the filter of the running take.
    func apply(_ plan: RecordingContentFilterPlan) async throws
}

/// ScreenCaptureKit, for a take on one display.
@MainActor
final class ScreenCaptureKitFilterSource: RecordingFilterSource {
    /// The take's stream, once it runs.
    weak var stream: SCStream?

    private let displayID: CGDirectDisplayID
    private var display: SCDisplay?
    /// Everything loaded so far: a plan can still name what was loaded before.
    private var apps: [RecordingContent.App: SCRunningApplication] = [:]
    private var windows: [CGWindowID: SCWindow] = [:]

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
    }

    func loadContent(onScreenOnly: Bool) async throws -> RecordingContent {
        let found = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: onScreenOnly)
        guard let display = found.displays.first(where: { $0.displayID == displayID }) else {
            throw RecordingEngine.RecordingError.noDisplay
        }
        self.display = display
        var content = RecordingContent()
        for app in found.applications + found.windows.compactMap(\.owningApplication) {
            let key = RecordingContent.App(pid: app.processID, bundleID: app.bundleIdentifier)
            apps[key] = app
            content.apps.insert(key)
        }
        for window in found.windows {
            windows[window.windowID] = window
            content.windows.append(RecordingContent.Window(
                id: window.windowID,
                owner: window.owningApplication.map { .init(pid: $0.processID, bundleID: $0.bundleIdentifier) },
                layer: window.windowLayer))
        }
        return content
    }

    func apply(_ plan: RecordingContentFilterPlan) async throws {
        guard let stream else { return }
        try await stream.updateContentFilter(filter(for: plan))
    }

    /// The only place that turns a plan into a filter.
    func filter(for plan: RecordingContentFilterPlan) throws -> SCContentFilter {
        let excludedApps = plan.excludedApps.compactMap { apps[$0] }
        let exceptions = plan.exceptingWindows.compactMap { windows[$0] }
        // Leaving a name out of the filter would record what it stands for.
        guard let display, excludedApps.count == plan.excludedApps.count,
              exceptions.count == plan.exceptingWindows.count else { throw RecordingEngine.RecordingError.noDisplay }
        return excludedApps.isEmpty
            ? SCContentFilter(display: display, excludingWindows: exceptions)
            : SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: exceptions)
    }
}
