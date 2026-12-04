import AppKit
import ScreenCaptureKit
import XCTest

/// Without a working Screen Recording grant, the CGWindowList fallback returns
/// only the wallpaper and menu bar, and the overlay used to open on that image
/// as if the capture had worked. A ScreenCaptureKit refusal has to end the
/// capture on onboarding instead.
final class ScreenRecordingPermissionTests: XCTestCase {

    override func setUp() {
        super.setUp()
        ScreenRecordingPermission.shared.clearDenial()
    }

    override func tearDown() {
        ScreenRecordingPermission.shared.clearDenial()
        super.tearDown()
    }

    private let userDeclined = NSError(domain: SCStreamErrorDomain, code: -3801)

    // MARK: - Classification

    func testUserDeclinedAlwaysMeansTheGrantIsMissing() {
        XCTAssertEqual(SCStreamError.Code.userDeclined.rawValue, -3801)
        for preflight in [true, false] {
            XCTAssertEqual(ScreenRecordingPermission.classify(error: userDeclined, preflight: preflight),
                           .permissionDenied, "preflight \(preflight)")
            XCTAssertEqual(ScreenRecordingPermission.classify(error: SCStreamError(.userDeclined), preflight: preflight),
                           .permissionDenied, "preflight \(preflight)")
        }
        XCTAssertTrue(ScreenRecordingPermission.isUserDeclined(userDeclined))
        XCTAssertFalse(ScreenRecordingPermission.isUserDeclined(nil))
    }

