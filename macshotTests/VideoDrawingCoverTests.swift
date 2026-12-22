import AVFoundation
import XCTest

/// What a drawing hides stays hidden from its first frame to its last, however
/// the rest of the drawing comes and goes.
@MainActor
final class VideoDrawingCoverTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private typealias Animation = VideoAnnotationSegment.Animation
    private static let canvas = CGSize(width: 320, height: 180)

    /// Boxes next to each other in the lower half, where the recording is one
    /// colour: a place for each kind of cover, in canvas points.
    private static func place(_ index: Int) -> NSRect { NSRect(x: 8 + CGFloat(index) * 52, y: 20, width: 36, height: 36) }

    private func annotation(_ tool: AnnotationTool, _ rect: NSRect, _ change: (Annotation) -> Void = { _ in }) -> Annotation {
        let result = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY), color: .black, strokeWidth: 2)
        change(result)
        return result
    }

    /// Every way to hide something in a drawing, in black.
    private func covers() -> [Annotation] {
        let picture = ImageProbe.solidImage(width: 36, height: 36, color: .black)
        return [
            annotation(.pixelate, Self.place(0)) { $0.censorMode = .solid },
            annotation(.pixelate, Self.place(1)) { $0.censorMode = .blur; $0.bakedBlurNSImage = picture },
            annotation(.blur, Self.place(2)) { $0.bakedBlurNSImage = picture },
            annotation(.filledRectangle, Self.place(3)),
            annotation(.rectangle, Self.place(4)) { $0.rectFillStyle = .fill },
            annotation(.ellipse, Self.place(5)) { $0.rectFillStyle = .fill },
        ]
    }

    /// On screen from 1 s to 2 s.
    private func drawing(_ annotations: [Annotation], entrance: Animation, exit: Animation) throws -> VideoAnnotationSegment {
        VideoAnnotationSegment(startTime: 1, endTime: 2, canvasSize: Self.canvas, annotationData: try XCTUnwrap(AnnotationSerializer.encode(annotations)),
                               fadeIn: 0.4, fadeOut: 0.3, entrance: entrance, exit: exit, stagger: 0.2)
    }

    /// The colour at the middle of a canvas rect.
    private func color(_ shot: InsertFixture.Shot, at rect: NSRect) -> [Int] {
        shot.color(rect.midX / Self.canvas.width, 1 - rect.midY / Self.canvas.height)
    }

    /// Like Studio's own censors, they cover the frame at their end too.
    private func checkCovers(_ shots: [InsertFixture.Shot], _ name: String) {
        for shot in shots {
            let hides = shot.time > 0.999 && shot.time < 2.001
            for index in covers().indices {
                XCTAssertEqual(InsertFixture.Mark(color(shot, at: Self.place(index))), hides ? .black : .recording, "\(name): cover \(index) at \(shot.time) s")
            }
        }
    }

    // MARK: Covers

    func testNothingADrawingHidesShowsThroughInAFile() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 90)
        let segment = try drawing([annotation(.arrow, NSRect(x: 20, y: 80, width: 200, height: 1))] + covers(), entrance: .draw, exit: .fade)
        document.edit([.segments, .render]) { $0.annotations = [segment] }
        for format in ["high", "medium", "gif"] {
            checkCovers(try InsertFixture.shots(try await InsertFixture.export(document, format, to: directory)), format)
        }
    }

    func testNoEntranceOrExitUncoversWhatADrawingHides() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 90)
        for animation in Animation.allCases {
            let segment = try drawing(covers(), entrance: animation, exit: animation)
            document.edit([.segments, .render]) { $0.annotations = [segment] }
            checkCovers(try InsertFixture.preview(document, at: [0.95, 1, 1.03, 1.2, 1.5, 1.8, 1.97, 2.05]), animation.rawValue)
        }
    }

    /// The rest of the drawing still moves as it was told to.
    func testWhatHidesNothingKeepsItsEntrance() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 90)
        let outline = annotation(.rectangle, NSRect(x: 100, y: 20, width: 100, height: 40)) { $0.strokeWidth = 12 }
        let edge = NSRect(x: 99, y: 38, width: 2, height: 2)
        let glass = annotation(.rectangle, Self.place(4)) { $0.rectFillStyle = .fill; $0.color = NSColor.black.withAlphaComponent(0.8) }
        let segment = try drawing([outline, covers()[0], glass], entrance: .fade, exit: .fade)
        // They come one after the other: this leaves a moment with all of them.
        segment.fadeIn = 0.2
        document.edit([.segments, .render]) { $0.annotations = [segment] }
        let shots = try InsertFixture.preview(document, at: [1, 1.65, 1.97])
        for place in [edge, Self.place(4)] {
            XCTAssertGreaterThan(color(shots[0], at: place)[1], 160, "not there yet")
            XCTAssertLessThan(color(shots[1], at: place)[1], 100, "there")
            XCTAssertGreaterThan(color(shots[2], at: place)[1], 130, "leaving")
        }
    }

    // MARK: Spotlights

    private let spot = NSRect(x: 200, y: 20, width: 80, height: 40)
    /// Dimmed by a spotlight on `spot`.
    private let outside = NSRect(x: 120, y: 20, width: 20, height: 20)

    /// With no entrance it is there from the first frame, which is also the one
    /// that "Hold video while shown" holds then.
    func testASpotlightWithoutAnEntranceIsThereAtOnce() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 90)
        let segment = try drawing([annotation(.highlight, spot)], entrance: .none, exit: .none)
        document.edit([.segments, .render, .timing]) { project in
            project.annotations = [segment]
            project.freezes = [VideoFreezeSegment(atTime: segment.holdTime, holdDuration: 0.5)]
        }
        for shot in try InsertFixture.shots(try await InsertFixture.export(document, "medium", to: directory)) {
            let green = color(shot, at: outside)[1]
            if shot.time < 0.99 || shot.time > 2.52 {
                XCTAssertGreaterThan(green, 150, "\(shot.time) s")
            } else if shot.time < 2.49 {
                XCTAssertLessThan(green, 135, "dimmed at \(shot.time) s, and all through the hold")
            }
        }
    }

    /// With one it fades, as it always has, also beside a censor.
    func testASpotlightFadesBesideACensorThatDoesNot() async throws {
        let document = try await InsertFixture.document(in: directory, frames: 90)
        for entrance in [Animation.fade, .draw, .slide] {
            let segment = try drawing([annotation(.highlight, spot), covers()[0]], entrance: entrance, exit: .pop)
            document.edit([.segments, .render]) { $0.annotations = [segment] }
            let shots = try InsertFixture.preview(document, at: [1, 1.2, 1.5, 1.85, 1.98])
            XCTAssertEqual(shots.map { InsertFixture.Mark(color($0, at: Self.place(0))) }, Array(repeating: .black, count: 5), "\(entrance)")
            let greens = shots.map { color($0, at: outside)[1] }
            XCTAssertGreaterThan(greens[0], 160, "\(entrance): not dimmed yet")
            XCTAssertLessThan(greens[2], 135, "\(entrance): dimmed")
            XCTAssertTrue(greens[1] > greens[2] + 15 && greens[1] < greens[0] - 15, "\(entrance): halfway there, \(greens)")
            XCTAssertTrue(greens[3] > greens[2] + 15 && greens[4] > greens[3] + 15, "\(entrance): leaving, \(greens)")
        }
    }
}
