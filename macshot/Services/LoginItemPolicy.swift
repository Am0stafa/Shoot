import Foundation
import ServiceManagement

/// Keeps "Launch at login" true to what macOS will actually do.
///
/// The `launchAtLogin` preference is what the user asked for; the status of
/// `SMAppService.mainApp` is what Background Task Management will do at the
/// next login. The two drift apart: a reinstall signed differently from the
/// copy that registered (the release and a build from source, an ad hoc and a
/// locally signed build) can leave this copy unregistered, and the user can
/// switch macshot off in System Settings > General > Login Items. Settings
/// then said "on" while macshot never started, and every global hotkey was
/// dead after a reboot.
@available(macOS 13.0, *)
enum LoginItemPolicy {

    enum Action: Equatable {
        /// Wanted but not registered for this copy: register it.
        case register
        /// Nothing to do.
        case none
        /// Registered, but macOS waits for the user to allow it in Login
        /// Items. Registering again can't approve it; Settings says so.
        case needsApproval
    }

    /// What to do at launch. Never unregisters: a login item the user turned
    /// on in System Settings while the preference was off is theirs to keep.
    static func action(wants: Bool, status: SMAppService.Status) -> Action {
        guard wants else { return .none }
        switch status {
        case .enabled: return .none
        case .notRegistered, .notFound: return .register
        case .requiresApproval: return .needsApproval
        @unknown default: return .none
        }
    }

    enum Change: Equatable {
        case register
        case unregister
        /// Waiting for approval: only the user can allow it, in Login Items.
        case openLoginItems
        case none
    }

    /// What turning the preference on or off (the Settings checkbox, a
    /// settings import) does to the login item. Unregisters only an item that
    /// exists, so turning it off never fails on one that is already gone.
    static func change(wants: Bool, status: SMAppService.Status) -> Change {
        switch status {
        case .enabled: return wants ? .none : .unregister
        case .requiresApproval: return wants ? .openLoginItems : .unregister
        case .notRegistered, .notFound: return wants ? .register : .none
        @unknown default: return wants ? .register : .none
        }
    }

    /// The Settings checkbox shows what will happen at the next login, not
    /// what was asked for.
    static func isOn(_ status: SMAppService.Status) -> Bool {
        status == .enabled
    }

    /// Only a copy installed in an Applications folder repairs its login item
    /// at launch. A build run from Xcode's DerivedData or a worktree shares
    /// the bundle identifier and preferences, and would otherwise take the
    /// login item over and leave it pointing at a build folder.
    static func mayRegisterAtLaunch(bundleURL: URL) -> Bool {
        bundleURL.standardizedFileURL.deletingLastPathComponent().pathComponents.contains("Applications")
    }

    static func failureMessage(_ error: Error) -> String {
        String(format: L("Launch at login failed: %@"), error.localizedDescription)
    }
}

// MARK: - Applying the policy to this copy

@available(macOS 13.0, *)
extension LoginItemPolicy {

    /// Registers this copy again at launch when the user wants it and it
    /// isn't registered. Throws what SMAppService throws.
    @MainActor static func repairAtLaunch(wants: Bool, bundleURL: URL = Bundle.main.bundleURL) throws {
        // Reading the status asks Background Task Management; skip it when
        // there is nothing to repair.
        guard wants, mayRegisterAtLaunch(bundleURL: bundleURL) else { return }
        let service = SMAppService.mainApp
        guard action(wants: wants, status: service.status) == .register else { return }
        try service.register()
    }

    /// Carries out `change(wants:status:)`. Only a click on the Settings
    /// checkbox opens Login Items; a settings import never does.
    @MainActor static func apply(wants: Bool, opensLoginItems: Bool) throws {
        let service = SMAppService.mainApp
        switch change(wants: wants, status: service.status) {
        case .register: try service.register()
        case .unregister: try service.unregister()
        case .openLoginItems: if opensLoginItems { SMAppService.openSystemSettingsLoginItems() }
        case .none: break
        }
    }
}
