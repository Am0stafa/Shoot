import AVFoundation
import os
import XCTest

/// People paste the report into public issues. What is in it, and above all
/// what isn't.
@MainActor
final class DiagnosticsReportTests: XCTestCase {
    private let zone = TimeZone(secondsFromGMT: 2 * 3600)!
    private let now = Date(timeIntervalSince1970: 1_798_000_000)

    private func report(log: [OwnLog.Entry] = [], names: [String] = []) -> DiagnosticsReport {
        DiagnosticsReport(
            app: "macshot", version: "5.2.0 (1058, 19fd309b2e)", signing: .local, isSandboxed: true,
            launched: now.addingTimeInterval(-3600),
            lastExit: .unexpected(RunNote(launched: now.addingTimeInterval(-90_000), version: "5.1.0 (1040)"), .crashed),
            system: "macOS 27.2.0 (27C58)", mac: "MacBookPro18,2, Apple M1 Max, 64 GB",
            displays: [.init(size: CGSize(width: 1728, height: 1117), scale: 2, refreshRate: 120, isBuiltIn: true, isMain: true),
                       .init(size: CGSize(width: 2560, height: 1440), scale: 1, refreshRate: 60, isBuiltIn: false, isMain: false)],
            permissions: [.screenRecording: .granted, .accessibility: .off, .inputMonitoring: .notAsked,
                          .microphone: .restricted, .camera: .refused, .speechRecognition: .granted],
            shortcuts: [("captureArea", "⇧⌘X"), ("captureOCR", nil), ("pinFromClipboard", nil), ("recordGIF", "⌥R, refused by macOS")],
            settings: ["imageFormat: png"], log: .entries(log), names: names)
    }

    private func line(_ parts: OwnLog.Part...) -> OwnLog.Entry {
        OwnLog.Entry(date: now, level: "error", category: "export", parts: parts)
    }

    // MARK: - What it says

    func testAPersonCanReadIt() {
        let text = report(log: [line(.words("A file was not written:\n  "), .value("NSPOSIXErrorDomain 28"), .words(" after "), .value("3"))])
            .text(at: now, in: zone)
        XCTAssertEqual(text, """
        macshot diagnostics, 2026-12-23 06:26:40 +02:00
        Names, paths, links and keys are left out, and so is everything you typed or captured. Read it before you share it.

        App
        Version: 5.2.0 (1058, 19fd309b2e)
        Signed with: a certificate made on a Mac
        Sandbox: yes
        Running since: 2026-12-23 05:26:40
        The run before: ended unexpectedly: it crashed or was forced to quit (version 5.1.0 (1040), started 2026-12-22 05:26:40)

        Mac
        macOS 27.2.0 (27C58)
        MacBookPro18,2, Apple M1 Max, 64 GB
        Display 1: 1728 x 1117 points at 2x, 120 Hz, built-in, main
        Display 2: 2560 x 1440 points at 1x, 60 Hz

        Permissions
        Screen recording: Granted
        Accessibility: Off
        Input monitoring: Not asked
        Microphone: Restricted
        Camera: Refused
        Speech recognition: Granted

        Shortcuts
        Capture area: ⇧⌘X
        Record GIF: ⌥R, refused by macOS
        Not set: Capture OCR, Pin from clipboard

        Settings (all others have their default)
        imageFormat: png

        Log of this run
        12-23 06:26:40.000 error export: A file was not written:   NSPOSIXErrorDomain 28 after 3

        """)
    }

    func testItSaysWhyThereIsNoLog() {
        var report = report()
        report.log = .missing("macOS had not handed over the log after 10 seconds")
        report.lastExit = .nothingUnusual
        let text = report.text(at: now, in: zone)
        XCTAssertTrue(text.hasSuffix("Log of this run\nNo lines: macOS had not handed over the log after 10 seconds\n"))
        XCTAssertTrue(text.contains("The run before: nothing unusual\n"))
    }

    func testItSaysThatNothingWasLogged() {
        XCTAssertTrue(report().text(at: now, in: zone).hasSuffix("Log of this run\nNo lines in the last 24 hours\n"))
    }

    func testALogLineCannotFillTheReport() {
        let text = report(log: [line(.words(String(repeating: "word ", count: 5_000)))]).text(at: now, in: zone)
        XCTAssertLessThan(text.count, 2_000)
    }

    // MARK: - What must not come out of the log

