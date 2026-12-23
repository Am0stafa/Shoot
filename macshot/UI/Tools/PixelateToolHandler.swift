import Cocoa

/// Handles the unified censor tool, in every `CensorMode`.
/// Shift-constrains to square.
/// Captures composited image source for pixelate/blur baking.
final class PixelateToolHandler: AnnotationToolHandler {

    deinit {}  // as in Annotation: goes with the overlay

    let tool: AnnotationTool = .pixelate
    static let cornerRadiusKey = "censorCornerRadius"

    func start(at point: NSPoint, canvas: AnnotationCanvas) -> Annotation? {
        let mode = canvas.currentCensorMode
        let annotation = Annotation(
            tool: .pixelate,
            startPoint: point,
            endPoint: point,
            color: canvas.opacityAppliedColor(for: .pixelate),
            strokeWidth: canvas.currentStrokeWidth
        )
        annotation.censorMode = mode
        // Text that is found in it is covered with square corners.
        if !UserDefaults.standard.bool(forKey: "censorTextOnly") {
            annotation.rectCornerRadius = Annotation.savedCornerRadius(Self.cornerRadiusKey)
        }
        // These two show nothing of the picture; all others are made from it.
        if mode != .solid, mode != .transparent {
            annotation.sourceImage = canvas.screenshotImage
            annotation.sourceImageBounds = canvas.captureDrawRect
        }
        return annotation
    }

    func update(to point: NSPoint, shiftHeld: Bool, canvas: AnnotationCanvas) {
        guard let annotation = canvas.activeAnnotation else { return }
        var clampedPoint = point

        if shiftHeld {
            clampedPoint = snapSquare(point, from: annotation.startPoint)
            canvas.snapGuideX = nil
            canvas.snapGuideY = nil
        } else {
            clampedPoint = canvas.snapPoint(point, excluding: annotation)
        }

        annotation.endPoint = clampedPoint
    }

    func finish(canvas: AnnotationCanvas) {
        guard let annotation = canvas.activeAnnotation else { return }
        let dx = abs(annotation.endPoint.x - annotation.startPoint.x)
        let dy = abs(annotation.endPoint.y - annotation.startPoint.y)
        guard dx > 2 || dy > 2 else {
            canvas.activeAnnotation = nil
            canvas.setNeedsDisplay()
            return
        }

        if UserDefaults.standard.bool(forKey: "censorTextOnly") {
            canvas.activeAnnotation = nil
            canvas.setNeedsDisplay()
            canvas.censorText(in: annotation.boundingRect, mode: annotation.censorMode, color: annotation.color)
        } else {
            commitAnnotation(annotation, canvas: canvas)
        }
    }
}
