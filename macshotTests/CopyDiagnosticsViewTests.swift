import XCTest

@MainActor
final class CopyDiagnosticsViewTests: XCTestCase {
    private let pasteboard = NSPasteboard(name: .init("CopyDiagnosticsViewTests"))

    override func tearDown() { pasteboard.releaseGlobally() }

    private func texts(_ view: NSStackView) -> [String] {
        view.arrangedSubviews.map { ($0 as? NSButton)?.title ?? ($0 as? NSTextField)?.stringValue ?? "" }
    }

    /// Clicks, does `meanwhile` while the report is being collected, and waits
    /// for the end.
    private func copy(in window: NSWindow? = nil, focused: Bool = false,
                      meanwhile: @escaping (NSButton, [String]) -> Void = { _, _ in }) async throws -> (view: CopyDiagnosticsView, button: NSButton) {
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)
        weak var clicked: NSButton?
        var view: CopyDiagnosticsView!
        view = CopyDiagnosticsView(pasteboard: pasteboard) { [unowned self] in
            if let clicked { meanwhile(clicked, self.texts(view)) }
            return "the report"
        }
        let button = try XCTUnwrap(view.arrangedSubviews.first as? NSButton)
        clicked = button
        window?.contentView?.addSubview(view)
        if focused { XCTAssertTrue(try XCTUnwrap(window).makeFirstResponder(button)) }
        button.performClick(nil)
        XCTAssertFalse(button.isEnabled, "a second click would read everything twice")
        for _ in 0..<200 where !button.isEnabled { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(button.isEnabled)
        return (view, button)
    }

    func testItCopiesTheReportAndSaysSo() async throws {
        var during: [String] = []
        let (view, _) = try await copy { _, texts in during = texts }
        XCTAssertEqual(during, [L("Copy Diagnostics"), L("Collecting…")])
        XCTAssertEqual(pasteboard.string(forType: .string), "the report")
        XCTAssertEqual(texts(view), [L("Copy Diagnostics"), L("Copied to clipboard!")])
    }

    func testWhatWasCopiedMeanwhileStays() async throws {
        let (view, _) = try await copy { [pasteboard] _, _ in
            pasteboard.clearContents()
            pasteboard.setString("something else", forType: .string)
        }
        XCTAssertEqual(pasteboard.string(forType: .string), "something else")
        XCTAssertEqual(texts(view).last, L("Not copied: the clipboard changed in the meantime."))
    }

    /// Or somebody who works with the keyboard has to find their way back
    /// through the whole window.
    func testTheButtonKeepsTheKeyboard() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let elsewhere = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
        elsewhere.isEditable = false
        window.contentView?.addSubview(elsewhere)

        let (_, button) = try await copy(in: window, focused: true)
        XCTAssertTrue(window.firstResponder === button)

        _ = try await copy(in: window, focused: true) { _, _ in window.makeFirstResponder(elsewhere) }
        XCTAssertTrue(window.firstResponder === elsewhere, "the user went on to something else")
    }
}
