import Carbon
import Cocoa
import XCTest

/// The countdown's Escape is a transient Carbon hotkey. These never touch
/// Carbon: they swap in fake calls and check the bookkeeping.
@MainActor
final class TransientHotkeyTests: XCTestCase {

    private final class FakeCarbon {
        var registered: [(keyCode: UInt32, modifiers: UInt32, id: EventHotKeyID)] = []
        var unregistered: [EventHotKeyRef] = []
        var refuses = false
        private var next = 0x1000

        var calls: CarbonHotkeyCalls {
            CarbonHotkeyCalls(
                register: { [unowned self] keyCode, modifiers, id in
                    self.registered.append((keyCode, modifiers, id))
                    guard !self.refuses else { return nil }
                    self.next += 0x10
                    return OpaquePointer(bitPattern: self.next)
                },
                unregister: { [unowned self] ref in self.unregistered.append(ref) })
        }
    }

    private let manager = HotkeyManager.shared
    private var carbon: FakeCarbon!

    override func setUp() {
        super.setUp()
        carbon = FakeCarbon()
        manager.transients.calls = carbon.calls
    }

    override func tearDown() {
        manager.removeAllTransients()
        manager.transients.calls = .live
        super.tearDown()
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 10)
    }

    func testEscapeIsBoundWithoutModifiersUntilUnregistered() throws {
        let hotkey = try XCTUnwrap(manager.registerTransient(keyCode: UInt32(kVK_Escape), modifiers: 0) {})
        XCTAssertEqual(manager.transientHotkeyCount, 1)
        let registration = try XCTUnwrap(carbon.registered.first)
        XCTAssertEqual(registration.keyCode, UInt32(kVK_Escape))
        XCTAssertEqual(registration.modifiers, 0)
        XCTAssertEqual(registration.id.signature, HotkeyManager.transientSignature,
                       "transient ids must never be read as a hotkey slot")

        manager.unregisterTransient(hotkey)
        XCTAssertEqual(manager.transientHotkeyCount, 0)
        XCTAssertEqual(carbon.unregistered.count, 1)
        manager.unregisterTransient(hotkey)
        XCTAssertEqual(carbon.unregistered.count, 1, "unregistering twice is harmless")
    }

    func testARefusedBindingReturnsNothingAndKeepsNothing() {
        carbon.refuses = true   // another app already holds plain Escape
        XCTAssertNil(manager.registerTransient(keyCode: UInt32(kVK_Escape), modifiers: 0) {})
        XCTAssertEqual(manager.transientHotkeyCount, 0)
    }

    func testAPressRunsTheCallbackOnceUnlessUnregisteredFirst() throws {
        var presses = 0
        let hotkey = try XCTUnwrap(manager.registerTransient(keyCode: UInt32(kVK_Escape), modifiers: 0) { presses += 1 })
        manager.dispatchTransient(id: hotkey.id)
        XCTAssertEqual(presses, 0, "it runs after the Carbon handler returns")
        drainMainQueue()
        XCTAssertEqual(presses, 1)

        // Pressed, then unregistered before the callback ran: not called.
        manager.dispatchTransient(id: hotkey.id)
        manager.unregisterTransient(hotkey)
        drainMainQueue()
        XCTAssertEqual(presses, 1)
    }

    func testSuspendingHotkeysForShortcutRecordingParksTransientsToo() throws {
        let hotkey = try XCTUnwrap(manager.registerTransient(keyCode: UInt32(kVK_Escape), modifiers: 0) {})
        manager.suspend()
        defer { if manager.isSuspended { manager.resume() } }
        XCTAssertEqual(carbon.unregistered.count, 1, "Settings must be able to record Escape")
        XCTAssertEqual(manager.transientHotkeyCount, 1, "kept for resume")

        // One made while suspended waits too.
        let parked = try XCTUnwrap(manager.registerTransient(keyCode: UInt32(kVK_F19), modifiers: 0) {})
        XCTAssertEqual(carbon.registered.count, 1)

        manager.resume()
        XCTAssertEqual(carbon.registered.count, 3, "both are armed again")
        manager.unregisterTransient(hotkey)
        manager.unregisterTransient(parked)
        XCTAssertEqual(carbon.unregistered.count, 3)
    }

    func testReregisteringTheSlotsKeepsAPendingEscape() throws {
        _ = try XCTUnwrap(manager.registerTransient(keyCode: UInt32(kVK_Escape), modifiers: 0) {})
        manager.unregisterAll()   // Settings changed a hotkey during a countdown
        XCTAssertEqual(manager.transientHotkeyCount, 1)
        XCTAssertTrue(carbon.unregistered.isEmpty)
    }

    func testQuittingDropsEveryTransient() throws {
        _ = try XCTUnwrap(manager.registerTransient(keyCode: UInt32(kVK_Escape), modifiers: 0) {})
        manager.removeAllTransients()
        XCTAssertEqual(manager.transientHotkeyCount, 0)
        XCTAssertEqual(carbon.unregistered.count, 1)
    }

    // MARK: - The countdown's Escape listener

    func testTheCountdownListenerHoldsEscapeUntilItStops() throws {
        var presses = 0
        let listener = EscapeKeyListener(manager: manager) { presses += 1 }
        XCTAssertEqual(manager.transientHotkeyCount, 1)
        XCTAssertTrue(listener.hearsEscapeFromAnyApp)
        let registration = try XCTUnwrap(carbon.registered.last)
        XCTAssertEqual(registration.keyCode, UInt32(kVK_Escape))
        XCTAssertEqual(registration.modifiers, 0, "plain Escape, in whatever app is active")

        manager.dispatchTransient(id: registration.id.id)
        drainMainQueue()
        XCTAssertEqual(presses, 1)

        listener.stop()
        XCTAssertEqual(manager.transientHotkeyCount, 0, "Escape goes back to the other apps")
        XCTAssertEqual(carbon.unregistered.count, 1)
        XCTAssertFalse(listener.hearsEscapeFromAnyApp)
        listener.stop()
        XCTAssertEqual(carbon.unregistered.count, 1, "stopping twice is harmless")

        manager.dispatchTransient(id: registration.id.id)
        drainMainQueue()
        XCTAssertEqual(presses, 1, "a press after the countdown ended does nothing")
    }

    func testARefusedEscapeIsReportedSoTheCountdownDoesNotOfferIt() {
        carbon.refuses = true
        let listener = EscapeKeyListener(manager: manager) {}
        XCTAssertFalse(listener.hearsEscapeFromAnyApp)
        XCTAssertEqual(manager.transientHotkeyCount, 0)
        listener.stop()
        XCTAssertTrue(carbon.unregistered.isEmpty)
    }

    func testAnEscapeParkedWhileSettingsRecordsAShortcutIsNotOffered() {
        manager.suspend()
        defer { if manager.isSuspended { manager.resume() } }
        let listener = EscapeKeyListener(manager: manager) {}
        XCTAssertEqual(manager.transientHotkeyCount, 1, "kept for resume")
        XCTAssertFalse(listener.hearsEscapeFromAnyApp, "not armed while hotkeys are parked")
        manager.resume()
        XCTAssertTrue(listener.hearsEscapeFromAnyApp)
        listener.stop()
        XCTAssertEqual(manager.transientHotkeyCount, 0)
    }

    /// The one test that asks macOS itself: a countdown depends on plain
    /// Escape, with no modifier, being accepted as a hotkey. macOS 15.0 and
    /// 15.1 already refused some modifier-only chords; if a release refuses
    /// this one, countdowns can no longer be called off from other apps. The
    /// binding lives for a moment and only in this test process.
    func testMacOSAcceptsPlainEscapeAsAHotkey() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "no window server to register a hotkey with")
        manager.transients.calls = .live
        let listener = EscapeKeyListener(manager: manager) {}
        defer { listener.stop() }
        XCTAssertTrue(listener.hearsEscapeFromAnyApp, "RegisterEventHotKey refused plain Escape; see the hotkey log")
        listener.stop()
        XCTAssertEqual(manager.transientHotkeyCount, 0)
    }
}
