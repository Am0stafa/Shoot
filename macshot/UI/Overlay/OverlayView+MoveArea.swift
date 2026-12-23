import Cocoa

/// The Move Area tool on the canvas: when pixels are cut, and what still covers
/// them once they move, are copied or are deleted.
extension OverlayView {

    // MARK: - Reading the picture

    /// The screenshot with the moved areas where they are now: whatever reads text
    /// from the canvas reads this.
    var pictureToRead: NSImage? {
        screenshotImage.flatMap { annotations.movedAreas(on: $0, in: captureDrawRect) }
    }

    /// Equal as long as `pictureToRead` is the same for the same screenshot.
    var movedPixels: [CensorFill.Moved] { annotations.movedPixels(near: .infinite) }

    // MARK: - Picking

    /// The topmost annotation a click at `point` picks. Moved pixels are part of the
    /// picture and lie under everything else: they can be drawn on, and only a tool
    /// that moves things picks them.
    func annotationToPick(at point: NSPoint) -> Annotation? {
        func isHit(_ annotation: Annotation) -> Bool { annotation.isMovable && annotation.hitTest(point: point) }
        if let shape = annotations.last(where: { $0.tool != .moveArea && isHit($0) }) { return shape }
        guard currentTool == .select || currentTool == .moveArea else { return nil }
        return annotations.last(where: { $0.tool == .moveArea && isHit($0) })
    }

    /// Whether a marquee takes `annotation`. A moved area can be as large as the
    /// picture, so it has to be inside.
    func lasso(_ rect: NSRect, takes annotation: Annotation) -> Bool {
        let box = annotation.boxOnCanvas
        return annotation.isMovable && (annotation.tool == .moveArea ? rect.contains(box) : box.intersects(rect))
    }

    // MARK: - Framing

    func selectFramedArea(_ area: Annotation) {
        annotations.append(area)
        selectAnnotations([area])
    }

    /// Frames are only there while they are selected.
    func dropFrames(except selection: [Annotation]) {
        guard annotations.contains(where: { area in area.isUncutArea && !selection.contains { $0 === area } }) else { return }
        annotations.removeAll { area in area.isUncutArea && !selection.contains { $0 === area } }
    }

    // MARK: - Moving

    /// Called before `moving` moves. A framed area is cut out of the picture as it
    /// looks now. One that was moved before takes along what has been covering it since.
    func liftAreas(in moving: [Annotation]) {
        let areas = moving.filter { $0.tool == .moveArea }
        guard !areas.isEmpty else { return }
        sealCensors()
        for area in areas {
            // What moves along keeps covering the same pixels.
            lift(area, under: annotations.filter { other in other.tool == .moveArea || !moving.contains { $0 === other } })
        }
        sealCensors()
    }

    private func lift(_ area: Annotation, under others: [Annotation]) {
        if area.isMovedArea {
            area.keepCovered(by: covers(over: area, among: others))
        } else if exportsSnappedWindow, let window = snappedWindowImage {
            // Outputs show the window's own capture, without what lay in front of it.
            area.cut(from: window, in: snappedWindowImageRect, limit: captureDrawRect.intersection(pixelSnappedSelectionRect),
                     under: others.filter { $0 !== area })
        } else {
            let limit = isEditorMode ? captureDrawRect : captureDrawRect.intersection(pixelSnappedSelectionRect)
            area.cut(from: effectSource, in: captureDrawRect, limit: limit, under: others.filter { $0 !== area })
        }
    }

    /// Everything among `others` that hides something drawn before it: redactions, and
    /// the holes of areas that were moved after this one.
    private func covers(over area: Annotation, among others: [Annotation]) -> [Annotation] {
        let place = annotations.firstIndex { $0 === area } ?? annotations.count
        let later = annotations[min(place + 1, annotations.count)...]
        return later.filter { $0.hole != nil && $0 !== area } + others.filter { $0.isRedaction && $0.tool != .moveArea }
    }

    /// One undo step for annotations that have moved, each with how it was before. A framed
    /// area is an object from its first move on, so undoing that takes it away.
    func recordMove(of moved: [(Annotation, Annotation)]) {
        let objects = moved.filter { !$0.1.isUncutArea }
        if objects.count > 1 {
            undoStack.append(.annotationsChange(annotationSnapshots: objects))
        } else if let (annotation, snapshot) = objects.first {
            undoStack.append(.propertyChange(annotation: annotation, snapshot: snapshot))
        }
        undoStack.append(contentsOf: moved.filter { $0.1.isUncutArea && $0.0.isMovedArea }.map { .added($0.0) })
    }

    /// A drag of moved pixels goes from one whole pixel to the next: they stay sharp,
    /// and a censor that moves along covers the same ones as before.
    func areaDragStep(_ delta: NSPoint, for moving: [Annotation]) -> NSPoint {
        guard let pixel = moving.lazy.compactMap(\.movedPixelSize).first else { return delta }
        return NSPoint(x: (delta.x / pixel.width).rounded() * pixel.width,
                       y: (delta.y / pixel.height).rounded() * pixel.height)
    }

    /// A copy that leaves no hole, for the clipboard and Duplicate. It is a part of the
    /// picture as it looks now, like the pixels of an area that moves.
    func detachedCopy(of annotation: Annotation) -> Annotation {
        let copy = annotation.clone()
        guard copy.tool == .moveArea else { return copy }
        sealCensors()
        if copy.isMovedArea {
            copy.keepCovered(by: covers(over: annotation, among: annotations))
        } else {
            lift(copy, under: annotations)
        }
        copy.moveSourceRect = nil
        copy.isCutFromRedaction = false
        copy.bakedBlurNSImage = nil
        copy.coverSurroundings = CensorFill.Surroundings()
        return copy
    }

    // MARK: - Deleting

    /// Takes `deleted` off the canvas. Their pixels return to where they were cut from,
    /// unless something has been hiding them: then an Erase censor stays in their place.
    func deleteAnnotations(_ deleted: [Annotation]) {
        commitOptionChange()
        for annotation in deleted {
            guard let index = annotations.firstIndex(where: { $0 === annotation }) else { continue }
            if annotation.isUncutArea {
                annotations.remove(at: index)
                continue
            }
            let staying = annotations.filter { other in !deleted.contains { $0 === other } }
            let isHidden = annotation.isCutFromRedaction || covers(over: annotation, among: staying)
                .contains { $0.isRedaction && $0.hiddenArea.intersects(annotation.movedPixelsRect) }
            if isHidden, let cover = annotation.holeCover {
                annotations[index] = cover
                undoStack.append(.replaced(annotation, by: cover))
            } else {
                annotations.remove(at: index)
                undoStack.append(.deleted(annotation, index))
            }
            redoStack.removeAll()
        }
        cachedCompositedImage = nil
        needsDisplay = true
    }

    /// Puts `annotation` where `other` is.
    func exchange(_ other: Annotation, for annotation: Annotation) {
        guard let index = annotations.firstIndex(where: { $0 === other }) else { return }
        annotations[index] = annotation
        clearHoverIfNeeded([other])
        cachedCompositedImage = nil
    }
}
