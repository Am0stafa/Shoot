import Cocoa

/// Pixelate and Blur hide small text well, but large letters can still be made out under them, also
/// by a machine. Whatever reads text from a finished picture leaves out what is there.
extension Annotation {

    /// Where this hides something that can still be made out. Nil when it hides nothing, or all of it.
    var faintCover: NSRect? {
        switch tool {
        case .pixelate, .blur: return hidesCompletely ? nil : hiddenArea
        // The covers that were on these pixels when they were cut are a part of them now.
        case .moveArea: return isMovedArea && isCutFromRedaction ? movedPixelsRect : nil
        // A fill that is less see-through than this counts as a redaction, and is opaque. Whoever paints
        // over something with more than half of the color means to hide it as well.
        case .filledRectangle: return !isRedaction && color.alphaComponent > 0.5 ? hiddenArea : nil
        case .rectangle, .ellipse:
            return !isRedaction && rectFillStyle == .fill && color.alphaComponent > 0.5 ? hiddenArea : nil
        default: return nil
        }
    }
}

extension VideoProject {
    /// Whether a picture of this can show something that is covered so, whatever is in sight when.
    var hasFaintCovers: Bool {
        censors.contains { $0.style != .solid } || annotations.contains { !$0.annotations.faintCovers.isEmpty }
    }
}

extension Array where Element == Annotation {
    /// Those places among these, and the lenses that magnify one of them.
    var faintCovers: [NSRect] {
        let covers = compactMap(\.faintCover)
        let lenses = filter { loupe in
            guard let spot = loupe.loupeSampleRect else { return false }
            return covers.contains { $0.intersects(spot) }
        }
        return covers + lenses.map(\.loupeLensSquareRect)
    }
}
