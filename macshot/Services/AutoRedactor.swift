import Cocoa
import Vision

/// Covers what should not be seen: Vision reads the text, `SensitiveTextDetector`
/// says what in it is sensitive, and every match becomes a redaction annotation
/// (filled rect, blur, or pixelate).
enum AutoRedactor {

    // MARK: - Public API

    /// Redact PII patterns in the selected region. Runs OCR on background thread, calls completion with annotations.
    static func redactPII(
        screenshot: NSImage,
        selectionRect: NSRect,
        captureDrawRect: NSRect,
        redactTool: AnnotationTool,
        color: NSColor,
        sourceImage: NSImage?,
        sourceImageBounds: NSRect,
        completion: @escaping ([Annotation]) -> Void
    ) {
        let cgImage = cropToCGImage(screenshot: screenshot, selectionRect: selectionRect, captureDrawRect: captureDrawRect)
        guard let cgImage = cgImage else { completion([]); return }
        let detector = SensitiveTextDetector(kinds: RedactionPreferences.enabledKinds)
        let censorMode = CensorMode(rawValue: UserDefaults.standard.integer(forKey: "censorMode")) ?? .pixelate

        DispatchQueue.global(qos: .userInitiated).async {
            VisionOCR.performTextRecognition(cgImage: cgImage, includeCharacterBoxes: true) { observations, _ in
                let annotations = buildPIIRedactions(
                    observations: observations, selectionRect: selectionRect,
                    redactTool: redactTool, color: color,
                    sourceImage: sourceImage, sourceImageBounds: sourceImageBounds,
                    detector: detector
                )
                for ann in annotations { ann.censorMode = censorMode; ann.bakePixelate() }
                DispatchQueue.main.async { completion(annotations) }
            }
        }
    }

    /// Redact ALL text in the selected region (not just PII). Runs OCR, calls completion with annotations.
    static func redactAllText(
        screenshot: NSImage,
        selectionRect: NSRect,
        captureDrawRect: NSRect,
        redactTool: AnnotationTool,
        color: NSColor,
        sourceImage: NSImage?,
        sourceImageBounds: NSRect,
        completion: @escaping ([Annotation]) -> Void
    ) {
        let cgImage = cropToCGImage(screenshot: screenshot, selectionRect: selectionRect, captureDrawRect: captureDrawRect)
        guard let cgImage = cgImage else { completion([]); return }

        DispatchQueue.global(qos: .userInitiated).async {
            VisionOCR.performTextRecognition(cgImage: cgImage) { observations, _ in
                let groupID = UUID()
                let padding: CGFloat = 2
                var annotations: [Annotation] = []

                for observation in observations {
                    let box = observation.boundingBox
                    let viewX = selectionRect.origin.x + box.origin.x * selectionRect.width - padding
                    let viewY = selectionRect.origin.y + box.origin.y * selectionRect.height - padding
                    let viewW = box.width * selectionRect.width + padding * 2
                    let viewH = box.height * selectionRect.height + padding * 2
                    let ann = Annotation(tool: redactTool,
                        startPoint: NSPoint(x: viewX, y: viewY),
                        endPoint: NSPoint(x: viewX + viewW, y: viewY + viewH),
                        color: color, strokeWidth: 0)
                    ann.groupID = groupID
                    if redactTool == .rectangle { ann.rectFillStyle = .fill }
                    else if redactTool == .blur || redactTool == .pixelate {
                        ann.sourceImage = sourceImage
                        ann.sourceImageBounds = sourceImageBounds
                    }
                    annotations.append(ann)
                }
                let censorMode = CensorMode(rawValue: UserDefaults.standard.integer(forKey: "censorMode")) ?? .pixelate
                for ann in annotations { ann.censorMode = censorMode; ann.bakePixelate() }
                DispatchQueue.main.async { completion(annotations) }
            }
        }
    }

    // MARK: - Face redaction

    /// Detect faces in the selected region and create blur/pixelate/filled-rect annotations over each face.
    static func redactFaces(
        screenshot: NSImage,
        selectionRect: NSRect,
        captureDrawRect: NSRect,
        redactTool: AnnotationTool,
        color: NSColor,
        sourceImage: NSImage?,
        sourceImageBounds: NSRect,
        completion: @escaping ([Annotation]) -> Void
    ) {
        let cgImage = cropToCGImage(screenshot: screenshot, selectionRect: selectionRect, captureDrawRect: captureDrawRect)
        guard let cgImage = cgImage else { completion([]); return }

        let request = VNDetectFaceRectanglesRequest { request, _ in
            guard let observations = request.results as? [VNFaceObservation] else { completion([]); return }
            let groupID = UUID()
            let padding: CGFloat = 4
            var annotations: [Annotation] = []

            for observation in observations {
                let box = observation.boundingBox
                let viewX = selectionRect.origin.x + box.origin.x * selectionRect.width - padding
                let viewY = selectionRect.origin.y + box.origin.y * selectionRect.height - padding
                let viewW = box.width * selectionRect.width + padding * 2
                let viewH = box.height * selectionRect.height + padding * 2
                let ann = Annotation(tool: redactTool,
                    startPoint: NSPoint(x: viewX, y: viewY),
                    endPoint: NSPoint(x: viewX + viewW, y: viewY + viewH),
                    color: color, strokeWidth: 0)
                ann.groupID = groupID
                if redactTool == .rectangle { ann.rectFillStyle = .fill }
                else if redactTool == .blur || redactTool == .pixelate {
                    ann.sourceImage = sourceImage
                    ann.sourceImageBounds = sourceImageBounds
                }
                annotations.append(ann)
            }
            let censorMode = CensorMode(rawValue: UserDefaults.standard.integer(forKey: "censorMode")) ?? .pixelate
            for ann in annotations { ann.censorMode = censorMode; ann.bakePixelate() }
            DispatchQueue.main.async { completion(annotations) }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        }
    }

