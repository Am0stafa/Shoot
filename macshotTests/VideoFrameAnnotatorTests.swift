import Cocoa
import XCTest

/// Annotate Frame: what is drawn there has to reach the video as it looks in
/// that window.
@MainActor
final class VideoFrameAnnotatorTests: XCTestCase {
    private let settings: [String: Any?] = ["beautifyEnabled": false, "effectsPreset": nil, "autoRedactCensorMode": nil, "censorMode": nil]
    private let secret = NSRect(x: 60, y: 60, width: 80, height: 20)

    /// The window without a window, and what it handed back.
    @MainActor
    private final class Session {
        let view: EditorView
        private(set) var results: [[Annotation]?] = []
        private(set) var annotator: VideoFrameAnnotator!
        /// Stands in for the search and answers when the test says so.
        private(set) var searches: [(request: AutoRedactor.Request, answer: (AutoRedactor.Outcome) -> Void)] = []

        init(size: NSSize = NSSize(width: 240, height: 180)) {
            view = EditorView()
            view.frame = NSRect(origin: .zero, size: size)
            view.screenshotImage = ImageProbe.solidImage(width: Int(size.width), height: Int(size.height), color: .white)
            view.applySelection(NSRect(origin: .zero, size: size))
            annotator = VideoFrameAnnotator(windowlessFor: view) { [unowned self] in results.append($0) }
            view.redactions.redactor = { [unowned self] request, completion in
                searches.append((request, completion))
                return nil
            }
        }

        /// As Done and Return do.
        func done() { annotator.overlayViewDidRequestQuickSave() }

        func find(_ place: NSRect, search index: Int = 0) {
            let censor = Annotation(tool: .pixelate, startPoint: place.origin, endPoint: NSPoint(x: place.maxX, y: place.maxY),
                                    color: .black, strokeWidth: 0)
            censor.censorMode = .solid
            censor.sourceImage = searches[index].request.image
            censor.sourceImageBounds = searches[index].request.imageBounds
            censor.bakePixelate()
            searches[index].answer(.found([censor]))
        }
    }

    // MARK: A redaction that is still searching

    func testDoneWaitsForWhatARedactionFinds() throws {
        try withDefaults(settings) {
            let session = Session()
            session.view.performAutoRedact()
            session.done()
            XCTAssertTrue(session.results.isEmpty, "the drawing went into the video without its covers")
            session.find(secret)
            XCTAssertEqual(session.results.count, 1)
            let drawing = try XCTUnwrap(try XCTUnwrap(session.results.first))
            XCTAssertEqual(drawing.map(\.tool), [.pixelate])
            XCTAssertEqual(drawing.first?.boundingRect, secret)
            session.done()
            XCTAssertEqual(session.results.count, 1, "handed back once")
        }
    }

    func testDoneAfterASearchThatFoundNothingIsAskedForAgain() {
        withDefaults(settings) {
            let session = Session()
            session.view.performAutoRedact()
            session.done()
            session.searches[0].answer(.nothing)
            XCTAssertTrue(session.results.isEmpty)
            XCTAssertTrue(session.view.overlayErrorMessage?.hasPrefix(L("No sensitive text found")) == true)
            session.done()
            XCTAssertEqual(session.results.count, 1)
        }
    }

    func testClosingDuringASearchAsksFirst() {
        withDefaults(settings) {
            let session = Session()
            XCTAssertFalse(session.annotator.closeNeedsConfirmation, "nothing drawn yet")
            session.view.performAutoRedact()
            XCTAssertTrue(session.annotator.closeNeedsConfirmation)
            session.view.cancelRedactions()
            XCTAssertFalse(session.annotator.closeNeedsConfirmation)
        }
    }

    // MARK: Censors

    /// One whose cover was never made, or was taken away, hides nothing once it
    /// is saved: a video has no picture to make it from.
    func testEveryCensorLeavesWithItsCover() throws {
        try withDefaults(settings) {
            let session = Session()
            let censor = Annotation(tool: .pixelate, startPoint: secret.origin, endPoint: NSPoint(x: secret.maxX, y: secret.maxY),
                                    color: .black, strokeWidth: 0)
            censor.censorMode = .solid
            session.view.annotations = [censor]
            session.done()
            let drawing = try XCTUnwrap(try XCTUnwrap(session.results.first))
            XCTAssertNotNil(drawing.first?.bakedBlurNSImage)
        }
    }
}