    /// Each with the pieces that would give it away.
    private let personal: [(text: String, traces: [String])] = [
        ("/Users/anna/Desktop/Salary 2026.png", ["anna", "Salary", "Desktop"]),
        ("~/Clients/Acme GmbH/offer v2.pdf", ["Clients", "Acme", "offer"]),
        ("The file “Salary 2026.png” couldn’t be opened.", ["Salary"]),
        ("Salary 2026.png", ["Salary"]),
        ("file:///Users/anna/Movies/Interview.mov", ["anna", "Interview"]),
        ("anna.schmidt@example.com", ["anna", "schmidt", "example"]),
        ("https://i.ibb.co/Zk3Lq1x/shot.png", ["ibb", "Zk3Lq1x"]),
        ("https://drive.google.com/file/d/1AbCdEfGhIjKlMnOpQrStUv/view", ["drive", "1AbC"]),
        ("s3://acme-offers/2026/plan.png", ["acme", "plan"]),
        ("macshot://open?file=/Users/anna/a.png", ["anna", "open?"]),
        ("ya29.a0AfH6SMBx7Yt3kQ9wLmN2pRsTuVwXyZ1234567890", ["ya29", "AfH6"]),
        ("AKIAIOSFODNN7EXAMPLE", ["AKIA"]),
        ("wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", ["wJalr", "K7MDENG", "bPxRf"]),
        ("6d207e02198a847aa98d0a2a901485a5", ["6d207e"]),
        ("192.168.178.24", ["192.168"]),
        ("Anna’s AirPods Pro is not connected", ["Anna", "AirPods"]),
        ("Could not save to Acme GmbH", ["Acme"]),
        ("bucket acme-offers was not found", ["acme-offers"]),
    ]
    private let known = ["Anna’s AirPods Pro", "Acme GmbH", "acme-offers", "anna"]

    func testNothingPersonalComesOutEvenWhenALineMarksItPublic() {
        for (text, traces) in personal {
            let out = report(log: [line(.words("It says "), .value(text), .words("."))], names: known).text(at: now, in: zone)
            for trace in traces {
                XCTAssertNil(out.range(of: trace, options: .caseInsensitive), "\(trace) of \(text) came out: \(out.suffix(160))")
            }
        }
    }

    /// A window title or a captured text has no shape to recognize. It is
    /// hidden because no line may mark one public (`LogTests`).
    func testATextWithoutAMarkIsHidden() {
        let title = "Offer for Acme – Pages"
        for placeholder in ["%s", "%{private}s", "%{private,mask.hash}s", "%{sensitive}s", "%{uuid_t}.16P"] {
            XCTAssertEqual(OwnLog.value(title, isText: true, placeholder: placeholder), .hidden, placeholder)
        }
        XCTAssertEqual(OwnLog.value("merge", isText: true, placeholder: "%{public}s"), .value("merge"))
        XCTAssertEqual(OwnLog.value("12", isText: false, placeholder: "%ld"), .value("12"))
        XCTAssertEqual(OwnLog.value("12", isText: false, placeholder: "%{private}ld"), .hidden)
        XCTAssertEqual(OwnLog.value(nil, isText: true, placeholder: "%{public}s"), .hidden)
        let out = report(log: [line(.words("Captured "), .hidden)]).text(at: now, in: zone)
        XCTAssertTrue(out.contains("Captured <private>"))
    }

    // MARK: - Settings

    /// Whatever stands under a key, only what the setting can hold comes out.
    func testNoSettingCanCarryAText() {
        for setting in DiagnosticsSettings.all {
            for hostile in ["/Users/anna/Salary.png", "anna@example.com", "AKIAIOSFODNN7EXAMPLE", "Anna"] as [Any]
                + [["path": "/Users/anna"], ["Anna"], Data("Anna".utf8), Date()] {
                let line = DiagnosticsSettings.lines { $0 == setting.key ? hostile : nil }
                XCTAssertTrue([["\(setting.key): not readable"], ["\(setting.key): set"]].contains(line), "\(line)")
            }
        }
    }

    func testASettingThatIsNotListedStaysOut() {
        let lines = DiagnosticsSettings.lines { ["imageFormat": "heic", "aNewSetting": "Anna", "s3Bucket": "acme-offers",
                                                 "imgbbAPIKey": "6d207e02198a847aa98d0a2a901485a5"][$0] }
        XCTAssertEqual(lines, ["imageFormat: heic"])
    }

    func testSettingsReadAsWhatTheyMean() {
        let stored: [String: Any] = ["quickCaptureMode": 4, "imageQuality": 0.85, "downscaleRetina": true, "historySize": 25,
                                     "captureSnapMode": 1, "saveDirectory": "/Users/anna/Clients", "recordingOnStop": "finder",
                                     "hudAppearance": "system", "pinPlacement": 7, "launchAtLogin": false, "videoEditorExportFormat": "gif"]
        XCTAssertEqual(DiagnosticsSettings.lines { stored[$0] }.sorted(), [
            "captureSnapMode: element", "downscaleRetina: on", "historySize: 25", "hudAppearance: system", "imageQuality: 0.85",
            "launchAtLogin: off", "pinPlacement: not readable", "quickCaptureMode: saveAndCopyPath", "recordingOnStop: finder",
            "saveDirectory: set", "videoEditorExportFormat: gif",
        ])
    }

