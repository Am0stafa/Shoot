import AppKit
import CoreText
import IOKit
import Vision
import XCTest

final class VisionOCRTests: XCTestCase {
    private func line(_ text: String) -> OCRTextObservation {
        OCRTextObservation(text: text, boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.3))
    }

    /// macOS 27 builds the accurate text model for the Neural Engine only, so
    /// a Mac without one, such as the virtual machines GitHub's macOS 27
    /// runners are, fails every accurate request with unknownError ("No
    /// available backends on platform [universal] for compute units ane").
    /// That says nothing about macshot: those tests skip there, but only while
    /// no accurate request has succeeded in this run. Where the model loads, a
    /// later failure is still a failure (the first-succeeds-then-fails bug), and
    /// on a Mac with a Neural Engine every failure is.
    private static let accurateModelMayBeMissing: Bool = {
        var inVirtualMachine: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let isVirtual = sysctlbyname("kern.hv_vmm_present", &inVirtualMachine, &size, nil, 0) == 0
            && inVirtualMachine == 1
        let neuralEngine = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("H11ANEIn"))
        defer { if neuralEngine != 0 { IOObjectRelease(neuralEngine) } }
        return isVirtual || neuralEngine == 0
    }()
    /// Set once an accurate request succeeds: the model runs here.
    private static var accurateModelLoaded = false

    /// One accurate request through `startTextRecognition`, which has no
    /// deadline or fast fallback, waited for; nil if it timed out (the wait
    /// has failed the test then).
    private func accurateResult(_ image: CGImage, preferredLanguages: [String]? = nil,
                                _ description: String) -> Result<[OCRTextObservation], Error>? {
        let done = expectation(description: description)
        var outcome: Result<[OCRTextObservation], Error>?
        let completion: (Result<[OCRTextObservation], Error>) -> Void = { result in
            outcome = result
            done.fulfill()
        }
        if let preferredLanguages {
            _ = VisionOCR.startTextRecognition(cgImage: image, recognitionLevel: .accurate,
                                               preferredLanguages: preferredLanguages, completion: completion)
        } else {
            _ = VisionOCR.startTextRecognition(cgImage: image, recognitionLevel: .accurate, completion: completion)
        }
        // Cold accurate model compilation can still take >30s on macOS 27.
        wait(for: [done], timeout: 60)
        if case .success = outcome { Self.accurateModelLoaded = true }
        return outcome
    }

    /// The lines an accurate request recognized, or nil after reporting its
    /// failure; skips where the model can't run (`accurateModelMayBeMissing`).
    private func accurateLines(_ image: CGImage, preferredLanguages: [String]? = nil,
                               _ description: String) throws -> [OCRTextObservation]? {
        switch accurateResult(image, preferredLanguages: preferredLanguages, description) {
        case .success(let lines)?:
            return lines
        case .failure(let error)?:
            if Self.accurateModelMayBeMissing && !Self.accurateModelLoaded {
                throw XCTSkip("The accurate text model can't run on this Mac (no Neural Engine): \(error)")
            }
            XCTFail("\(description) failed: \(error)")
            return nil
        case nil:
            return nil
        }
    }

    private func image(_ text: String) -> CGImage {
        let context = CGContext(data: nil, width: 800, height: 160, bitsPerComponent: 8,
            bytesPerRow: 800 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 160))
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 38), .foregroundColor: NSColor.black
        ])
        context.textPosition = CGPoint(x: 24, y: 70)
        CTLineDraw(CTLineCreateWithAttributedString(string), context)
        return context.makeImage()!
    }

    // Exercise the full production path from a cold process, including deadlines.
    func testRepeatedRecognitionAndSubstringGeometry() {
        let image = image("Contact hello@example.com today")
        for attempt in 1...6 {
            let done = expectation(description: "OCR attempt \(attempt)")
            let started = Date()
            VisionOCR.performTextRecognition(cgImage: image) { lines, error in
                XCTAssertNil(error)
                let text = lines.map(\.text).joined(separator: "\n")
                XCTAssertTrue(text.contains("hello@example.com"), text)
                if let line = lines.first(where: { $0.text.contains("hello@example.com") }),
                   let range = line.text.range(of: "hello@example.com") {
                    let box = line.boundingBox(for: range)
                    XCTAssertNotNil(box)
                    XCTAssertGreaterThan(box?.width ?? 0, 0)
                    XCTAssertLessThan(box?.width ?? 1, line.boundingBox.width)
                    XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(line.boundingBox))
                }
                let elapsed = Date().timeIntervalSince(started)
                XCTAssertLessThan(elapsed, 12)
                print("OCR production attempt \(attempt): \(elapsed)s")
                done.fulfill()
            }
            wait(for: [done], timeout: 12)
        }
    }

    // A fast fallback must not mask the legacy first-succeeds-then-fails bug.
    func testRepeatedRequestsThroughAccurateAPI() throws {
        let image = image("Accurate recognition")
        for attempt in 1...6 {
            // This unbounded single-attempt entry point intentionally bypasses
            // recovery. The production deadline is tested independently.
            guard let lines = try accurateLines(image, "Accurate request \(attempt)") else { continue }
            let text = lines.map(\.text).joined(separator: "\n")
            XCTAssertTrue(text.contains("Accurate recognition"), text)
        }
    }

    func testTextRecognitionPreservesCyrillic() throws {
        guard #available(macOS 15.0, *) else { throw XCTSkip("Modern Vision language support") }
        // The production deadline/fallback is exercised separately above.
        guard let lines = try accurateLines(image("Привет мир"), "Cyrillic OCR") else { return }
        let text = lines.map(\.text).joined(separator: "\n")
        XCTAssertTrue(text.contains("Привет"), text)
    }

    func testEmptyAccurateResultRetriesFast() {
        assertRetry(for: .success([]))
        assertRetry(for: .success([line(" \n ")]))
    }

    func testAccurateErrorRetriesFast() {
        assertRetry(for: .failure(NSError(domain: "E5RT", code: 13)))
    }

    func testRecognitionLanguagesPutTheUsersScriptBeforeEnglish() {
        let supported = ["en-US", "fr-FR", "zh-Hans", "zh-Hant", "yue-Hant", "ja-JP", "pt-BR", "nb-NO", "vi-VT"]
        let languages = { VisionOCR.recognitionLanguages(preferred: $0, supported: supported) }
        XCTAssertEqual(languages(["zh-Hans-CN", "en-GB"]), ["zh-Hans", "en-US"])
        XCTAssertEqual(languages(["en-US", "zh-Hans-US"]), ["zh-Hans", "en-US"])
        XCTAssertEqual(languages(["en-GB", "zh-Hans", "fr"]), ["zh-Hans", "en-US", "fr-FR"])
        XCTAssertEqual(languages(["en-US", "fr", "zh-Hans"]), ["en-US", "fr-FR", "zh-Hans"])
        XCTAssertEqual(languages(["zh-TW"]), ["zh-Hant", "en-US"])
        XCTAssertEqual(languages(["zh_HK", "ja"]), ["zh-Hant", "ja-JP", "en-US"])
        XCTAssertEqual(languages(["en-US", "ja-JP"]), ["en-US", "ja-JP"])
        XCTAssertEqual(languages(["pt-PT", "nb", "vi-VN"]), ["pt-BR", "nb-NO", "vi-VT", "en-US"])
        // English only, or nothing Vision supports: keep Vision's default.
        XCTAssertEqual(languages(["en-GB"]), [])
        XCTAssertEqual(languages(["ko-KR", "xx"]), [])
        XCTAssertEqual(languages([]), [])
    }

    // #462: a line mixing Chinese and English came back as "42 Privacy & Security"
    // or "#*#I Screen Recording EA" while only English was listed.
    func testMixedChineseAndEnglishLineKeepsTheChinese() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("Language list needs macOS 13") }
        guard let lines = try accurateLines(image("隐私与安全性 Privacy & Security"),
                                            preferredLanguages: ["zh-Hans-CN", "en-US"], "Chinese OCR") else { return }
        let text = lines.map(\.text).joined(separator: "\n")
        XCTAssertTrue(text.contains("隐私与安全性"), text)
        XCTAssertTrue(text.contains("Privacy"), text)
    }

    private func assertRetry(for firstResult: Result<[OCRTextObservation], Error>) {
        let done = expectation(description: "fast recovery")
        var levels: [VNRequestTextRecognitionLevel] = []
        OCRRecognitionSession(timeout: 1, startAttempt: { level, callback in
            levels.append(level)
            callback(level == .accurate ? firstResult : .success([self.line("Recovered")]))
            return {}
        }, completion: { observations, error in
            XCTAssertNil(error)
            XCTAssertEqual(observations.map(\.text), ["Recovered"])
            XCTAssertEqual(levels, [.accurate, .fast])
            done.fulfill()
        }).start()
        wait(for: [done], timeout: 2)
    }

    func testAccurateSuccessDoesNotRetry() {
        let done = expectation(description: "accurate success")
        OCRRecognitionSession(timeout: 1, startAttempt: { level, callback in
            XCTAssertEqual(level, .accurate)
            callback(.success([self.line("Recognized")]))
            return {}
        }, completion: { lines, error in
            XCTAssertNil(error)
            XCTAssertEqual(lines.map(\.text), ["Recognized"])
            done.fulfill()
        }).start()
        wait(for: [done], timeout: 2)
    }

    func testTimedOutAttemptIsCancelledAndLateDuplicateResultsAreIgnored() {
        let done = expectation(description: "fast result delivered once")
        done.assertForOverFulfill = true
        let late = expectation(description: "late primary results delivered")
        let cancelled = expectation(description: "primary cancelled")
        OCRRecognitionSession(timeout: 0.03, startAttempt: { level, callback in
            if level == .accurate {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) {
                    callback(.success([self.line("Obsolete")]))
                    callback(.failure(NSError(domain: "E5RT", code: 13)))
                    late.fulfill()
                }
                return { cancelled.fulfill() }
            }
            callback(.success([self.line("Fast")]))
            callback(.success([self.line("Duplicate")]))
            return {}
        }, completion: { lines, error in
            XCTAssertNil(error)
            XCTAssertEqual(lines.map(\.text), ["Fast"])
            done.fulfill()
        }).start()
        wait(for: [done, cancelled, late], timeout: 2)
        // Drain the serial queue's late callbacks before ending this test.
        let drained = expectation(description: "late callbacks drained")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { drained.fulfill() }
        wait(for: [drained], timeout: 1)
    }

    func testBothStalledAttemptsFinishWithTimeout() {
        let done = expectation(description: "bounded failure")
        let cancelled = expectation(description: "both cancelled")
        cancelled.expectedFulfillmentCount = 2
        let started = Date()
        OCRRecognitionSession(timeout: 0.03, startAttempt: { _, _ in
            return { cancelled.fulfill() }
        }, completion: { lines, error in
            XCTAssertTrue(lines.isEmpty)
            XCTAssertTrue(error is OCRRecognitionSession.Failure)
            XCTAssertLessThan(Date().timeIntervalSince(started), 1)
            done.fulfill()
        }).start()
        wait(for: [done, cancelled], timeout: 2)
    }

    func testFastEmptyResultDoesNotLoop() {
        let done = expectation(description: "blank image")
        var attempts = 0
        OCRRecognitionSession(timeout: 1, startAttempt: { _, callback in
            attempts += 1
            callback(.success([]))
            return {}
        }, completion: { lines, error in
            XCTAssertEqual(attempts, 2)
            XCTAssertNil(error)
            XCTAssertTrue(lines.isEmpty)
            done.fulfill()
        }).start()
        wait(for: [done], timeout: 2)
    }

    func testFastFailureIsReportedAfterOneRetry() {
        let done = expectation(description: "final failure")
        let failure = NSError(domain: "E5RT", code: 13)
        var attempts = 0
        OCRRecognitionSession(timeout: 1, startAttempt: { _, callback in
            attempts += 1
            callback(.failure(failure))
            return {}
        }, completion: { lines, error in
            XCTAssertEqual(attempts, 2)
            XCTAssertTrue(lines.isEmpty)
            XCTAssertEqual(error as NSError?, failure)
            done.fulfill()
        }).start()
        wait(for: [done], timeout: 2)
    }

    func testFastRecognitionWorksAndQRPayloadFallbackRemains() {
        let done = expectation(description: "fast OCR")
        _ = VisionOCR.startTextRecognition(cgImage: image("Hello World"), recognitionLevel: .fast) { result in
            switch result {
            case .failure(let error): XCTFail("Fast OCR failed: \(error)")
            case .success(let lines): XCTAssertTrue(lines.map(\.text).joined().contains("Hello"))
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 12)
        XCTAssertEqual(OCRScanResult(lines: [], qrCodes: [QRCodePayload(value: "https://example.com")]).copyText,
                       "https://example.com")
    }
}
