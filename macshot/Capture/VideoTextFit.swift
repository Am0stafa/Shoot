import AppKit

/// Finds the size at which a text fits into a narrow box
/// (`VideoTextRasterizer.Spec.wraps`).
extension VideoTextRasterizer {
    /// The largest font size up to `size` at which all of the text shows, with
    /// no line broken inside a word.
    static func fittedSize(_ spec: Spec, upTo size: CGFloat) -> CGFloat {
        let words = unbreakableParts(of: spec.text)
        func fits(_ size: CGFloat) -> Bool {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font(family: spec.fontFamily, size: size, bold: spec.bold, italic: spec.italic), .paragraphStyle: paragraph,
            ]
            // The margins `render` leaves.
            let pad = size * 0.18
            let width = CGFloat(spec.pixelWidth) - 2 * pad, height = CGFloat(spec.pixelHeight) - pad
            guard width > 0, height > 0,
                  words.allSatisfy({ ($0 as NSString).size(withAttributes: attributes).width <= width }) else { return false }
            let needed = (spec.text as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
            return needed.height <= height
        }
        let smallest: CGFloat = 8
        guard size > smallest, !fits(size) else { return size }
        var low = smallest, high = size
        for _ in 0..<10 {
            let middle = (low + high) / 2
            if fits(middle) { low = middle } else { high = middle }
        }
        return low
    }

    /// What stands between two places where a line may break, in any language.
    private static func unbreakableParts(of text: String) -> [String] {
        let string = text as NSString
        guard let tokenizer = CFStringTokenizerCreate(nil, string, CFRange(location: 0, length: string.length),
                                                      kCFStringTokenizerUnitLineBreak, nil) else { return [] }
        var parts: [String] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let part = string.substring(with: NSRange(location: range.location, length: range.length))
            parts.append(part.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return parts
    }
}