    func testTheListNamesNoSecretAndNothingTwice() {
        let keys = DiagnosticsSettings.all.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(keys.filter { SettingsPortability.looksSecret($0) || $0.hasPrefix("gdrive") || $0.hasPrefix("lastSelection") }, [])
    }

    /// A setting that gets another name would silently leave the report.
    func testTheAppStoresEverySettingOnTheList() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("macshot")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "DiagnosticsSettings.swift" }
        let quoted = try files.reduce(into: Set<String>()) { $0.formUnion(try String(contentsOf: $1, encoding: .utf8).components(separatedBy: "\"")) }
        XCTAssertEqual(DiagnosticsSettings.all.map(\.key).filter { !quoted.contains($0) }, [])
    }

    // MARK: - A report of this Mac

    /// Everything at once, with real devices and accounts that a line of the
    /// log could still name.
    func testAReportOfThisMacNamesNobody() async throws {
        let hostile: [String: Any] = [
            "saveDirectory": "/Users/anna/Acme GmbH", "filenameTemplate": "Offer for Acme {date}", "gdriveUserEmail": "anna@example.com",
            "gdriveFolderName": "Quarterly offers", "s3Bucket": "acme-offers", "s3Endpoint": "s3.acme.example", "imgbbAPIKey": "0f1e2d3c4b5a",
            "selectedMicDeviceUID": "Anna-AirPods", "imageFormat": "Anna", "textFontFamily": "Acme Sans", "statusBarIconSymbolName": "anna",
        ]
        var report: DiagnosticsReport!
        withDefaults(hostile) { report = DiagnosticsCollector.current() }
        let devices = NSScreen.screens.map(\.localizedName)
            + AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInMicrophone, .externalUnknown], mediaType: .audio, position: .unspecified)
                .devices.map(\.localizedName)
        let own = PrivateTextScrubber.ownNames.filter { $0.count > 4 }
        // A screen that is only called "Display" gives nobody away.
        let itsOwnWords = self.report().text(at: now)
        report.log = .entries((devices + own + ["Quarterly offers", "acme-offers", "s3.acme.example", "0f1e2d3c4b5a", "Acme GmbH", NSHomeDirectory()])
            .map { line(.words("Seen: "), .value($0)) })
        let text = report.text(at: now)
        for name in devices + own + [NSHomeDirectory(), "anna", "acme", "offer", "0f1e2d", "Quarterly"]
        where itsOwnWords.range(of: name, options: .caseInsensitive) == nil {
            XCTAssertNil(text.range(of: name, options: .caseInsensitive), "\(name) came out")
        }
        XCTAssertTrue(text.contains("saveDirectory: set") && text.contains("imageFormat: not readable"))
        XCTAssertTrue(text.contains("macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)."))
    }

    // MARK: - Reading the log back

    /// The log service can take seconds, or not answer at all.
    func testAReportComesWithoutTheLogWhenThatTakesTooLong() async {
        let text = await DiagnosticsCollector.reportText(logWithin: 0)
        XCTAssertTrue(text.hasSuffix("No lines: macOS had not handed over the log after 0 seconds\n"), String(text.suffix(200)))
        XCTAssertTrue(text.contains("Permissions\nScreen recording: "), text)
    }

    func testThisProcessReadsItsOwnLinesWithPrivateValuesHidden() async throws {
        let mark = UUID().uuidString.prefix(8)
        let title = "Offer for Acme", count = 7, share = 0.125
        Log.ui.notice("Probe \(mark, privacy: .public) of \(title) has \(count) parts, \(share) each, \(count, privacy: .private)")
        var found: OwnLog.Entry?
        // The log service hands lines over with a delay.
        for _ in 0..<10 where found == nil {
            let entries: [OwnLog.Entry]
            do { entries = try await Task.detached { try OwnLog.recent(50) }.value } catch {
                throw XCTSkip("this session can't read the log: \(error)")
            }
            found = entries.last { $0.parts.contains(.value(String(mark))) }
            if found == nil { try await Task.sleep(nanoseconds: 500_000_000) }
        }
        let entry = try XCTUnwrap(found)
        XCTAssertEqual(entry.level, "notice")
        XCTAssertEqual(entry.category, "ui")
        let text = report(log: [entry]).text(at: now, in: zone)
        XCTAssertTrue(text.contains("ui: Probe \(mark) of <private> has 7 parts, 0.125 each, <private>"), text)
        XCTAssertFalse(text.contains(title))
    }
}