    /// Detect human bodies in the selected region and create blur/pixelate/filled-rect annotations over each person.
    static func redactPeople(
        screenshot: NSImage,
        selectionRect: NSRect,
        captureDrawRect: NSRect,
        redactTool: AnnotationTool,
        color: NSColor,
        sourceImage: NSImage?,
        sourceImageBounds: NSRect,
        completion: @escaping ([Annotation]) -> Void
    ) {
        let cgImage = cropToCGImage(screenshot: screenshot, selectionRect: selectionRect, captureDrawRect: captureDrawRect)
        guard let cgImage = cgImage else { completion([]); return }

        let request = VNDetectHumanRectanglesRequest { request, _ in
            guard let observations = request.results as? [VNHumanObservation] else { completion([]); return }
            let groupID = UUID()
            let padding: CGFloat = 4
            var annotations: [Annotation] = []

            for observation in observations {
                let box = observation.boundingBox
                let viewX = selectionRect.origin.x + box.origin.x * selectionRect.width - padding
                let viewY = selectionRect.origin.y + box.origin.y * selectionRect.height - padding
                let viewW = box.width * selectionRect.width + padding * 2
                let viewH = box.height * selectionRect.height + padding * 2
                let ann = Annotation(tool: redactTool,
                    startPoint: NSPoint(x: viewX, y: viewY),
                    endPoint: NSPoint(x: viewX + viewW, y: viewY + viewH),
                    color: color, strokeWidth: 0)
                ann.groupID = groupID
                if redactTool == .rectangle { ann.rectFillStyle = .fill }
                else if redactTool == .blur || redactTool == .pixelate {
                    ann.sourceImage = sourceImage
                    ann.sourceImageBounds = sourceImageBounds
                }
                annotations.append(ann)
            }
            let censorMode = CensorMode(rawValue: UserDefaults.standard.integer(forKey: "censorMode")) ?? .pixelate
            for ann in annotations { ann.censorMode = censorMode; ann.bakePixelate() }
            DispatchQueue.main.async { completion(annotations) }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        }
    }

    // MARK: - Helpers

    private static func cropToCGImage(screenshot: NSImage, selectionRect: NSRect, captureDrawRect: NSRect) -> CGImage? {
        let regionImage = NSImage(size: selectionRect.size, flipped: false) { _ in
            screenshot.draw(in: NSRect(x: -selectionRect.origin.x, y: -selectionRect.origin.y,
                                        width: captureDrawRect.width, height: captureDrawRect.height),
                            from: .zero, operation: .copy, fraction: 1.0)
            return true
        }
        guard let tiffData = regionImage.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData) else { return nil }
        return bitmap.cgImage
    }

    private static func buildPIIRedactions(
        observations: [OCRTextObservation],
        selectionRect: NSRect,
        redactTool: AnnotationTool,
        color: NSColor,
        sourceImage: NSImage?,
        sourceImageBounds: NSRect,
        detector: SensitiveTextDetector
    ) -> [Annotation] {
        var annotations: [Annotation] = []
        let groupID = UUID()
        let padding: CGFloat = 2

        func addRedaction(box: CGRect) {
            let viewX = selectionRect.origin.x + box.origin.x * selectionRect.width - padding
            let viewY = selectionRect.origin.y + box.origin.y * selectionRect.height - padding
            let viewW = box.width * selectionRect.width + padding * 2
            let viewH = box.height * selectionRect.height + padding * 2
            let ann = Annotation(tool: redactTool,
                startPoint: NSPoint(x: viewX, y: viewY),
                endPoint: NSPoint(x: viewX + viewW, y: viewY + viewH),
                color: color, strokeWidth: 0)
            ann.groupID = groupID
            if redactTool == .rectangle { ann.rectFillStyle = .fill }
            else if redactTool == .blur || redactTool == .pixelate {
                ann.sourceImage = sourceImage
                ann.sourceImageBounds = sourceImageBounds
            }
            annotations.append(ann)
        }

        let lines = observations.map { observation in
            let box = observation.boundingBox
            return SensitiveTextDetector.Line(text: observation.text,
                bounds: CGRect(x: box.minX * selectionRect.width, y: box.minY * selectionRect.height,
                               width: box.width * selectionRect.width, height: box.height * selectionRect.height))
        }
        for (index, range) in SensitiveTextDetector.covering(detector.matches(in: lines)) {
            let observation = observations[index]
            // If Vision can't return a substring box, cover the recognized line
            // rather than silently leaving detected sensitive text exposed.
            let box = observation.boundingBox(for: range) ?? observation.boundingBox
            addRedaction(box: box)
        }

        return annotations
    }
}
