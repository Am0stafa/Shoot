import AVFoundation
import IOKit.hid
import Speech
import XCTest

/// What each permission's row in Settings says and does, and the alerts for a
/// permission that is missing right now.
@MainActor
final class AppPermissionTests: XCTestCase {

    // MARK: - States

    func testARefusedCaptureOutweighsWhatThePreflightSays() {
        for preflight in [true, false] {
            for worked in [true, false] {
                XCTAssertEqual(AppPermission.screenRecording(refused: true, worked: worked, preflight: preflight), .refused)
            }
            XCTAssertEqual(AppPermission.screenRecording(refused: false, worked: true, preflight: preflight), .granted,
                           "the preflight can lag behind a grant that captures already use")
        }
        XCTAssertEqual(AppPermission.screenRecording(refused: false, worked: false, preflight: true), .granted)
        XCTAssertEqual(AppPermission.screenRecording(refused: false, worked: false, preflight: false), .off)
    }

    func testACaptureProvesTheGrantUntilTheNextRefusal() {
        let permission = ScreenRecordingPermission.shared
        addTeardownBlock { @MainActor in permission.clearDenial() }
        permission.noteDenied()
        XCTAssertEqual(AppPermission.screenRecording.currentState, .refused)
        permission.noteCaptureWorked()
        XCTAssertFalse(permission.wasDenied)
        XCTAssertEqual(AppPermission.screenRecording.currentState, .granted)
        permission.noteDenied()
        XCTAssertFalse(permission.captureWorked)
        XCTAssertEqual(AppPermission.screenRecording.currentState, .refused)
    }

    func testInputMonitoringTellsNotAskedFromOff() {
        XCTAssertEqual(AppPermission.inputMonitoring(preflight: false, access: kIOHIDAccessTypeUnknown), .notAsked)
        XCTAssertEqual(AppPermission.inputMonitoring(preflight: false, access: kIOHIDAccessTypeDenied), .off)
        XCTAssertEqual(AppPermission.inputMonitoring(preflight: false, access: kIOHIDAccessTypeGranted), .granted)
        XCTAssertEqual(AppPermission.inputMonitoring(preflight: true, access: kIOHIDAccessTypeUnknown), .granted,
                       "Accessibility allows it too, without an entry of its own")
    }

    func testDevicesAndSpeech() {
        XCTAssertEqual([AVAuthorizationStatus.authorized, .notDetermined, .denied, .restricted].map(AppPermission.device),
                       [.granted, .notAsked, .off, .restricted])
        XCTAssertEqual([SFSpeechRecognizerAuthorizationStatus.authorized, .notDetermined, .denied, .restricted].map(AppPermission.speech),
                       [.granted, .notAsked, .off, .restricted])
    }

    // MARK: - The button

    /// macOS asks only once. After that a click that "asks" would do nothing.
    func testTheButtonAsksOnlyWhereMacOSStillShowsAQuestion() {
        for permission in AppPermission.allCases {
            XCTAssertEqual(permission.action(for: .granted), .openSettings, "\(permission)")
            XCTAssertEqual(permission.action(for: .restricted), .openSettings, "\(permission)")
        }
        for permission in [AppPermission.inputMonitoring, .microphone, .camera, .speechRecognition] {
            XCTAssertEqual(permission.action(for: .notAsked), .ask, "\(permission)")
            XCTAssertEqual(permission.action(for: .off), .openSettings, "\(permission)")
        }
        XCTAssertEqual(AppPermission.accessibility.action(for: .off), .askAndOpenSettings,
                       "asking lists macshot there, and the user turns it on")
    }

    /// The guide asks at most once per process and knows when a restart is
    /// needed. Nothing here may ask past it.
    func testScreenRecordingAlwaysGoesThroughTheGuide() {
        for state in [AppPermission.State.off, .notAsked, .refused] {
            XCTAssertEqual(AppPermission.screenRecording.action(for: state), .showGuide, "\(state)")
        }
    }

    func testEveryButtonLeadsToThePermissionsOwnList() {
        XCTAssertEqual(AppPermission.allCases.map { $0.settingsURL.absoluteString.components(separatedBy: "?").last }, [
            "Privacy_ScreenCapture", "Privacy_Accessibility", "Privacy_ListenEvent",
            "Privacy_Microphone", "Privacy_Camera", "Privacy_SpeechRecognition",
        ])
        XCTAssertTrue(AppPermission.allCases.allSatisfy {
            $0.settingsURL.absoluteString.hasPrefix("x-apple.systempreferences:com.apple.preference.security?")
        })
    }

    // MARK: - A permission that is missing right now

    func testTheAlertNamesThePermissionItsButtonLeadsTo() {
        let names: [AppPermission: String] = [.accessibility: "Accessibility", .inputMonitoring: "Input Monitoring",
                                              .microphone: "microphone", .camera: "camera"]
        for missing in MissingPermission.allCases {
            let alert = missing.alert()
            XCTAssertTrue(alert.informativeText.contains(names[missing.permission] ?? "?"), alert.informativeText)
            XCTAssertEqual(alert.buttons.map(\.title), [L("Open Settings"), L("Cancel")],
                           "the callers take the first button for Open Settings")
        }
        XCTAssertEqual(Set(MissingPermission.allCases.map(\.explanation)).count, MissingPermission.allCases.count)
    }

    /// macOS 27 renamed the list, and nobody finds "Accessibility" there.
    func testTheNameInSystemSettingsIsSaidWhereItIsAnother() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func page(_ strings: String) throws -> Bundle {
            let bundle = folder.appendingPathComponent(UUID().uuidString + ".bundle"), words = bundle.appendingPathComponent("en.lproj")
            try FileManager.default.createDirectory(at: words, withIntermediateDirectories: true)
            try Data(strings.utf8).write(to: words.appendingPathComponent("Localizable.strings"))
            return try XCTUnwrap(Bundle(url: bundle))
        }
        let renamed = try page(#""ACCESSIBILITY" = "Device Control";"#)
        XCTAssertEqual(AppPermission.accessibility.nameInSettings(from: renamed), "Device Control")
        XCTAssertNil(AppPermission.microphone.nameInSettings(from: renamed), "the others kept their names")
        XCTAssertNil(AppPermission.accessibility.nameInSettings(from: try page("\"ACCESSIBILITY\" = \"\(AppPermission.accessibility.title)\";")))
        XCTAssertNil(AppPermission.accessibility.nameInSettings(from: try page(#""OTHER" = "Other";"#)), "not the key itself")
        XCTAssertNil(AppPermission.accessibility.nameInSettings(from: nil))

        // What this Mac's System Settings says is in the alert, on the page and in the scroll capture bar.
        guard let name = AppPermission.accessibility.nameInSettings() else { return }
        XCTAssertTrue(MissingPermission.elementSnapping.alert().informativeText.contains(name))
        XCTAssertTrue(ScrollCaptureHUDView.text(for: .needsPermission).contains(name))
        XCTAssertFalse(MissingPermission.microphone.alert().informativeText.contains(name))
        XCTAssertTrue(AppPermission.accessibility.note(for: .off).contains(name))
    }
}
