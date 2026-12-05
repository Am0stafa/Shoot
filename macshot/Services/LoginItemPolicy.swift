import Foundation
import Security
import ServiceManagement

/// Keeps "Launch at login" true to what the user chose, in macshot and in
/// System Settings.
///
/// The `launchAtLogin` preference is what the user wants, and the Settings
/// checkbox shows it. The status of `SMAppService.mainApp` is what Background
/// Task Management will do at the next login. The two drift apart:
/// - A reinstall signed differently from the copy that registered (the
///   release and a build from source, two ad hoc builds) can leave this copy
///   unregistered. Settings then said "on" while macshot never started, and
///   every global hotkey was dead after a reboot. An installed copy registers
///   itself again at launch.
/// - The user can remove macshot in System Settings > General > Login Items,
///   or add it there. That is their choice: the preference follows it, and
///   the launch repair must not undo it.
///
/// Telling a reinstall from a removal takes a record of the copy last seen
/// registered (`registeredCopyKey`): the same copy found unregistered was
/// removed by the user; a different copy is a reinstall.
@available(macOS 13.0, *)
enum LoginItemPolicy {

    static let wantsKey = "launchAtLogin"
    /// `Copy.identity` of the copy last seen registered. Machine-specific, so
    /// settings export leaves it out.
    static let registeredCopyKey = "launchAtLoginRegisteredCopy"

    /// This copy of macshot, as far as its login item goes.
    struct Copy: Equatable {
        /// Bundle path plus code signature (see `signature(of:)`).
        let identity: String
        /// Installed in an Applications folder (`mayRegisterAtLaunch`).
        let isInstalled: Bool
    }

    /// What is stored: what the user wants, and the copy last seen registered.
    struct State: Equatable {
        var wants: Bool
        var registeredCopy: String?
    }

    /// Brings the stored state in line with what the user did in System
    /// Settings, given this copy's login item status. Runs at launch and
    /// whenever Settings shows the checkbox.
    static func reconcile(_ state: State, status: SMAppService.Status, copy: Copy) -> State {
        var state = state
        switch status {
        case .enabled, .requiresApproval:
            // Opening at login is what the user wants: they may have added
            // macshot in System Settings.
            if status == .enabled { state.wants = true }
            // Only an installed copy speaks for the login item: a build run
            // from DerivedData shares the preferences, and macOS may report
            // the installed copy's item for it.
            if copy.isInstalled { state.registeredCopy = copy.identity }
        case .notRegistered, .notFound:
            // macOS keeps the login item of a copy that hasn't changed, so
            // this copy losing its own item means the user removed it.
            if state.wants, copy.isInstalled, state.registeredCopy == copy.identity {
                state.wants = false
                state.registeredCopy = nil
            }
        @unknown default:
            break
        }
        return state
    }

    enum Action: Equatable {
        /// Wanted, and this copy (a reinstall) isn't registered: register it.
        case register
        /// Nothing to do.
        case none
        /// Registered, but macOS waits for the user to allow it in Login
        /// Items. Registering again can't approve it; Settings says so.
        case needsApproval
    }

