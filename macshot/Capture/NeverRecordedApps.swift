import AppKit

/// Which running processes belong to the apps the user keeps out of every
/// recording.
nonisolated struct NeverRecordedApps: Equatable, Sendable {
    nonisolated struct Process: Equatable, Sendable {
        let pid: pid_t
        var bundleID: String?
        var name: String
        /// Where its bundle is.
        var path: String?
        /// It has no Dock icon, but can have windows: a menu bar item's popover.
        var isAccessory = false
    }

    nonisolated struct Match: Equatable, Sendable {
        let pid: pid_t
        /// The app on the list, also for one of its helpers.
        let appName: String
        let isHelper: Bool
    }

    private let bundleIDs: Set<String>
    /// Where the apps on the list are installed, with their names.
    private let installed: [String: String]

    init(bundleIDs: Set<String>, installed: [String: String]) {
        self.bundleIDs = bundleIDs.subtracting(RecordingExclusionRules.alwaysRecorded)
        self.installed = installed
    }

    @MainActor
    init(bundleIDs: Set<String>) {
        let urls = bundleIDs.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        self.init(bundleIDs: bundleIDs, installed: Dictionary(urls.map { ($0.path, Self.name(ofAppAt: $0)) }) { name, _ in name })
    }

    /// An app without a Dock icon inside a listed app's bundle belongs to it:
    /// a password manager's menu bar item can be an app of its own, with an ID
    /// of its own. One with a Dock icon is another app to the user (the iOS
    /// Simulator is inside Xcode) and has to be on the list itself.
    func matches(in running: [Process]) -> [Match] {
        guard !bundleIDs.isEmpty else { return [] }
        func isListed(_ process: Process) -> Bool { process.bundleID.map(bundleIDs.contains) ?? false }
        var folders = installed
        for process in running where isListed(process) {
            if let path = process.path { folders[path] = process.name }
        }
        return running.compactMap { process in
            if isListed(process) { return Match(pid: process.pid, appName: process.name, isHelper: false) }
            guard process.isAccessory, let path = process.path,
                  let app = folders.first(where: { path.hasPrefix($0.key + "/") }) else { return nil }
            return Match(pid: process.pid, appName: app.value, isHelper: true)
        }
    }

    static func names(of matches: [Match]) -> [String] {
        Set(matches.map(\.appName)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// What an app on disk is listed as. Nil if no recording could leave it
    /// out: nothing else names it, or every recording needs it.
    static func bundleID(ofAppAt url: URL) -> String? {
        guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty,
              !RecordingExclusionRules.alwaysRecorded.contains(id) else { return nil }
        return id
    }

    /// The name an app has in Finder, without its extension.
    static func name(ofAppAt url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path) as NSString
        return name.pathExtension.lowercased() == "app" ? name.deletingPathExtension : name as String
    }

    @MainActor
    static func runningProcesses() -> [Process] { NSWorkspace.shared.runningApplications.map(Process.init(_:)) }

    /// The app in front. What is typed goes there.
    @MainActor
    static func frontProcess() -> Process? { NSWorkspace.shared.frontmostApplication.map(Process.init(_:)) }
}

extension NeverRecordedApps.Process {
    nonisolated init(_ app: NSRunningApplication) {
        self.init(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                  name: app.localizedName ?? app.bundleIdentifier ?? "", path: app.bundleURL?.path,
                  isAccessory: app.activationPolicy == .accessory)
    }
}
