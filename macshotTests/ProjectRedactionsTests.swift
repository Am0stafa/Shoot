import Cocoa
import XCTest

/// A `.macshot` project holds the original image with every annotation as an
/// object on top. Saved flattened, nothing in the file may tell what its
/// redactions cover.
@MainActor
final class ProjectRedactionsTests: XCTestCase {

    private let settings: [String: Any?] = [
        "beautifyEnabled": false, "effectsPreset": nil, "effectsBrightness": nil, "effectsContrast": nil,
        "effectsSaturation": nil, "effectsSharpness": nil,
    ]
    private let size = NSSize(width: 160, height: 120)
    private let secret = NSRect(x: 50, y: 45, width: 60, height: 30)
    private var cover: NSRect { secret.insetBy(dx: -20, dy: -15) }

    // MARK: - Fixtures

    /// Random pixels at 2x. The seed only decides those inside `secret`.
    private func capture(seed: UInt64) -> NSImage {
        let width = Int(size.width) * 2, height = Int(size.height) * 2
        var outside = SeededGenerator(seed: 1), inside = SeededGenerator(seed: seed)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let point = NSPoint(x: (CGFloat(x) + 0.5) / 2, y: size.height - (CGFloat(y) + 0.5) / 2)
                let random = [outside.next(), inside.next()][secret.contains(point) ? 1 : 0]
                for channel in 0..<3 {
                    bytes[(y * width + x) * 4 + channel] = UInt8(truncatingIfNeeded: random >> UInt64(8 * channel + 8))
                }
            }
        }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: image, size: size)
    }

    private func annotation(_ tool: AnnotationTool, _ rect: NSRect, color: NSColor = .black) -> Annotation {
        let annotation = Annotation(tool: tool, startPoint: rect.origin, endPoint: NSPoint(x: rect.maxX, y: rect.maxY),
                                    color: color, strokeWidth: 2)
        annotation.randomSeed = 1  // it is in the file, and must not be what tells two files apart
        return annotation
    }

    private func censor(_ mode: CensorMode) -> Annotation {
        let censor = annotation(.pixelate, cover)
        censor.censorMode = mode
        return censor
    }

    private func shape(_ tool: AnnotationTool) -> Annotation {
        let shape = annotation(tool, cover)
        shape.rectFillStyle = .fill
        return shape
    }

    private func label(_ text: String, at origin: NSPoint) -> Annotation {
        let rect = NSRect(origin: origin, size: NSSize(width: 60, height: 16))
        let label = annotation(.text, rect, color: .red)
        label.text = text
        label.attributedText = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.red])
        label.textDrawRect = rect
        XCTAssertTrue(label.reRenderTextImage())
        return label
    }

    /// Shows the middle of `secret`, magnified, in the corner.
    private func loupe() -> Annotation {
        let loupe = annotation(.loupe, NSRect(x: 2, y: 2, width: 26, height: 26))
        loupe.loupeSourceRect = NSRect(x: 74, y: 54, width: 12, height: 12)
        return loupe
    }

    private func editor(on image: NSImage, _ annotations: [Annotation]) -> DetachedEditorWindowController {
        let view = EditorView()
        view.frame = NSRect(origin: .zero, size: size)
        view.screenshotImage = image
        view.applySelection(NSRect(origin: .zero, size: size))
        for annotation in annotations { view.rebakeEffect(of: annotation) }
        view.annotations = annotations
        let controller = DetachedEditorWindowController(windowlessFor: view)
        addTeardownBlock { @MainActor in withExtendedLifetime(view) {} }
        return controller
    }

    private func archive(_ controller: DetachedEditorWindowController,
                         _ choice: ProjectRedactions.Choice) throws -> MacshotProjectArchive {
        controller.askAboutRedactions = { _, answer in answer(choice) }
        var saved: MacshotProjectFile.Snapshot?
        controller.captureProjectSave(askAgain: true) { saved = $0?.0 }
        return try PropertyListDecoder().decode(MacshotProjectArchive.self, from: try XCTUnwrap(saved).encoded())
    }

    /// The encoder writes the keys in any order.
    private func json(_ data: Data?) throws -> NSObject? {
        try data.map { try XCTUnwrap(try JSONSerialization.jsonObject(with: $0) as? NSObject) }
    }

    private func pixels(_ png: Data?) throws -> PixelGrid {
        try PixelGrid(try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(png))?.cgImage))
    }

    private func largestDifference(_ a: PixelGrid, _ b: PixelGrid) -> Int {
        guard a.width == b.width, a.height == b.height else { return 256 }
        var largest = 0
        for y in 0..<a.height {
            for x in 0..<a.width {
                for (one, other) in zip(a.rgba(x, y), b.rgba(x, y)) {
                    largest = max(largest, abs(Int(one) - Int(other)))
                }
            }
        }
        return largest
    }

    // MARK: - What the file holds

    /// Two captures that differ only in what is covered give the same file,
    /// so the file can't tell them apart.
    func testAFlattenedProjectSaysNothingAboutWhatIsCovered() throws {
        try withDefaults(settings) {
            let covers: [(String, () -> [Annotation])] = [
                ("solid", { [self.censor(.solid)] }), ("erase", { [self.censor(.erase)] }),
                ("scramble", { [self.censor(.scramble)] }),
                ("filled rectangle", { [self.shape(.filledRectangle)] }),
                ("rectangle", { [self.shape(.rectangle)] }), ("ellipse", { [self.shape(.ellipse)] }),
                ("under a loupe", { [self.censor(.solid), self.loupe()] }),
                ("a loupe under it", { [self.loupe(), self.shape(.filledRectangle)] }),
            ]
            for (name, annotations) in covers {
                let flat = try [7, 8].map { try archive(editor(on: capture(seed: $0), annotations()), .flatten) }
                XCTAssertNotNil(flat[0].imagePNG)
                XCTAssertNotNil(flat[0].flattenedPNG)
                XCTAssertEqual(flat[0].imagePNG, flat[1].imagePNG, name)
                XCTAssertEqual(flat[0].flattenedPNG, flat[1].flattenedPNG, name)
                XCTAssertEqual(try json(flat[0].annotationsJSON), try json(flat[1].annotationsJSON), name)
                XCTAssertEqual(try json(flat[0].editStateJSON), try json(flat[1].editStateJSON), name)

                let editable = try [7, 8].map { try archive(editor(on: capture(seed: $0), annotations()), .keepEditable) }
                XCTAssertNotEqual(editable[0].imagePNG, editable[1].imagePNG, "\(name): the original is in there")
            }
        }
    }

    func testAFlattenedProjectHasNoRedactionLeftToRemove() throws {
        try withDefaults(settings) {
            let original = try PixelGrid(capture(seed: 7))
            for mode in CensorMode.allCases {
                let saved = try archive(editor(on: capture(seed: 7), [censor(mode)]), .flatten)
                XCTAssertNil(saved.annotationsJSON, "\(mode)")
                let image = try pixels(saved.imagePNG)
                XCTAssertEqual(largestDifference(image, try pixels(saved.flattenedPNG)), 0, "\(mode)")
                var same = 0
                for y in 92..<148 { for x in 102..<218 where image.rgba(x, y) == original.rgba(x, y) { same += 1 } }
                XCTAssertLessThan(same, 10, "\(mode): the noise under the censor is gone")
                XCTAssertEqual(image.rgba(4, 4), original.rgba(4, 4), "\(mode): the rest stays as it was")
            }
        }
    }

    /// Text under a filled shape is an object of its own: left in the file, it
    /// could be read without opening the project at all.
    func testTextUnderAShapeIsNotInTheFile() throws {
        try withDefaults(settings) {
            let annotations = { [self.label("hunter2", at: self.secret.origin), self.shape(.rectangle),
                                 self.label("public", at: NSPoint(x: 4, y: 100))] }
            let texts = { (saved: MacshotProjectArchive) throws -> [String?] in
                try XCTUnwrap(AnnotationSerializer.decode(try XCTUnwrap(saved.annotationsJSON), requireAll: true)).map(\.text)
            }
            let editable = try archive(editor(on: capture(seed: 7), annotations()), .keepEditable)
            XCTAssertEqual(try texts(editable), ["hunter2", nil, "public"])
            let flat = try archive(editor(on: capture(seed: 7), annotations()), .flatten)
            XCTAssertEqual(try texts(flat), ["public"], "what nothing covers stays editable")
        }
    }

    // MARK: - What it looks like

    func testFlatteningChangesNothingYouSee() throws {
        try withDefaults(settings) {
            let highlight = { (x: CGFloat) in self.annotation(.highlight, NSRect(x: x, y: 10, width: 40, height: 60)) }
            let arrow = { self.annotation(.arrow, NSRect(x: 20, y: 20, width: 100, height: 70), color: .red) }
            let scenes: [(String, () -> [Annotation], left: [AnnotationTool])] = [
                ("censors", { [arrow(), self.censor(.pixelate)] }, [.arrow]),
                ("a shape", { [arrow(), self.shape(.ellipse), arrow()] }, [.arrow]),
                ("a spotlight and a censor", { [self.censor(.blur), highlight(30), arrow()] }, [.highlight, .arrow]),
                ("spotlights around a shape", { [highlight(20), self.shape(.filledRectangle), highlight(90), arrow()] }, [.arrow]),
            ]
            for (name, annotations, left) in scenes {
                let before = try pixels(archive(editor(on: capture(seed: 7), annotations()), .keepEditable).flattenedPNG)
                let saved = try archive(editor(on: capture(seed: 7), annotations()), .flatten)
                XCTAssertEqual(largestDifference(before, try pixels(saved.flattenedPNG)), 0, name)

                // Opened again, the canvas has the same picture.
                let data = try PropertyListEncoder().encode(saved)
                guard case .editable(let image, let restored, _) =
                        try MacshotProjectFile.contents(of: try MacshotProjectFile.decode(data)) else {
                    return XCTFail("\(name): expected an editable project")
                }
                XCTAssertEqual(restored.map(\.tool), left, name)
                let reopened = try PixelGrid(try XCTUnwrap(AnnotationCompositor.render(restored, over: image)))
                XCTAssertLessThanOrEqual(largestDifference(before, reopened), 2, name)
            }
        }
    }

    // MARK: - The question

    func testTheQuestionIsAskedOncePerEditorAndForEverySaveAs() throws {
        withDefaults(settings) {
            let controller = editor(on: capture(seed: 7), [censor(.solid)])
            var asked = 0
            var answer: ProjectRedactions.Choice?
            controller.askAboutRedactions = { _, completion in
                asked += 1
                completion(answer)
            }
            let saves = { (askAgain: Bool) -> Bool in
                var saved = false
                controller.captureProjectSave(askAgain: askAgain) { saved = $0 != nil }
                return saved
            }
            XCTAssertFalse(saves(false), "canceled: nothing is saved")
            XCTAssertEqual(asked, 1)
            answer = .flatten
            XCTAssertTrue(saves(false))
            XCTAssertEqual(asked, 2, "a canceled question isn't an answer")
            XCTAssertTrue(saves(false))
            XCTAssertEqual(asked, 2)
            XCTAssertTrue(saves(true))
            XCTAssertEqual(asked, 3)
        }
    }

    func testAProjectWithoutRedactionsIsSavedWithoutAQuestion() throws {
        withDefaults(settings) {
            let controller = editor(on: capture(seed: 7), [annotation(.arrow, cover), annotation(.rectangle, cover)])
            controller.askAboutRedactions = { _, _ in XCTFail("nothing is hidden here") }
            var saved = false
            controller.captureProjectSave(askAgain: true) { saved = $0 != nil }
            XCTAssertTrue(saved)
        }
    }

    /// The open editor goes on as it was, so the redaction can still be moved.
    func testTheOpenEditorKeepsItsRedactions() throws {
        try withDefaults(settings) {
            let box = censor(.solid)
            let controller = editor(on: capture(seed: 7), [box])
            _ = try archive(controller, .flatten)
            box.move(dx: 0, dy: 20)
            let moved = try pixels(archive(controller, .flatten).imagePNG)
            // This row was covered by the first save only.
            XCTAssertEqual(moved.rgba(120, 170), try PixelGrid(capture(seed: 7)).rgba(120, 170))
        }
    }
}
