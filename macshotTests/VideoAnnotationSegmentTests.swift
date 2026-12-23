import AppKit
import XCTest

/// Video annotations are screenshot drawings pinned to a time range. The
/// drawing has to survive the project file and land on the same spot of the
/// video it was drawn over.
final class VideoAnnotationSegmentTests: XCTestCase {

    private func arrowData() throws -> Data {
        let arrow = Annotation(tool: .arrow, startPoint: NSPoint(x: 10, y: 20), endPoint: NSPoint(x: 90, y: 60),
                               color: .red, strokeWidth: 4)
        return try XCTUnwrap(AnnotationSerializer.encode([arrow]))
    }

    func testProjectRoundTripKeepsTheDrawing() throws {
        let project = VideoProject(sourceDuration: 30, look: VideoLook())
        project.annotations = [VideoAnnotationSegment(startTime: 2, endTime: 5, canvasSize: CGSize(width: 200, height: 100),
                                                      annotationData: try arrowData())]
        let copy = try XCTUnwrap(project.copy())
        XCTAssertEqual(copy.encoded(), project.encoded())
        XCTAssertTrue(copy.hasEdits)
        let drawing = copy.annotations[0].annotations
        XCTAssertEqual(drawing.map(\.tool), [.arrow])
        XCTAssertEqual(drawing[0].endPoint, NSPoint(x: 90, y: 60))
        XCTAssertEqual(copy.annotations[0].summary, "Arrow")
    }

