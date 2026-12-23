import XCTest

final class LogTests: XCTestCase {
    private enum TakeError: Error { case full, notWritten(path: String), named(CustomText) }
    private struct CustomText: CustomStringConvertible { var description = "Offer for Acme.png" }

    // MARK: - Errors

    func testAnErrorIsItsDomainAndCodeWithWhatIsBehindIt() {
        let disk = NSError(domain: NSPOSIXErrorDomain, code: 28)
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: 640, userInfo: [NSUnderlyingErrorKey: disk])
        XCTAssertEqual(Log.describe(cocoa), "NSCocoaErrorDomain 640 (NSPOSIXErrorDomain 28)")
        XCTAssertEqual(Log.describe(CocoaError(.fileReadNoSuchFile)), "NSCocoaErrorDomain 260")
    }

    func testAnErrorNeverSaysWhichFile() throws {
        let missing = URL(fileURLWithPath: "/Users/anna/Offers/Offer for Acme.png")
        let thrown = try XCTUnwrap({ () -> Error? in
            do { _ = try Data(contentsOf: missing); return nil } catch { return error }
        }())
        XCTAssertTrue(thrown.localizedDescription.contains("Acme"), "the text this is about: \(thrown.localizedDescription)")
        XCTAssertEqual(Log.describe(thrown), "NSCocoaErrorDomain 260 (NSPOSIXErrorDomain 2)")
    }

    func testAnEnumsCaseIsNamedWithoutWhatItCarries() {
        XCTAssertTrue(Log.describe(TakeError.full).hasSuffix("TakeError full"), Log.describe(TakeError.full))
        let carrying = [TakeError.notWritten(path: "/Users/anna/Offer for Acme.png"), .named(CustomText())]
        for error in carrying {
            XCTAssertFalse(Log.describe(error).contains("Acme"), Log.describe(error))
        }
        XCTAssertTrue(Log.describe(carrying[0]).hasSuffix("TakeError notWritten"), Log.describe(carrying[0]))
    }

    func testErrorsBehindErrorsEnd() {
        var error = NSError(domain: "deep", code: 0)
        for code in 1...20 { error = NSError(domain: "deep", code: code, userInfo: [NSUnderlyingErrorKey: error]) }
        XCTAssertEqual(Log.describe(error), "deep 20 (deep 19 (deep 18 (deep 17)))")
    }

    // MARK: - Every log line in the sources

    private static let sources: [(name: String, lines: [String])] = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return ["macshot", "macshotOCRService"].flatMap { folder -> [(name: String, lines: [String])] in
            let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            return (files?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "swift" }.compactMap { url in
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                return (url.lastPathComponent, text.components(separatedBy: "\n"))
            }
        }
    }()

    private func offenders(_ isOffending: (String) -> Bool) -> [String] {
        XCTAssertGreaterThan(Self.sources.count, 100, "the sources were not found")
        return Self.sources.filter { $0.name != "Log.swift" }.flatMap { file in
            file.lines.enumerated().filter { !$1.trimmingCharacters(in: .whitespaces).hasPrefix("//") && isOffending($1) }
                .map { "\(file.name):\($0 + 1)\($1.isEmpty ? "" : ": " + $1.trimmingCharacters(in: .whitespaces))" }
        }
    }

    /// A line with another subsystem is missing from Copy Diagnostics.
    func testEverythingIsLoggedThroughLog() {
        let direct = offenders { line in
            ["OSLog(", "Logger(", "NSLog(", "os_log("].contains { line.contains($0) }
        }
        XCTAssertEqual(direct, [], "write these with Log.<category>")
    }

    /// `describe` and `scrub` take names out. Anything else that names a file,
    /// a window or a person must not be marked public.
    func testNoLogLinePublishesAName() throws {
        let public_ = try NSRegularExpression(pattern: #"\\\((?!(?:Log\.scrub|Log\.describe|error\.map\(Log\.describe\)))((?:[^()]|\([^()]*\))*), privacy: \.public\)"#)
        let naming = try NSRegularExpression(
            pattern: #"localizedDescription|localizedName|[pP]ath\b|PathComponent|absoluteString|[tT]itle|[fF]ile[nN]ame|\burl\b|URL\b|UserName|[hH]ost[nN]ame|\btext\b|\bmessage\b"#)
        let isPublishing = { (line: String) -> Bool in
            public_.matches(in: line, range: NSRange(line.startIndex..., in: line)).contains { match in
                let value = String(line[Range(match.range(at: 1), in: line)!])
                return naming.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
            }
        }
        // The check itself finds what it is for.
        XCTAssertTrue(isPublishing(#"Log.export.error("Not written: \(url.path, privacy: .public)")"#))
        XCTAssertTrue(isPublishing(#"Log.ui.error("Failed: \(error.localizedDescription, privacy: .public)")"#))
        XCTAssertFalse(isPublishing(#"Log.ui.error("Failed: \(Log.scrub(message), privacy: .public) \(count) \(url.path)")"#))
        XCTAssertEqual(offenders(isPublishing), [])
    }
}
