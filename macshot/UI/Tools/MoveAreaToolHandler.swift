import Cocoa

/// Move area: drag a frame around a part of the screenshot, then drag the pixels
/// inside it somewhere else. The hole left behind is filled from the colors around it.
///
/// The frame is selected as soon as it is drawn, so the next drag moves its pixels
/// with the normal annotation drag. Nothing is cut before that: a frame that never
/// moves is gone when something else is selected.
final class MoveAreaToolHandler: AnnotationToolHandler {

    deinit {}  // as in Annotation: goes with the overlay

    let tool: AnnotationTool = .moveArea

    func start(at point: NSPoint, canvas: AnnotationCanvas) -> Annotation? {
        Annotation(tool: .moveArea, startPoint: point, endPoint: point, color: canvas.currentColor, strokeWidth: 0)
    }

    func update(to point: NSPoint, shiftHeld: Bool, canvas: AnnotationCanvas) {
        guard let annotation = canvas.activeAnnotation else { return }
        if shiftHeld {
            annotation.endPoint = snapSquare(point, from: annotation.startPoint)
            canvas.snapGuideX = nil
            canvas.snapGuideY = nil
        } else {
            annotation.endPoint = canvas.snapPoint(point, excluding: annotation)
        }
    }

    func finish(canvas: AnnotationCanvas) {
        guard let annotation = canvas.activeAnnotation else { return }
        canvas.activeAnnotation = nil
        canvas.snapGuideX = nil
        canvas.snapGuideY = nil
        // Only what is in the picture can be moved.
        let rect = annotation.boundingRect.intersection(canvas.captureDrawRect).intersection(canvas.selectionRect)
        if rect.width > 4, rect.height > 4 {
            annotation.startPoint = rect.origin
            annotation.endPoint = NSPoint(x: rect.maxX, y: rect.maxY)
            canvas.selectFramedArea(annotation)
        }
        canvas.setNeedsDisplay()
    }

    var cursor: NSCursor? { .crosshair }
}