    func testMissingFieldsDecodeLenientlyAndEmptyDrawingsAreDropped() throws {
        let data = try arrowData().base64EncodedString()
        let json = """
        {"sourceDuration": 20, "annotations": [
          {"startTime": 1, "endTime": 3, "annotationData": "\(data)"},
          {"startTime": 4, "endTime": 6},
          {"startTime": 25, "endTime": 30, "annotationData": "\(data)"},
          "garbage"]}
        """
        let project = try XCTUnwrap(VideoProject.decode(Data(json.utf8)))
        XCTAssertEqual(project.annotations.count, 1, "empty and out-of-range drawings are dropped")
        let segment = project.annotations[0]
        XCTAssertEqual(segment.canvasSize, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(segment.fadeIn, VideoAnnotationSegment.defaultFade)
    }

    func testCanvasRectsMapToTopLeftNormalizedContent() {
        let segment = VideoAnnotationSegment(startTime: 0, endTime: 1, canvasSize: CGSize(width: 200, height: 100),
                                             annotationData: Data())
        // Bottom-left quarter of the canvas is the bottom-left quarter of the video.
        XCTAssertEqual(segment.contentRect(forCanvas: CGRect(x: 0, y: 0, width: 100, height: 50)),
                       CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5))
        XCTAssertEqual(segment.contentRect(forCanvas: CGRect(x: 0, y: 0, width: 200, height: 100)),
                       CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testHoldLandsAfterTheFadeIn() {
        let segment = VideoAnnotationSegment(startTime: 2, endTime: 5, canvasSize: CGSize(width: 10, height: 10),
                                             annotationData: Data(), fadeIn: 0.2)
        XCTAssertEqual(segment.holdTime, 2.2, accuracy: 1e-9)
        XCTAssertEqual(segment.opacity(at: segment.holdTime), 1, accuracy: 1e-6)
    }

    private func items(_ count: Int) throws -> Data {
        try XCTUnwrap(AnnotationSerializer.encode((0..<count).map {
            Annotation(tool: .line, startPoint: NSPoint(x: 40, y: 20 + $0 * 8), endPoint: NSPoint(x: 280, y: 20 + $0 * 8), color: .red, strokeWidth: 6)
        }))
    }

    /// With many items coming one by one, the moment to hold was the drawing's
    /// very end, when all of it had left again.
    func testTheHoldShowsAsMuchAsThereEverIs() throws {
        for exit in [VideoAnnotationSegment.Animation.none, .fade, .draw] {
            for fadeOut in [0, 0.4] {
                for count in [1, 4, 9, 12, 20] {
                    let segment = VideoAnnotationSegment(startTime: 2, endTime: 5, canvasSize: CGSize(width: 320, height: 180), annotationData: try items(count),
                                                         fadeIn: 0.5, fadeOut: fadeOut, entrance: .draw, exit: exit, stagger: 0.25)
                    func shown(_ time: Double) -> [CGFloat] {
                        (0..<count).map { index in
                            let state = VideoAnnotationMotion.state(t: time, segmentStart: 2, segmentEnd: 5, layerIndex: index, stagger: 0.25,
                                                                    entrance: .draw, exit: exit, fadeIn: 0.5, fadeOut: fadeOut)
                            return state.opacity * (state.revealProgress ?? 1)
                        }
                    }
                    let most = stride(from: 2, to: 5, by: 0.005).map { shown($0).reduce(0, +) }.max() ?? 0, name = "\(count) items, \(exit) \(fadeOut)"
                    // An exit that draws starts slowly: the last items gain a little more than the others lose.
                    XCTAssertGreaterThan(shown(segment.holdTime).reduce(0, +), most - 0.1, name)
                    if count < 9 { XCTAssertEqual(segment.holdTime, 2.5 + 0.25 * Double(count - 1), accuracy: 1e-9, "\(name): as before") }
                }
            }
        }
    }

    /// Where the preview goes when a drawing is done. It stayed at the first
    /// moment, when nothing of it is there yet.
    @MainActor
    func testADrawingIsWholeWhereThePreviewGoes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await InsertFixture.document(in: directory)
        for entrance in VideoAnnotationSegment.Animation.allCases {
            let segment = VideoAnnotationSegment(startTime: 1, endTime: 3, canvasSize: CGSize(width: 320, height: 180), annotationData: try items(3),
                                                 fadeIn: 0.5, entrance: entrance, stagger: 0.2)
            document.edit([.segments, .render]) { $0.annotations = [segment] }
            let shots = try InsertFixture.preview(document, at: [1, segment.holdTime])
            for (shot, isThere) in zip(shots, [entrance == .none, true]) {
                for line in 0..<3 {
                    for x in [50, 160, 270] {
                        XCTAssertEqual(InsertFixture.Mark(shot.color(CGFloat(x) / 320, 1 - CGFloat(20 + line * 8) / 180)), isThere ? .red : .recording,
                                       "\(entrance), line \(line) at \(shot.time)")
                    }
                }
            }
            XCTAssertEqual(segment.isWhole(at: 1), entrance == .none)
            XCTAssertTrue(segment.isWhole(at: segment.holdTime) && segment.isWhole(at: 2.5), "\(entrance)")
            XCTAssertFalse(segment.isWhole(at: 0.9) || segment.isWhole(at: 2.95), "\(entrance)")
        }
    }

    /// Studio stays usable while a drawing is open in its window. What Done
    /// brought back for one deleted there meanwhile was dropped.
    func testADrawingDeletedWhileItWasOpenComesBack() throws {
        let drawing = VideoAnnotationSegment(startTime: 1, endTime: 3, canvasSize: CGSize(width: 320, height: 180), annotationData: try items(1))
        let project = VideoProject(sourceDuration: 5, look: VideoLook())
        project.annotations = [drawing]
        XCTAssertTrue(project.drawing(drawing) === drawing)
        // An undo replaces the project's segments with copies.
        let undone = try XCTUnwrap(project.copy())
        XCTAssertTrue(undone.drawing(drawing) === undone.annotations[0])
        XCTAssertFalse(undone.annotations[0] === drawing)
        XCTAssertEqual(undone.annotations.count, 1)
        project.annotations = []
        XCTAssertTrue(project.drawing(drawing) === drawing)
        XCTAssertEqual(project.annotations.map(\.id), [drawing.id])
        XCTAssertEqual(project.annotations.map(\.startTime), [1])
    }

    func testRetinaRecordingsGetPointSizedCanvases() {
        XCTAssertEqual(VideoAnnotationSegment.canvasSize(forContent: CGSize(width: 3024, height: 1964)),
                       CGSize(width: 1512, height: 982))
        XCTAssertEqual(VideoAnnotationSegment.canvasSize(forContent: CGSize(width: 1920, height: 1080)),
                       CGSize(width: 1920, height: 1080))
    }

    // MARK: - Remembered animation style

    func testRememberedAnimationStyleRoundTrips() throws {
        withDefaults(["videoAnnotationLastUsedStyle": nil]) {
            let seg = VideoAnnotationSegment(startTime: 0, endTime: 3, canvasSize: CGSize(width: 10, height: 10),
                                             annotationData: Data(), entrance: .wipe, exit: .slide, stagger: 0.4)
            seg.fadeIn = 1.1
            seg.fadeOut = 0.6
            seg.rememberAnimationStyle()

            // A brand new drawing picks up exactly what was just remembered,
            // without waiting for the debounced UserDefaults write.
            let remembered = VideoAnnotationSegment.lastUsedAnimationDefaults()
            XCTAssertEqual(remembered.entrance, .wipe)
            XCTAssertEqual(remembered.exit, .slide)
            XCTAssertEqual(remembered.fadeIn, 1.1, accuracy: 1e-9)
            XCTAssertEqual(remembered.fadeOut, 0.6, accuracy: 1e-9)
            XCTAssertEqual(remembered.stagger, 0.4, accuracy: 1e-9)
        }
    }

    func testRememberedStaggerIsClamped() {
        withDefaults(["videoAnnotationLastUsedStyle": nil]) {
            let seg = VideoAnnotationSegment(startTime: 0, endTime: 3, canvasSize: CGSize(width: 10, height: 10),
                                             annotationData: Data())
            seg.stagger = VideoAnnotationSegment.maxStagger + 5 // bypasses the initializer's clamp
            seg.rememberAnimationStyle()
            XCTAssertEqual(VideoAnnotationSegment.lastUsedAnimationDefaults().stagger, VideoAnnotationSegment.maxStagger)
        }
    }

    // MARK: - Stage transform (offset/scale/rotation)

    func testStageTransformRoundTrips() throws {
        let segment = VideoAnnotationSegment(startTime: 0, endTime: 3, canvasSize: CGSize(width: 10, height: 10),
                                             annotationData: try arrowData(), offset: CGPoint(x: 0.2, y: -0.1),
                                             scale: 2.5, rotation: .pi / 3)
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        project.annotations = [segment]
        let copy = try XCTUnwrap(project.copy())
        XCTAssertEqual(copy.encoded(), project.encoded())
        let decoded = copy.annotations[0]
        XCTAssertEqual(decoded.offset, CGPoint(x: 0.2, y: -0.1))
        XCTAssertEqual(decoded.scale, 2.5, accuracy: 1e-9)
        XCTAssertEqual(decoded.rotation, .pi / 3, accuracy: 1e-9)
    }

    func testStageTransformDecodesToIdentityWhenAbsent() throws {
        // A project saved before the stage transform existed has none of
        // these keys at all — must decode as identity, not zero-everything
        // (scale 0 would collapse the drawing to nothing).
        let json = """
        {"sourceDuration": 5, "annotations": [
          {"startTime": 0, "endTime": 2, "annotationData": "\(try arrowData().base64EncodedString())"}
        ]}
        """
        let project = try XCTUnwrap(VideoProject.decode(Data(json.utf8)))
        let segment = try XCTUnwrap(project.annotations.first)
        XCTAssertEqual(segment.offset, .zero)
        XCTAssertEqual(segment.scale, 1, accuracy: 1e-9)
        XCTAssertEqual(segment.rotation, 0, accuracy: 1e-9)
        XCTAssertFalse(segment.hasTransform)
    }

    /// A drawing from before it was kept has its picture from its start.
    func testTheTimeOfItsPictureIsKept() throws {
        let segment = VideoAnnotationSegment(startTime: 1, endTime: 3, canvasSize: CGSize(width: 10, height: 10), annotationData: try arrowData(), pictureTime: 1.5)
        let project = VideoProject(sourceDuration: 10, look: VideoLook())
        project.annotations = [segment]
        XCTAssertEqual(try XCTUnwrap(project.copy()).annotations[0].pictureTime, 1.5)
        segment.pictureTime = nil
        let copy = try XCTUnwrap(project.copy())
        XCTAssertNil(copy.annotations[0].pictureTime)
        XCTAssertFalse(String(decoding: copy.encoded(), as: UTF8.self).contains("pictureTime"))
    }

    func testScaleClampsToTheModelRange() {
        let segment = VideoAnnotationSegment(startTime: 0, endTime: 3, canvasSize: CGSize(width: 10, height: 10),
                                             annotationData: Data(), scale: 50)
        XCTAssertEqual(segment.scale, VideoAnnotationSegment.maxScale, accuracy: 1e-9)
        segment.scale = VideoAnnotationSegment.clampedScale(-3)
        XCTAssertEqual(segment.scale, VideoAnnotationSegment.minScale, accuracy: 1e-9)
        XCTAssertEqual(VideoAnnotationSegment.clampedScale(.nan), 1)
    }

    /// `canvasDelta` must be the exact inverse of `contentRect(forCanvas:)`'s
    /// translation: shifting a canvas rect by the delta for a given content
    /// offset produces a content rect shifted by that same offset — this is
    /// the math `editAnnotation` uses to bake `offset` into the annotations
    /// before reopening the drawing editor.
    func testCanvasDeltaInvertsContentRectForCanvas() {
        let segment = VideoAnnotationSegment(startTime: 0, endTime: 1, canvasSize: CGSize(width: 200, height: 100),
                                             annotationData: Data())
        let offset = CGPoint(x: 0.1, y: -0.2)
        let delta = VideoAnnotationSegment.canvasDelta(forContentOffset: offset, canvasSize: segment.canvasSize)
        let original = CGRect(x: 40, y: 30, width: 20, height: 10)
        let shifted = original.offsetBy(dx: delta.x, dy: delta.y)
        let originalContent = segment.contentRect(forCanvas: original)
        let shiftedContent = segment.contentRect(forCanvas: shifted)
        XCTAssertEqual(shiftedContent.origin.x, originalContent.origin.x + offset.x, accuracy: 1e-9)
        XCTAssertEqual(shiftedContent.origin.y, originalContent.origin.y + offset.y, accuracy: 1e-9)
    }

    func testHasTransformDetectsAnyNonIdentityComponent() {
        let identity = VideoAnnotationSegment(startTime: 0, endTime: 3, canvasSize: CGSize(width: 10, height: 10),
                                              annotationData: Data())
        XCTAssertFalse(identity.hasTransform)
        identity.offset = CGPoint(x: 0.01, y: 0)
        XCTAssertTrue(identity.hasTransform)
    }

    // MARK: - Hold freeze follows holdTime

    func testHoldFreezeFollowsHoldTimeChanges() {
        let segment = VideoAnnotationSegment(startTime: 2, endTime: 5, canvasSize: CGSize(width: 10, height: 10),
                                             annotationData: Data(), fadeIn: 0.2)
        let freeze = VideoFreezeSegment(atTime: segment.holdTime, holdDuration: 2)
        let unrelated = VideoFreezeSegment(atTime: 20, holdDuration: 1)
        let oldHold = segment.holdTime

        // Changing the entrance duration moves `holdTime`; the freeze that
        // was sitting on it moves with it, in place. A freeze elsewhere is
        // untouched — its `atTime` doesn't match the old hold time.
        segment.fadeIn = 0.6
        XCTAssertGreaterThan(abs(segment.holdTime - oldHold), 1e-9, "the entrance duration change should move holdTime")
        VideoAnnotationSegment.relocateHoldFreeze(in: [freeze, unrelated], from: oldHold, to: segment.holdTime, tolerance: 1e-6)
        XCTAssertEqual(freeze.atTime, segment.holdTime, accuracy: 1e-9)
        XCTAssertEqual(unrelated.atTime, 20, accuracy: 1e-9)

        // No freeze at all sitting at the old time: nothing to move.
        let none: [VideoFreezeSegment] = []
        VideoAnnotationSegment.relocateHoldFreeze(in: none, from: 100, to: 200, tolerance: 1e-6)

        // Within the half-frame tolerance still counts as "the same freeze".
        let close = VideoFreezeSegment(atTime: oldHold + 0.004, holdDuration: 1)
        VideoAnnotationSegment.relocateHoldFreeze(in: [close], from: oldHold, to: 9, tolerance: 0.01)
        XCTAssertEqual(close.atTime, 9, accuracy: 1e-9)

        // Outside the tolerance, it's not considered the same freeze.
        let far = VideoFreezeSegment(atTime: oldHold + 0.5, holdDuration: 1)
        VideoAnnotationSegment.relocateHoldFreeze(in: [far], from: oldHold, to: 9, tolerance: 0.01)
        XCTAssertEqual(far.atTime, oldHold + 0.5, accuracy: 1e-9)
    }
}