    /// What to do at launch, after `reconcile`. Never unregisters: a login
    /// item the user turned on in System Settings is theirs to keep. Registers
    /// only an installed copy other than the one last registered, so a login
    /// item the user removed stays removed.
    static func action(_ state: State, status: SMAppService.Status, copy: Copy) -> Action {
        guard state.wants else { return .none }
        switch status {
        case .enabled: return .none
        case .notRegistered, .notFound:
            return copy.isInstalled && state.registeredCopy != copy.identity ? .register : .none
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

    enum Note: Equatable {
        /// Registered, but macOS waits for the user to allow it.
        case needsApproval
        /// Not in Login Items: registering this copy failed, or it runs from
        /// outside an Applications folder and never registers itself.
        case notInLoginItems

        var message: String {
            switch self {
            case .needsApproval: return L("Allow macshot in Login Items so it opens at login.")
            case .notInLoginItems: return L("macshot isn't in Login Items, so it won't open at login.")
            }
        }
    }

    struct Presentation: Equatable {
        let isOn: Bool
        let note: Note?
    }

    /// The Settings checkbox shows what the user wants, so a click always
    /// turns that on or off; a note says when macOS won't do it.
    static func presentation(wants: Bool, status: SMAppService.Status) -> Presentation {
        guard wants else { return Presentation(isOn: false, note: nil) }
        switch status {
        case .enabled: return Presentation(isOn: true, note: nil)
        case .requiresApproval: return Presentation(isOn: true, note: .needsApproval)
        case .notRegistered, .notFound: return Presentation(isOn: true, note: .notInLoginItems)
        @unknown default: return Presentation(isOn: true, note: nil)
        }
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

    // MARK: - Telling copies apart

    static func copyIdentity(bundleURL: URL, signature: String) -> String {
        bundleURL.standardizedFileURL.path + "|" + signature
    }

    /// What tells two builds at the same path apart the way Background Task
    /// Management does. A Developer ID build is its team: updates keep its
    /// login item. Any other build is its code hash, which changes with every
    /// build, as macOS may drop the login item of an ad hoc or self-signed
    /// rebuild. Nil when the bundle isn't signed.
    nonisolated static func signature(of bundleURL: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let info = information as? [String: Any] else { return nil }
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
            return "team:" + team
        }
        if let hash = info[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty {
            return "cdhash:" + hash.map { String(format: "%02x", $0) }.joined()
        }
        return nil
    }

    /// The copy at `bundleURL`. An unsigned bundle falls back to its version.
    static func copy(at bundleURL: URL) -> Copy {
        let info = Bundle(url: bundleURL)?.infoDictionary
        let version = "version:" + (info?["CFBundleShortVersionString"] as? String ?? "")
            + "(" + (info?["CFBundleVersion"] as? String ?? "") + ")"
        return Copy(identity: copyIdentity(bundleURL: bundleURL, signature: signature(of: bundleURL) ?? version),
                    isInstalled: mayRegisterAtLaunch(bundleURL: bundleURL))
    }

    /// The running copy, read once.
    static let currentCopy = copy(at: Bundle.main.bundleURL)
}

// MARK: - Applying the policy to this copy

@available(macOS 13.0, *)
extension LoginItemPolicy {

    static func storedState(_ defaults: UserDefaults) -> State {
        State(wants: defaults.bool(forKey: wantsKey), registeredCopy: defaults.string(forKey: registeredCopyKey))
    }

    static func store(_ state: State, in defaults: UserDefaults) {
        if defaults.bool(forKey: wantsKey) != state.wants { defaults.set(state.wants, forKey: wantsKey) }
        guard defaults.string(forKey: registeredCopyKey) != state.registeredCopy else { return }
        if let copy = state.registeredCopy {
            defaults.set(copy, forKey: registeredCopyKey)
        } else {
            defaults.removeObject(forKey: registeredCopyKey)
        }
    }

    /// At launch: follow what the user did in System Settings, and register
    /// this copy again after a reinstall. Throws what SMAppService throws.
    static func reconcileAtLaunch(defaults: UserDefaults = .standard, copy: Copy? = nil) throws {
        // Reading the status asks Background Task Management; skip it when
        // there is nothing to repair. Settings reconciles when it is shown.
        guard defaults.bool(forKey: wantsKey) else { return }
        let copy = copy ?? currentCopy
        guard copy.isInstalled else { return }
        let service = SMAppService.mainApp
        let status = service.status
        let state = reconcile(storedState(defaults), status: status, copy: copy)
        store(state, in: defaults)
        guard action(state, status: status, copy: copy) == .register else { return }
        try service.register()
        store(State(wants: true, registeredCopy: copy.identity), in: defaults)
    }

    /// When macshot quits: follow a removal the user made in System Settings
    /// while this copy ran, so it is recorded before this copy goes. The next
    /// copy may be signed differently (every build from source without a
    /// Team ID is), and would otherwise take the missing item for a
    /// reinstall's and add it back. Never registers or unregisters.
    static func reconcileBeforeQuit(defaults: UserDefaults = .standard, copy: Copy? = nil,
                                    status: SMAppService.Status? = nil, now: Date = Date()) {
        guard defaults.bool(forKey: wantsKey) else { return }
        let copy = copy ?? currentCopy
        guard copy.isInstalled else { return }
        // Right after the user's own click a status read may not have caught
        // up yet, and must not undo it (see `currentPresentation`).
        if let lastUserChange, now.timeIntervalSince(lastUserChange) < 10 { return }
        let status = status ?? SMAppService.mainApp.status
        store(reconcile(storedState(defaults), status: status, copy: copy), in: defaults)
    }

    /// When the user last registered or unregistered the item (`apply`).
    private(set) static var lastUserChange: Date?

    /// What the Settings checkbox shows now. `reconciling` first brings the
    /// preference in line with System Settings. Skip it right after the
    /// user's own successful click, which already decided: a status read
    /// that hasn't caught up must not undo it.
    static func currentPresentation(reconciling: Bool, defaults: UserDefaults = .standard,
                                    copy: Copy = currentCopy) -> Presentation {
        let status = SMAppService.mainApp.status
        var state = storedState(defaults)
        if reconciling {
            state = reconcile(state, status: status, copy: copy)
            store(state, in: defaults)
        }
        return presentation(wants: state.wants, status: status)
    }

    /// Carries out `change(wants:status:)` once the preference is set (the
    /// Settings checkbox, a settings import). Only a click on the checkbox
    /// opens Login Items; a settings import never does.
    static func apply(wants: Bool, opensLoginItems: Bool, defaults: UserDefaults = .standard,
                      copy: Copy = currentCopy) throws {
        let service = SMAppService.mainApp
        switch change(wants: wants, status: service.status) {
        case .register:
            try service.register()
            lastUserChange = Date()
            defaults.set(copy.identity, forKey: registeredCopyKey)
        case .unregister:
            try service.unregister()
            lastUserChange = Date()
            defaults.removeObject(forKey: registeredCopyKey)
        case .openLoginItems:
            if opensLoginItems { SMAppService.openSystemSettingsLoginItems() }
        case .none:
            break
        }
    }
}
