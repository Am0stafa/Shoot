import Cocoa

/// Installed as main.swift only in probe-video-editor.sh's private source
/// copy: the real app without its menu bar item, hotkeys, permission guide or
/// launch cleanup. It only opens the given video in the real editor.
@MainActor
final class StudioProbe: AppDelegate {
    private let environment = ProcessInfo.processInfo.environment
    private var audioMerge: AudioMergeController?
    private var completions = 0

    override func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let item = NSMenuItem()
        menu.addItem(item)
        let app = NSMenu()
        app.addItem(NSMenuItem(title: "Quit Probe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.submenu = app
        NSApp.mainMenu = menu
        if let root = environment["PROBE_ROOT"] { RecordingSessionStore.probeRoot = URL(fileURLWithPath: root, isDirectory: true) }
        guard let path = environment["PROBE_VIDEO"] else { return log("no video") }
        let video = URL(fileURLWithPath: path)
        if environment["PROBE_AUDIO_MERGE"] == "true" { mix(video) }
        else { VideoEditorWindowController.open(url: video, deleteOnClose: false) }
        if let commands = environment["PROBE_COMMANDS"] { pollCommands(path: commands) }
    }

    override func showFailureToast(_ message: String) { log("failure: \(message)") }
    override func showNoticeToast(_ notice: @escaping () -> String?) { log("notice: \(notice() ?? "")") }
    override func returnFocusIfNeeded() {}
    override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }
    /// Nothing the real delegate undoes at quit was ever set up.
    override func applicationWillTerminate(_ notification: Notification) {}

    private func mix(_ video: URL) {
        let controller = AudioMergeController()
        audioMerge = controller
        controller.show(url: video) { [weak self] result in
            guard let self else { return }
            completions += 1
            audioMerge = nil
            log("mixed completion=\(completions) original=\(result == video) output=\(result.path) "
                + "exists=\(FileManager.default.fileExists(atPath: result.path))")
            VideoEditorWindowController.open(url: result, deleteOnClose: false)
        }
    }

    /// Scripted UI driving: each line appended to the file runs once.
    private func pollCommands(path: String) {
        var consumed = 0
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                guard lines.count - 1 > consumed else { return }
                // Nothing runs before the editor has its video.
                guard let editor = NSApp.windows.compactMap({ ($0 as? VideoEditorWindow)?.editor }).first else { return }
                // One command per tick lets scheduled rebuilds and layout run
                // between commands, as they would between user actions.
                let line = lines[consumed]
                consumed += 1
                guard !line.isEmpty else { return }
                self?.log(editor.probe(line))
            }
        }
    }

    private func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }
}

let probeApplication = NSApplication.shared
let probeDelegate = MainActor.assumeIsolated { StudioProbe() }
probeApplication.delegate = probeDelegate
probeApplication.run()
withExtendedLifetime(probeDelegate) {}
