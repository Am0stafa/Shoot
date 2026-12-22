import AppKit
import AVFoundation

/// Reads from this Mac what a `DiagnosticsReport` shows. It asks for no
/// permission and changes nothing.
@MainActor
enum DiagnosticsCollector {
    /// The log service answers in a moment or, on a busy Mac, in seconds. A
    /// report without the log is better than none.
    static func reportText(logWithin seconds: TimeInterval = 10) async -> String {
        var report = current()
        var lines: DiagnosticsReport.OwnLines?
        let inTime = await RecordingEngine.waitAtMost(seconds) {
            lines = await Task.detached(priority: .userInitiated) { () -> DiagnosticsReport.OwnLines in
                do { return .entries(try OwnLog.recent(200)) } catch {
                    return .missing("macOS did not let macshot read its log (\(Log.describe(error)))")
                }
            }.value
        }
        report.log = inTime ? lines ?? report.log : .missing("macOS had not handed over the log after \(Int(seconds)) seconds")
        // Going through 200 lines for every name takes a moment too.
        return await Task.detached(priority: .userInitiated) { [report] in report.text(at: Date()) }.value
    }

    /// Everything but the log.
    static func current(defaults: UserDefaults = .standard) -> DiagnosticsReport {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return DiagnosticsReport(
            app: BuildVariant.displayName,
            version: BuildOrigin.versionText(of: .main),
            signing: BuildOrigin.signing(of: Bundle.main.bundleURL),
            isSandboxed: ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
            launched: RunRecord.shared.launched,
            lastExit: RunRecord.shared.lastExit,
            system: "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion) (\(hardware("kern.osversion") ?? "?"))",
            mac: [hardware("hw.model"), hardware("machdep.cpu.brand_string"),
                  "\(ProcessInfo.processInfo.physicalMemory >> 30) GB"].compactMap { $0 }.joined(separator: ", "),
            displays: NSScreen.screens.map(display),
            permissions: AppPermission.currentStates(),
            shortcuts: HotkeyManager.HotkeySlot.allCases.map { (String(describing: $0), chord(of: $0)) },
            settings: DiagnosticsSettings.lines(read: defaults.object),
            names: deviceNames() + accountNames(defaults))
    }

    private static func display(_ screen: NSScreen) -> DiagnosticsReport.Display {
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        return .init(size: screen.frame.size, scale: Double(screen.backingScaleFactor), refreshRate: screen.maximumFramesPerSecond,
                     isBuiltIn: id.map { CGDisplayIsBuiltin($0) != 0 } ?? false, isMain: id == CGMainDisplayID())
    }

    private static func chord(of slot: HotkeyManager.HotkeySlot) -> String? {
        let hotkey = HotkeyManager.readHotkey(for: slot)
        guard hotkey != (0, 0) else { return nil }
        return HotkeyManager.displayString(for: slot) + (HotkeyManager.shared.failedSlots.contains(slot) ? ", refused by macOS" : "")
    }

    private static func hardware(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    // MARK: - Names that must not come out of the log

    /// People name their headphones and their TV after themselves.
    private static func deviceNames() -> [String] {
        let microphones = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInMicrophone, .externalUnknown], mediaType: .audio, position: .unspecified).devices
        return NSScreen.screens.map(\.localizedName) + (microphones + WebcamOverlay.availableCameras).map(\.localizedName)
    }

    /// The accounts, servers and folders that captures go to.
    static func accountNames(_ defaults: UserDefaults) -> [String] {
        let folders = ["saveDirectory", "recordingSaveDirectory"].compactMap(defaults.string).map { ($0 as NSString).lastPathComponent }
        let accounts = defaults.dictionaryRepresentation().compactMap { key, value -> String? in
            ["gdrive", "googleDrive", "s3", "imgbb"].contains(where: key.hasPrefix) ? value as? String : nil
        }
        // Uploads go to a Drive folder called macshot unless it is changed.
        return (folders + accounts).filter { $0.caseInsensitiveCompare("macshot") != .orderedSame }
    }
}
