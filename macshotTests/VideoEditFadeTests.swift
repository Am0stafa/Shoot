import CoreImage
import XCTest

/// The fade of the whole edit as a function of time. The exported picture is
/// measured in `VideoExportFadeTests`.
final class VideoEditFadeTests: XCTestCase {
    private let frame = 1.0 / 30

    private func fade(start: Double = 0, duration: Double = 10, in fadeIn: Double = 0, out fadeOut: Double = 0) -> VideoEditFade? {
        VideoEditFade(start: start, duration: duration, fadeIn: fadeIn, fadeOut: fadeOut, frameDuration: frame)
    }

    func testNothingFadesUnlessAskedTo() {
        XCTAssertNil(fade())
        XCTAssertNil(fade(duration: 0, in: 1))
        XCTAssertNil(fade(duration: 0.03, in: 1), "one frame would only be black")
        XCTAssertNil(VideoEditFade(start: 0, duration: .nan, fadeIn: 1, fadeOut: 1, frameDuration: 1 / 30))
    }

    func testFirstAndLastFrameAreFullyFaded() throws {
        let fade = try XCTUnwrap(fade(in: 1, out: 2))
        XCTAssertEqual(fade.level(at: 0), 0)
        XCTAssertEqual(fade.level(at: 0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(fade.level(at: 1), 1)
        XCTAssertEqual(fade.level(at: 5), 1)
        // The edit's end is never shown: its last frame starts one earlier.
        let last = 10 - frame
        XCTAssertEqual(fade.level(at: last), 0)
        XCTAssertEqual(fade.level(at: last - 1), 0.5, accuracy: 0.0001)
        XCTAssertEqual(fade.level(at: last - 2), 1, accuracy: 0.0001)
    }

    func testLastFrameIsFoundForAnyLength() throws {
        // An export asks for frames at 0, 1/30, 2/30… until the end.
        for duration in [1, 1.01, 1.0333, 1.03334, 2.5, 7.77] {
            let fade = try XCTUnwrap(fade(duration: duration, out: 0.5))
            var last = 0.0, n = 0.0
            while n * frame < duration - 0.000001 { last = n * frame; n += 1 }
            XCTAssertEqual(fade.level(at: last), 0, "\(duration)")
            XCTAssertGreaterThan(fade.level(at: last - frame), 0, "\(duration)")
        }
    }

    func testShortEditsFadeInAndOutInProportion() throws {
        let fade = try XCTUnwrap(fade(duration: 1, in: 4, out: 2))
        XCTAssertEqual(fade.fadeIn / fade.fadeOut, 2, accuracy: 0.0001)
        XCTAssertEqual(fade.fadeIn + fade.fadeOut, 1 - frame, accuracy: 0.0001)
        XCTAssertEqual(fade.level(at: 0), 0)
        XCTAssertEqual(fade.level(at: fade.fadeIn), 1, accuracy: 0.0001, "it does reach the full picture")
        XCTAssertEqual(fade.level(at: 1 - frame), 0)
    }

    /// The preview plays the whole recording, so a trimmed edit starts and
    /// ends in the middle of its clock.
    func testATrimmedPreviewFadesAtTheTrim() throws {
        let fade = try XCTUnwrap(fade(start: 3.01, duration: 4, in: 1, out: 1))
        // The frame shown at 3.01 began at 3.
        XCTAssertEqual(fade.level(at: 3), 0)
        XCTAssertEqual(fade.level(at: 4), 1, accuracy: 0.0001)
        XCTAssertEqual(fade.level(at: 7), 0)
        XCTAssertEqual(fade.level(at: 7.05), 0, "a player stopping just past the end stays black")
        XCTAssertEqual(fade.level(at: 2.9), 1, "what was trimmed away can still be looked at")
        XCTAssertEqual(fade.level(at: 7.5), 1)
    }

    func testFadeMixesEvenlyToTheEye() throws {
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])
        func pixel(_ image: CIImage) -> [Int] {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 2, y: 2, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return bytes.map(Int.init)
        }
        let picture = CIImage(color: CIColor(red: 0.8, green: 0.4, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let fade = try XCTUnwrap(fade(in: 1))
        XCTAssertEqual(pixel(fade.apply(to: picture, at: 0)), [0, 0, 0, 255])
        let half = pixel(fade.apply(to: picture, at: 0.5))
        for (value, expected) in zip(half, [102, 51, 26, 255]) { XCTAssertEqual(value, expected, accuracy: 1) }
        XCTAssertTrue(fade.apply(to: picture, at: 3) === picture, "nothing is filtered once it is over")
        XCTAssertEqual(fade.apply(to: picture, at: 0.5).extent, picture.extent)
    }
}