    func testOtherFailuresFallBackOnlyWhileThePreflightSaysGranted() {
        let unrelated: [Error?] = [
            NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue),
            NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.internalError.rawValue),
            // Same code, another domain: not ScreenCaptureKit's refusal.
            NSError(domain: NSCocoaErrorDomain, code: -3801),
            URLError(.timedOut),
            nil,  // a capture that failed without an error
        ]
        for error in unrelated {
            XCTAssertFalse(ScreenRecordingPermission.isUserDeclined(error), "\(String(describing: error))")
            XCTAssertEqual(ScreenRecordingPermission.classify(error: error, preflight: true), .other,
                           "a granted process may still fall back: \(String(describing: error))")
            XCTAssertEqual(ScreenRecordingPermission.classify(error: error, preflight: false), .permissionDenied,
                           "without the grant the fallback is the wallpaper: \(String(describing: error))")
        }
    }

    // MARK: - Remembered refusal

    func testARefusalIsRememberedAndClosesTheSettingsBypass() {
        XCTAssertFalse(ScreenRecordingPermission.shared.wasDenied)
        PermissionOnboardingController.noteCaptureRefused()
        XCTAssertTrue(ScreenRecordingPermission.shared.wasDenied)
        XCTAssertFalse(PermissionOnboardingController.hasScreenRecordingPermission(),
                       "a refused process must not read the cached preflight as granted")
        XCTAssertFalse(PermissionOnboardingController.didOpenScreenRecordingSettings,
                       "captures wait until the user goes back to Settings")
        ScreenRecordingPermission.shared.clearDenial()
        XCTAssertFalse(ScreenRecordingPermission.shared.wasDenied)
    }

    // MARK: - Onboarding after a refusal

    func testOnboardingAsksForARelaunchAfterARefusalInsteadOfPolling() throws {
        let relaunch = L("Enable Screen Recording, then quit and reopen macshot")
        for returning in [false, true] {
            let controller = PermissionOnboardingController(returningUser: returning)
            defer { controller.close() }
            controller.window?.appearance = NSAppearance(named: .aqua)
            let content = try XCTUnwrap(controller.window?.contentView)

            ScreenRecordingPermission.shared.noteDenied()
            XCTAssertFalse(controller.resetStatus(), "the preflight can't be trusted after a refusal")
            content.layoutSubtreeIfNeeded()
            let label = try XCTUnwrap(visibleLabel(relaunch, in: content))
            XCTAssertTrue(allSubviews(of: content).compactMap { $0 as? NSProgressIndicator }.allSatisfy(\.isHidden),
                          "nothing is being waited for")
            let buttons = allSubviews(of: content).compactMap { $0 as? NSButton }.filter { !$0.isHidden }
            XCTAssertNotNil(buttons.first { $0.title == L("Open Screen Recording Settings") })
            XCTAssertNil(buttons.first { $0.title == L("Continue") }, "it would cover the settings button")
            XCTAssertEqual(buttons.contains { $0.title == L("Restart macshot") }, returning)
            let box = try XCTUnwrap(sequence(first: label as NSView, next: \.superview).first { $0 is NSBox })
            XCTAssertTrue(box.bounds.contains(label.convert(label.bounds, to: box)), "status runs past its box")

            ScreenRecordingPermission.shared.clearDenial()
            XCTAssertTrue(controller.resetStatus(), "a fresh process polls for the grant again")
            content.layoutSubtreeIfNeeded()
            XCTAssertNil(visibleLabel(relaunch, in: content))
            XCTAssertNotNil(visibleLabel(L("Screen Recording not yet granted"), in: content))
            XCTAssertTrue(allSubviews(of: content).compactMap { $0 as? NSProgressIndicator }.contains { !$0.isHidden })
        }
    }

    /// After a refusal onboarding asks for a relaunch. When a capture then
    /// works anyway (the grant applied without one), onboarding used to keep
    /// saying so, came back after every capture and kept focus from returning
    /// to the previous app.
    func testACaptureThatWorksFinishesOnboardingAsGranted() throws {
        try withDefaults(["screenRecordingGrantedBefore": nil]) {
            let controller = PermissionOnboardingController(returningUser: true)
            defer { controller.close() }
            let window = try XCTUnwrap(controller.window)
            var granted = 0, abandoned = 0
            controller.onPermissionGranted = { granted += 1 }
            controller.onClose = { abandoned += 1 }
            // A capture that hid the window brings it back afterwards unless it closes.
            let closes = XCTNSNotificationExpectation(name: NSWindow.willCloseNotification, object: window)

            PermissionOnboardingController.noteCaptureRefused()
            XCTAssertFalse(controller.resetStatus())
            controller.finishBecauseCaptureWorked()

            wait(for: [closes], timeout: 1)
            XCTAssertEqual(granted, 1, "capture becomes ready, as when the grant is seen")
            XCTAssertEqual(abandoned, 0, "not an abandoned onboarding")
            XCTAssertFalse(ScreenRecordingPermission.shared.wasDenied)
            XCTAssertTrue(UserDefaults.standard.bool(forKey: "screenRecordingGrantedBefore"))

            controller.close()
            XCTAssertEqual(granted, 1, "reported once")
            XCTAssertEqual(abandoned, 0)
        }
    }

    /// The status box is one line tall for short text; long instructions and
    /// translations wrap onto a second line rather than running past it.
    func testEveryTranslationOfTheStatusInstructionsFitsTheBox() throws {
        let controller = PermissionOnboardingController(returningUser: true)
        defer { controller.close() }
        let content = try XCTUnwrap(controller.window?.contentView)
        ScreenRecordingPermission.shared.noteDenied()
        controller.resetStatus()
        content.layoutSubtreeIfNeeded()
        let label = try XCTUnwrap(visibleLabel(L("Enable Screen Recording, then quit and reopen macshot"), in: content))
        let font = try XCTUnwrap(label.font)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        // The label's cell keeps a little horizontal padding.
        let width = label.frame.width - 4

        let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("macshot")
        let locales = try FileManager.default.contentsOfDirectory(at: sourceRoot, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        var checked = 0
        for locale in locales {
            guard let table = NSDictionary(contentsOf: locale.appendingPathComponent("Localizable.strings"))
                    as? [String: String] else { continue }
            for key in ["Enable Screen Recording, then quit and reopen macshot",
                        "Enable macshot, then try taking a screenshot",
                        "Screen Recording not yet granted"] {
                guard let text = table[key] else { continue }
                let height = NSAttributedString(string: text, attributes: [.font: font]).boundingRect(
                    with: NSSize(width: width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading]).height
                XCTAssertLessThanOrEqual(height, 2 * lineHeight + 1,
                                         "\(locale.lastPathComponent) \"\(text)\" needs more than two lines")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 100, "expected the shipped translations")
    }

    private func visibleLabel(_ text: String, in view: NSView) -> NSTextField? {
        allSubviews(of: view).compactMap { $0 as? NSTextField }.first { !$0.isHidden && $0.stringValue == text }
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }
}
