import Cocoa
import XCTest

/// A shape filled with a nearly opaque color counts as a redaction: history and projects
/// forget what is under it. So nothing of that may be left in the picture, not even what
/// only shows after a change of its levels.
@MainActor
final class FilledShapeRedactionTests: XCTestCase {
    private typealias Secrecy = CensorSecrecyTests

    private func shape(_ tool: AnnotationTool, opacity: CGFloat) -> Annotation {
        let shape = Annotation(tool: tool, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 60, y: 50),
                               color: NSColor.black.withAlphaComponent(opacity), strokeWidth: 2)
        shape.rectFillStyle = .fill
        return shape
    }

    func testAShapeHidesEverythingOrDoesNotCountAsARedaction() throws {
        // All of it lies under the ellipse too.
        let secret = NSRect(x: 28, y: 26, width: 24, height: 18)
        let captures = [UInt64(7), 8].map { Secrecy.capture(scale: 2, seed: $0, under: secret) }
        for tool in [AnnotationTool.rectangle, .ellipse, .filledRectangle] {
            for percent in 1...100 {
                let shape = shape(tool, opacity: CGFloat(percent) / 100)
                let outputs = try captures.map { try PixelGrid(try XCTUnwrap(AnnotationCompositor.render([shape], over: $0))) }
                let hidesEverything = outputs[0].differences(from: outputs[1]) == 0
                XCTAssertEqual(hidesEverything, percent > 90, "\(tool) at \(percent) %")
                XCTAssertEqual(shape.isRedaction, hidesEverything, "\(tool) at \(percent) %")
            }
        }
    }
}
