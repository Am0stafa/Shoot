import Cocoa

// A label on a picture that was resized. It stays laid out in the size it was written in and is
// drawn larger or smaller as a whole, so it looks the same. In the text box its letters have the
// size they have now, and those are relatively wider the smaller they are: for the same lines the
// box needs a slightly different width.

extension Annotation {

    /// How far a label's text is from the edge of its box, in the size it was written in.
    private static let textInset: CGFloat = 4

    /// Lays the label's text out in the box it has now.
    func layOutLabel() {
        guard let text = attributedText else { return }
        let size = NSSize(width: textDrawRect.width / drawScale, height: textDrawRect.height / drawScale)
        textImage = OutlineTextRenderer.renderImage(isDrawnResized ? Self.scaled(text, by: 1 / drawScale) : text,
                                                    size: size, inset: Self.textInset)
    }

    /// How wide the text box is in which the label has the lines it has on the picture.
    var textBoxWidth: CGFloat {
        guard isDrawnResized, let text = attributedText else { return textDrawRect.width }
        let original = Self.scaled(text, by: 1 / drawScale)
        let column = textDrawRect.width / drawScale - 2 * Self.textInset
        return text.columnWidth(forLinesOf: original, in: column) + 2 * Self.textInset * drawScale
    }

    /// The label was typed in: back to the size it was written in, with the lines of the text box.
    /// `before` is the label as it was opened. Its box is kept where that is only a matter of rounding.
    func layOutTypedText(openedAs before: Annotation) {
        guard isDrawnResized, let text = attributedText else { return }
        let inset = Self.textInset
        let original = Self.scaled(text, by: 1 / drawScale)
        let column = original.columnWidth(forLinesOf: text, in: textDrawRect.width - 2 * inset * drawScale)
        let height = original.boundingRect(with: NSSize(width: column, height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        var size = NSSize(width: max(20, column + 2 * inset),
                          height: max(28, fontSize / drawScale + 12, height.rounded(.up) + 2 * inset))
        let old = NSSize(width: before.textDrawRect.width / drawScale, height: before.textDrawRect.height / drawScale)
        if abs(size.width - old.width) < 2, abs(size.height - old.height) < 2 { size = old }
        guard SavedCaptureValidation.canRenderText(size: size) else { return }
        setLabelSize(size)
        layOutLabel()
    }

    /// `reRenderTextImage` in the size it was written in.
    func reRenderResizedText() -> Bool {
        let original = inOriginalSize()
        // The box fits the text exactly. It must not be narrower for a rounding error.
        original.textDrawRect.size.width += 0.01
        guard original.reRenderTextImage() else { return false }
        attributedText = original.attributedText.map { Self.scaled($0, by: drawScale) }
        textImage = original.textImage
        setLabelSize(NSSize(width: textDrawRect.width / drawScale, height: original.textDrawRect.height))
        outlineGlowImage = nil
        return true
    }

    /// `size` is that of the original. The label's top left corner stays where it is.
    private func setLabelSize(_ size: NSSize) {
        let height = size.height * drawScale
        textDrawRect = NSRect(x: textDrawRect.minX, y: textDrawRect.maxY - height, width: size.width * drawScale, height: height)
        startPoint = textDrawRect.origin
        endPoint = NSPoint(x: textDrawRect.maxX, y: textDrawRect.maxY)
    }

    static func scaled(_ text: NSAttributedString, by factor: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            if let font = attributes[.font] as? NSFont,
               let resized = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * factor) {
                result.addAttribute(.font, value: resized, range: range)
            }
            if let width = attributes[.macshotOutlineWidth] as? CGFloat {
                result.addAttribute(.macshotOutlineWidth, value: width * factor, range: range)
            }
        }
        return result
    }
}

private extension NSAttributedString {

    /// The narrowest column in which this breaks where `other`, the same text in another size,
    /// breaks in a column of `width`.
    func columnWidth(forLinesOf other: NSAttributedString, in width: CGFloat) -> CGFloat {
        let text = string as NSString
        var longest: CGFloat = 0
        for var line in other.lines(in: width) {
            // The space or line break it ends with takes no room.
            while line.length > 0, let last = Unicode.Scalar(text.character(at: line.upperBound - 1)),
                  CharacterSet.whitespacesAndNewlines.contains(last) { line.length -= 1 }
            longest = max(longest, attributedSubstring(from: line).size().width)
        }
        return longest.rounded(.up) + 1
    }

    private func lines(in width: CGFloat) -> [NSRange] {
        let storage = NSTextStorage(attributedString: self), layout = NSLayoutManager()
        let column = NSTextContainer(size: NSSize(width: max(1, width), height: .greatestFiniteMagnitude))
        column.lineFragmentPadding = 0
        layout.addTextContainer(column)
        storage.addLayoutManager(layout)
        var lines: [NSRange] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: column)) { _, _, _, glyphs, _ in
            lines.append(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        }
        return lines
    }
}
