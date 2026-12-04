import Cocoa

/// Installed as main.swift only in the launcher's private source copy
/// (scripts/probe-dock-presence.sh). Drives real image editor windows
/// through the cases the Dock rule (DockPresence) exists for: a capture
/// ending while an open editor isn't on screen, another editor opening while
/// macshot is out of the Dock, and last a minimized editor (when this session
/// minimizes windows on request). At each checkpoint it pauses while the
/// launcher asks scripts/build-local.sh's own open_window_state, through
/// lsappinfo, what it sees.
///
/// The real AppDelegate is created only to call returnFocusIfNeeded() (what
/// every capture end calls) and applicationShouldHandleReopen (a Dock
/// click). It never becomes the app's delegate, so none of its startup runs:
/// no status item, hotkeys, updater or permission prompts.
@MainActor
final class DockPresenceProbe: NSObject, NSApplicationDelegate {
    private let macshot = AppDelegate()
    private var failures = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set(false, forKey: "beautifyEnabled")
        UserDefaults.standard.set(0, forKey: "historySize")
        Task { @MainActor in
            await run()
            log("DONE failures=\(failures)")
            exit(failures == 0 ? 0 : 1)
        }
    }

    private func run() async {
        await checkpoint("launched", expect: "none")

        // An editor that is open but off screen (macshot hidden, say) still
        // holds its capture, so macshot must stay in the Dock.
        guard let first = await openEditor() else { return fail("the first editor did not open") }
        check(NSApp.activationPolicy() == .regular, "an open editor puts macshot in the Dock")
        await checkpoint("editor-open", expect: "open")
        first.orderOut(nil)
        await pause(0.3)
        macshot.returnFocusIfNeeded()  // what the end of every capture does
        await pause(1)
        check(NSApp.activationPolicy() == .regular, "an open editor whose window is off screen keeps macshot in the Dock")
        await checkpoint("editor-off-screen-after-a-capture", expect: "open")

        // An older build could be out of the Dock here; an editor that opens
        // puts macshot back, whatever else is open.
        NSApp.setActivationPolicy(.accessory)
        await pause(0.5)
        guard let second = await openEditor() else { return fail("the second editor did not open") }
        check(NSApp.activationPolicy() == .regular, "a second editor puts macshot back in the Dock")
        await checkpoint("second-editor", expect: "open")
        second.performClose(nil)
        await waitUntil { !second.isVisible }
        macshot.returnFocusIfNeeded()  // the editor's own close calls this on the real delegate
        await pause(1)
        check(NSApp.activationPolicy() == .regular, "closing one editor keeps macshot in the Dock for the other")
        await checkpoint("one-editor-left", expect: "open")

        first.makeKeyAndOrderFront(nil)
        first.performClose(nil)
        await waitUntil { !first.isVisible }
        macshot.returnFocusIfNeeded()
        await pause(1)
        check(NSApp.activationPolicy() == .accessory, "with every editor closed, macshot leaves the Dock")
        await checkpoint("all-closed", expect: "none")

        await minimizedEditor()
    }

    /// Last, because it needs a session that minimizes a window on request:
    /// with Stage Manager on, or for an app macOS didn't bring forward, the
    /// request can stay pending.
    private func minimizedEditor() async {
        guard let editor = await openEditor() else { return fail("the editor to minimize did not open") }
        editor.miniaturize(nil)
        await waitUntil { editor.isMiniaturized }
        guard editor.isMiniaturized else {
            log("SKIP: this session didn't minimize the editor (\(sessionDescription())); minimized-editor checks not run")
            return
        }
        check(!editor.isVisible, "a minimized editor is not visible, so counting visible windows alone misses it")
        macshot.returnFocusIfNeeded()
        await pause(1)
        check(NSApp.activationPolicy() == .regular, "a minimized editor keeps macshot in the Dock after a capture ends")
        await checkpoint("minimized-editor-after-a-capture", expect: "open")

        _ = macshot.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        await waitUntil { !editor.isMiniaturized && editor.isVisible }
        check(editor.isVisible && !editor.isMiniaturized, "a Dock click brings the minimized editor back")
        check(NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.allSatisfy { $0 === editor },
              "instead of opening Settings")

        editor.performClose(nil)
        await waitUntil { !editor.isVisible }
        macshot.returnFocusIfNeeded()
        await pause(1)
        check(NSApp.activationPolicy() == .accessory, "with that editor closed too, macshot leaves the Dock again")
        await checkpoint("minimized-editor-closed", expect: "none")
    }

    // MARK: - Helpers

    /// Minimizing needs the Dock and a console session: a locked screen or a
    /// sleeping display can leave a window unminimized.
    private func sessionDescription() -> String {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        let onConsole = session[kCGSessionOnConsoleKey as String] as? Bool ?? false
        return "screenLocked=\(locked), onConsole=\(onConsole), displayAsleep=\(CGDisplayIsAsleep(CGMainDisplayID()) != 0)"
    }

    private func openEditor() async -> NSWindow? {
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        DetachedEditorWindowController.open(image: makeImage())
        await pause(0.8)
        return NSApp.windows.first {
            !before.contains(ObjectIdentifier($0)) && $0.title.hasPrefix("macshot Editor") && $0.isVisible
        }
    }

    /// Pauses while the launcher reads what build-local.sh sees: "open",
    /// "unknown", or "none" for nothing.
    private func checkpoint(_ name: String, expect: String) async {
        await pause(0.5)
        log("CHECKPOINT \(name) \(expect)")
        await pause(2.5)
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await pause(0.1) }
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func check(_ condition: Bool, _ description: String) {
        if condition { log("PASS: \(description)") } else { fail(description) }
    }

    private func fail(_ description: String) {
        failures += 1
        log("FAIL: \(description)")
    }

    private func log(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private func makeImage() -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 640 * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.10, green: 0.17, blue: 0.28, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
        context.setFillColor(CGColor(srgbRed: 0.95, green: 0.6, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 160, y: 100, width: 320, height: 200))
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: 640, height: 400))
    }
}

let probeApplication = NSApplication.shared
let probeDelegate: DockPresenceProbe
if #available(macOS 14.0, *) {
    probeDelegate = MainActor.assumeIsolated { DockPresenceProbe() }
} else {
    fatalError("The Dock presence probe requires macOS 14 or later.")
}
probeApplication.delegate = probeDelegate
// No setActivationPolicy here: the probe starts as macshot does, a menu bar
// app (LSUIElement) that is out of the Dock.
probeApplication.run()
withExtendedLifetime(probeDelegate) {}
