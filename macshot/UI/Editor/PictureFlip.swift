import Cocoa

// Flipping the picture in the editor: everything drawn on it goes along, as if the flattened
// picture was flipped. Only typed words, numbers and emoji stay readable.

extension CGAffineTransform {
    /// Swaps the left and the right side of `canvas`, or its top and bottom.
    static func mirror(horizontally: Bool, in canvas: NSRect) -> CGAffineTransform {
        horizontally ? CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: canvas.minX + canvas.maxX, ty: 0)
            : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.minY + canvas.maxY)
    }
}

extension NSImage {
    func mirrored(horizontally: Bool) -> NSImage? {
        withPixelsMoved { .mirror(horizontally: horizontally, in: NSRect(origin: .zero, size: $0)) }
    }
}

extension Array where Element == Annotation {
    /// Flips everything on a picture that fills `canvas`. What a censor shows, or a hole that
    /// moved pixels left, has to be made again from the flipped picture.
    func mirror(horizontally: Bool, in canvas: NSRect) {
        // A shape that was drawn over a part of some words must stay on that part. They can't
        // stay readable then. Censors and holes are under all words.
        let covered = enumerated().map { index, words in
            words.tool == .text && self[(index + 1)...].contains {
                $0.isRedaction && $0.tool != .pixelate && $0.tool != .moveArea && $0.hiddenArea.intersects(words.hiddenArea)
            }
        }
        for (annotation, isCovered) in zip(self, covered) {
            annotation.mirror(horizontally: horizontally, in: canvas, isCovered: isCovered)
        }
    }
}

private extension Annotation {
    func mirror(horizontally: Bool, in canvas: NSRect, isCovered: Bool) {
        let mirror = CGAffineTransform.mirror(horizontally: horizontally, in: canvas)
        outlineGlowImage = nil
        rotation = -rotation
        numberRotation = -numberRotation
        if tool == .text || isEmoji {
            moveCenter(by: mirror)
            guard isCovered else { return }
            // A picture of the words from now on: typed again, they would be readable.
            textImage = textImage?.mirrored(horizontally: horizontally)
            (text, attributedText) = (nil, nil)
            return
        }
        movePlaces(by: mirror)
        // Its label is always on the left of its direction. In a mirror that is the other side.
        if tool == .measure { (startPoint, endPoint) = (endPoint, startPoint) }
        // Better gone than left as it was: a cover may lie on a part of it.
        stampImage = stampImage.map { $0.mirrored(horizontally: horizontally) ?? NSImage(size: $0.size) }
    }

    /// As long as it wasn't saved. Then it is a picture like any other.
    var isEmoji: Bool { tool == .stamp && !isCaptureStamp && StampEmojis.isEmoji(stampImage) }
}

extension OverlayView {
    func flipImageHorizontally() { flipImage(horizontally: true) }

    func flipImageVertically() { flipImage(horizontally: false) }

    private func flipImage(horizontally: Bool) {
        // A label still being typed (or lifted out for re-editing) has to be
        // on the canvas to move with it and be part of the undo snapshot.
        commitTextFieldIfNeeded()
        commitOptionChange()
        // Before anything is saved for undo: a flip that fails must not leave
        // a step that changes nothing and clears redo.
        guard let original = screenshotImage, let flipped = original.mirrored(horizontally: horizontally) else { return }
        undoStack.append(.imageTransform(previousImage: original.copy() as! NSImage, previousSnappedWindowImage: nil,
                                         annotationSnapshots: annotations.map { ($0, $0.clone()) }))
        redoStack.removeAll()

        screenshotImage = flipped
        annotations.mirror(horizontally: horizontally, in: selectionRect)
        rebindEffectSourcesToCanvas()
        remakeCovers()

        cachedCompositedImage = nil
        needsDisplay = true
    }
}
