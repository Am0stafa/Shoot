import AVFoundation
import Cocoa

/// Installed as main.swift only in the launcher's private source copy.
/// Drives the launch notice for recovered recordings with the real code: the
/// scan over a fixture recording library in the probe's own container,
/// `RecoveredRecordingsNotice` and its toast. Checks the layout in every
/// language, that hiding takes the notice off screen (so no capture can
/// contain it) and pauses its countdown, that an unanswered notice leaves on
/// its own and stays on offer, and that answering it retires its takes and
/// Open opens the newest in the video editor. Renders only the probe's own
/// windows to PNGs; never captures the screen and never opens Finder.
@MainActor
final class RecoveredRecordingsProbe: NSObject, NSApplicationDelegate {
    /// Inside the sandbox container, so the probe runs with the shipping entitlements.
    private let output: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recovered-recordings-probe", isDirectory: true)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private let library = RecordingSessionStore.rootURL
    private var failures = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        LanguageManager.shared.currentLanguage = "en"
        log("OUTPUT \(output.path)")
        log("LIBRARY \(library.path)")
        // Window animations stall while every display sleeps; the notice uses
        // none, so the probe runs the same either way.
        log("DISPLAY \(CGDisplayIsAsleep(CGMainDisplayID()) == 0 ? "awake" : "asleep")")
        Task { @MainActor in
            do { try await run() } catch { fail("probe error: \(error)") }
            LanguageManager.shared.currentLanguage = "system"
            try? FileManager.default.removeItem(at: library)
            log("DONE failures=\(failures)")
            // Not NSApp.terminate: a stalled window animation (display
            // asleep) would keep termination waiting.
            exit(failures == 0 ? 0 : 1)
        }
    }

    // MARK: - Scenarios

    private func run() async throws {
        // Baseline: the window server drops an ordered-out panel from its
        // screen list, so the list can show what a capture would contain.
        let plain = NSPanel(contentRect: NSRect(x: 120, y: 120, width: 120, height: 60),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        plain.isReleasedWhenClosed = false
        plain.level = .floating
        plain.orderFrontRegardless()
        await pause(0.3)
        let plainListed = isOnScreen(plain)
        plain.orderOut(nil)
        await pause(0.3)
        check(plainListed && !isOnScreen(plain), "baseline: a panel leaves the screen list once ordered out")
        plain.close()

        try? FileManager.default.removeItem(at: library)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let now = Date()
        let oldest = try await session("Oldest", status: "recording", createdAt: now.addingTimeInterval(-3600), seconds: 2)
        let quit = try await session("Quit", status: "undelivered", createdAt: now.addingTimeInterval(-1800), seconds: 2,
                                     error: "The recording encoder did not finish writing in time.")
        let newest = try await session("Newest", status: "recording", createdAt: now.addingTimeInterval(-600), seconds: 3)
        let unplayable = try await session("Unplayable", status: "recording", createdAt: now.addingTimeInterval(-300), seconds: 0)
        let offered = [oldest, quit, newest]

        // The launch path: scan off the main thread, then the notice.
        RecoveredRecordingsNotice.offer(createdBefore: Date(), afterExitOf: [])
        guard let panel = await waitForPanel() else { return fail("the launch scan showed no notice") }
        await pause(0.6)
        check(statuses(offered) == ["undelivered", "undelivered", "undelivered"], "offered takes stay on offer: \(statuses(offered))")
        check(statuses([unplayable]) == ["interrupted"], "a take that does not play is retired, not offered")
        let takes = await RecordingRecovery.scan(createdBefore: Date())
        check(takes.map(\.directoryURL.lastPathComponent) == [newest, quit, oldest].map(\.lastPathComponent),
              "an unanswered notice is offered again, newest first")
        check(label(of: panel) == RecoveredRecordingsNotice.message(for: takes), "the notice names the count and the newest date")
        checkLayout("en, three takes")
        snap(panel, "01-three-takes-en")

        // Hidden while macshot captures: off screen, countdown paused.
        check(isOnScreen(panel), "the notice is on the window server's screen list")
        RecoveredRecordingsNotice.setHidden(true)
        check(!panel.isVisible, "hidden: ordered out")
        await pause(0.3)
        check(!isOnScreen(panel), "hidden: off the screen list, so no screenshot or recording contains it")
        RecoveredRecordingsNotice.setHidden(false)
        check(panel.isVisible && RecoveredRecordingsNotice.panel === panel, "the same notice returns after the capture")
        await pause(0.3)
        check(isOnScreen(panel), "back on the screen list after the capture")

        // A scan that finishes during a capture waits for it to end.
        RecoveredRecordingsNotice.setHidden(true)
        RecoveredRecordingsNotice.present(takes)
        check(RecoveredRecordingsNotice.panel === panel && !panel.isVisible, "nothing appears while macshot captures")
        RecoveredRecordingsNotice.setHidden(false)
        await pause(0.6)
        check(RecoveredRecordingsNotice.panel.map { $0 !== panel && $0.isVisible } == true,
              "the waiting notice appears once the capture ends")

        // An unanswered notice leaves on its own; time hidden doesn't count.
        RecoveredRecordingsNotice.visibleDuration = 2
        RecoveredRecordingsNotice.present(takes)
        guard let timed = await waitForPanel() else { return fail("no notice to time") }
        await pause(1.2)
        RecoveredRecordingsNotice.setHidden(true)
        await pause(2.5)
        check(RecoveredRecordingsNotice.panel === timed, "a hidden notice is kept, its countdown paused")
        RecoveredRecordingsNotice.setHidden(false)
        await pause(1.2)
        check(RecoveredRecordingsNotice.panel === timed && timed.isVisible, "the countdown starts over on return")
        await pause(1.5)
        check(RecoveredRecordingsNotice.panel == nil, "an unanswered notice leaves on its own")
        check(statuses(offered) == ["undelivered", "undelivered", "undelivered"], "leaving on its own is not an answer")
        RecoveredRecordingsNotice.visibleDuration = 60

        // A click on the notice answers it.
        RecoveredRecordingsNotice.present(takes)
        guard let clicked = await waitForPanel() else { return fail("no notice to click") }
        await pause(0.6)
        clickBackground(of: clicked)
        await pause(1.0)
        check(RecoveredRecordingsNotice.panel == nil, "a click dismisses the notice")
        check(statuses(offered) == ["interrupted", "interrupted", "interrupted"], "a click retires its takes: \(statuses(offered))")
        let afterAnswer = await RecordingRecovery.scan(createdBefore: Date())
        check(afterAnswer.isEmpty, "an answered notice is not offered again")
        check(note(of: quit) == "The recording encoder did not finish writing in time.", "a take keeps its own error")

        // Open answers it and opens the newest take in the video editor.
        for folder in offered { try RecordingSessionStore.setStatus("undelivered", note: nil, in: folder) }
        let reoffered = await RecordingRecovery.scan(createdBefore: Date())
        RecoveredRecordingsNotice.present(reoffered)
        guard let opening = await waitForPanel() else { return fail("no notice to open from") }
        await pause(0.6)
        let open = buttons(of: opening).first { $0.title == L("Open") }
        check(open != nil, "the notice has Open")
        open?.performClick(nil)
        let editor = await waitForEditor()
        check(editor != nil, "Open opened the video editor")
        if let editor {
            await pause(1.5)
            snap(editor, "02-open-in-editor")
            let title = editor.title + " " + (editor.representedURL?.lastPathComponent ?? "")
            check(title.contains("Newest"), "the editor shows the newest take (\(title))")
            editor.close()
        }
        await pause(0.5)
        check(statuses(offered) == ["interrupted", "interrupted", "interrupted"], "Open retires the takes")

        // Every language: one take and several.
        RecoveredRecordingsNotice.visibleDuration = 60
        let single = [reoffered[0]]
        var longest = ("", 0)
        for (code, _) in LanguageManager.availableLanguages where code != "system" {
            LanguageManager.shared.currentLanguage = code
            for (name, group) in [("one", single), ("three", reoffered)] {
                RecoveredRecordingsNotice.present(group)
                guard let shown = await waitForPanel() else { fail("\(code): no notice"); continue }
                await pause(0.5)
                checkLayout("\(code), \(name)")
                let text = label(of: shown) ?? ""
                if text.count > longest.1 { longest = (code, text.count) }
                if ["en", "de", "ru", "ar", "ja", "fil"].contains(code) { snap(shown, "03-\(code)-\(name)") }
            }
        }
        log("longest message: \(longest.0) (\(longest.1) characters)")
        LanguageManager.shared.currentLanguage = longest.0
        RecoveredRecordingsNotice.present(reoffered)
        if let shown = await waitForPanel() {
            await pause(0.5)
            snap(shown, "04-longest-\(longest.0)")
        }
        LanguageManager.shared.currentLanguage = "en"
        RecoveredRecordingsNotice.visibleDuration = 0.3
        RecoveredRecordingsNotice.present(reoffered)
        await pause(1.5)
        check(RecoveredRecordingsNotice.panel == nil, "the last notice left")
    }

    // MARK: - Layout

    private func checkLayout(_ name: String) {
        guard let panel = RecoveredRecordingsNotice.panel, let content = panel.contentView else { return fail("\(name): no notice") }
        let bounds = content.bounds.insetBy(dx: -0.5, dy: -0.5)
        let controls = buttons(of: panel).sorted { $0.frame.minX < $1.frame.minX }
        check(abs(content.frame.width - 380) < 0.5, "\(name): 380 pt wide")
        check(abs(panel.frame.height - content.frame.height) < 0.5, "\(name): the panel fits its content")
        if let screen = panel.screen ?? NSScreen.main {
            check(screen.visibleFrame.insetBy(dx: -0.5, dy: -0.5).contains(panel.frame), "\(name): on the visible screen")
        }
        check(controls.map(\.title) == [L("Open"), L("Show in Finder")], "\(name): Open, then Show in Finder")
        for control in controls {
            check(bounds.contains(control.frame), "\(name): \(control.title) inside the notice")
            check(control.frame.width + 0.5 >= control.fittingSize.width, "\(name): \(control.title) not truncated")
        }
        if controls.count == 2 { check(!controls[0].frame.intersects(controls[1].frame), "\(name): buttons apart") }
        guard let text = content.subviews.compactMap({ $0 as? NSTextField }).first(where: { !$0.stringValue.isEmpty }),
              let cell = text.cell else { return fail("\(name): no message") }
        let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: text.frame.width, height: 10_000)).height
        check(text.frame.height + 0.5 >= needed, "\(name): message fits (\(text.frame.height) >= \(needed))")
        check(bounds.contains(text.frame), "\(name): message inside the notice")
        check(controls.allSatisfy { !$0.frame.intersects(text.frame) }, "\(name): message clear of the buttons")
        if let icon = content.subviews.compactMap({ $0 as? NSImageView }).first {
            check(bounds.contains(icon.frame) && !icon.frame.intersects(text.frame), "\(name): icon placed")
        }
    }

    private func buttons(of panel: NSPanel) -> [NSButton] {
        panel.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
    }

    private func label(of panel: NSPanel) -> String? {
        panel.contentView?.subviews.compactMap { $0 as? NSTextField }.first { !$0.stringValue.isEmpty }?.stringValue
    }

    // MARK: - Fixtures

    /// A take folder as `RecordingSessionStore` writes it, with a movie of
    /// `seconds` (none for 0: an unreadable file).
    private func session(_ name: String, status: String, createdAt: Date, seconds: Int, error: String? = nil) async throws -> URL {
        let folder = library.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var manifest: [String: Any] = ["version": 1, "createdAt": createdAt, "filename": name + ".mp4", "status": status]
        if let error { manifest["error"] = error }
        try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)
            .write(to: folder.appendingPathComponent(RecordingSessionStore.manifestFilename))
        let movie = folder.appendingPathComponent(name + ".mp4")
        if seconds > 0 { try await writeMovie(to: movie, seconds: seconds) } else { try Data("cut".utf8).write(to: movie) }
        return folder
    }

    private func writeMovie(to url: URL, seconds: Int) async throws {
        let queue = DispatchQueue(label: "macshot.probe.recovery-writer")
        let writer = try MP4WriterSession.make(queue: queue, url: url, width: 320, height: 200, fps: 30,
                                               recordSystemAudio: false, recordMicAudio: false)
        let pixels = try makePixels(width: 320, height: 200)
        for frame in 0..<(seconds * 30) {
            let time = CMTime(value: Int64(3000 + frame), timescale: 30)
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !queue.sync(execute: { writer.handleFrame(pixelBuffer: pixels, presentationTime: time) }) {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        writer.requestStop(atSourceTime: CMTime(value: Int64(3000 + seconds * 30), timescale: 30))
        try await writer.finish()
    }

    private func makePixels(width: Int, height: Int) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                  [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result) == kCVReturnSuccess,
              let buffer = result else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * stride + 4 * x
                base[i] = UInt8(x % 256); base[i + 1] = UInt8(y % 256); base[i + 2] = 160; base[i + 3] = 255
            }
        }
        return buffer
    }

    private func statuses(_ folders: [URL]) -> [String] {
        folders.map { RecordingSessionStore.manifest(in: $0)?.status ?? "unreadable" }
    }

    private func note(of folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(RecordingSessionStore.manifestFilename)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["error"] as? String
    }

    // MARK: - Helpers

    private func waitForPanel(timeout: Double = 20) async -> NSPanel? {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let panel = RecoveredRecordingsNotice.panel, panel.isVisible { return panel }
            await pause(0.05)
        }
        return nil
    }

    private func waitForEditor(timeout: Double = 20) async -> NSWindow? {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let window = NSApp.windows.first(where: { $0.windowController is VideoEditorWindowController && $0.isVisible }) {
                return window
            }
            await pause(0.1)
        }
        return nil
    }

    /// Whether the window server lists the window on screen, which is what a
    /// screenshot or a recording would contain.
    private func isOnScreen(_ window: NSWindow) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }
    }

    /// A click on the notice away from its buttons and text.
    private func clickBackground(of panel: NSPanel) {
        guard let content = panel.contentView,
              let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 20, y: 8), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
            return fail("could not click the notice")
        }
        content.mouseDown(with: event)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Renders the window's content view, whatever its frame currently is.
    private func snap(_ window: NSWindow, _ name: String) {
        window.displayIfNeeded()
        guard let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return log("no snapshot for \(name)") }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = output.appendingPathComponent(name + ".png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        log("SNAP \(url.path)")
    }

    private func check(_ condition: Bool, _ message: String) {
        if condition { log("PASS \(message)") } else { fail(message) }
    }

    private func fail(_ message: String) {
        failures += 1
        log("FAIL \(message)")
    }

    private func log(_ message: String) {
        print(message)
        fflush(stdout)
    }
}

let probeApplication = NSApplication.shared
let probeDelegate = MainActor.assumeIsolated { RecoveredRecordingsProbe() }
probeApplication.delegate = probeDelegate
probeApplication.setActivationPolicy(.regular)
probeApplication.run()
withExtendedLifetime(probeDelegate) {}
