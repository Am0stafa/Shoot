import AppKit
import XCTest

/// On macOS 27 the monospaced system fonts now and then come back nil, and a
/// nil font in text attributes aborts the app inside CoreText. UIFonts makes
/// each font once, never keeps a nil, and is the only place that asks AppKit.
final class UIFontsTests: XCTestCase {
    func testEachFontIsMadeOnceAndKept() {
        let first = UIFonts.monospaced(ofSize: 12, weight: .semibold)
        XCTAssertTrue(first === UIFonts.monospaced(ofSize: 12, weight: .semibold))
        XCTAssertFalse(first === UIFonts.monospacedDigit(ofSize: 12, weight: .semibold),
                       "digits-only is a different font")
        XCTAssertFalse(first === UIFonts.monospaced(ofSize: 12, weight: .bold), "the weight is part of the key")
        XCTAssertFalse(UIFonts.isNil(first))
        XCTAssertEqual(first.pointSize, 12)
    }

    func testTheFontsMeasureText() {
        // The crash this guards against happened while measuring a hint in Chinese.
        let size = ("按 C 复制" as NSString).size(withAttributes: [.font: UIFonts.monospaced(ofSize: 10)])
        XCTAssertGreaterThan(size.width, 0)
        let digits = ("12:34" as NSString).size(
            withAttributes: [.font: UIFonts.monospacedDigit(ofSize: 13, weight: .semibold)])
        XCTAssertGreaterThan(digits.width, 0)
    }

    func testFontsAreSafeToAskForOffTheMainThread() {
        // Annotations can render off the main thread, so UIFonts is nonisolated
        // and locks its cache: every thread gets the same font for a size.
        let collected = CollectedFonts()
        let group = DispatchGroup()
        for index in 0..<32 {
            group.enter()
            DispatchQueue.global().async {
                collected.add(UIFonts.monospacedDigit(ofSize: 20 + CGFloat(index % 4), weight: .heavy))
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        let fonts = collected.fonts
        XCTAssertEqual(fonts.count, 32)
        XCTAssertEqual(Set(fonts.map { ObjectIdentifier($0) }).count, 4, "one font per size, shared by every thread")
        XCTAssertFalse(fonts.contains { UIFonts.isNil($0) })
    }

    func testNothingElseAsksAppKitForAMonospacedSystemFont() {
        // A direct call anywhere else brings the abort back on macOS 27.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // macshotTests
            .deletingLastPathComponent()  // repo root
        var scanned = 0
        var offenders: [String] = []
        for folder in ["macshot", "macshotOCRService"] {
            let enumerator = FileManager.default.enumerator(
                at: repoRoot.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift", url.lastPathComponent != "UIFonts.swift",
                      let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
                scanned += 1
                for (index, line) in source.components(separatedBy: "\n").enumerated()
                where line.contains("monospacedSystemFont") || line.contains("monospacedDigitSystemFont") {
                    offenders.append("\(url.path.replacingOccurrences(of: repoRoot.path + "/", with: "")):\(index + 1)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 100, "the scan found almost no sources at \(repoRoot.path)")
        XCTAssertTrue(offenders.isEmpty, """
            Use UIFonts.monospaced(ofSize:weight:) or UIFonts.monospacedDigit(ofSize:weight:) instead of \
            NSFont's monospaced system fonts: \(offenders.joined(separator: ", "))
            """)
    }
}

private final class CollectedFonts: @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var collected: [NSFont] = []
    nonisolated init() {}
    nonisolated func add(_ font: NSFont) { lock.lock(); collected.append(font); lock.unlock() }
    nonisolated var fonts: [NSFont] {
        lock.lock(); defer { lock.unlock() }
        return collected
    }
}
