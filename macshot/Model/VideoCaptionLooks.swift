import Foundation

// The choices a caption style is made of, beyond its size and place.

nonisolated enum VideoCaptionWeight: String, Codable, CaseIterable, Sendable {
    case regular, medium, semibold, bold, heavy

    /// On Core Text's scale, where 0 is regular and 1 the blackest.
    var trait: Double {
        switch self {
        case .regular: return 0
        case .medium: return 0.23
        case .semibold: return 0.3
        case .bold: return 0.4
        case .heavy: return 0.56
        }
    }
}

nonisolated enum VideoCaptionCase: String, Codable, CaseIterable, Sendable {
    case asTyped, upper, lower

    /// `text` in this case, and where its words are then: "ß" becomes "SS", so
    /// everything after it moves.
    func apply(to text: String, words: [NSRange]) -> (text: String, words: [NSRange]) {
        guard self != .asTyped else { return (text, words) }
        let string = text as NSString
        var result = "", places: [NSRange] = []
        var reached = 0
        func add(upTo end: Int) {
            let part = string.substring(with: NSRange(location: reached, length: max(0, end - reached)))
            result += self == .upper ? part.uppercased() : part.lowercased()
            reached = max(reached, end)
        }
        for word in words {
            add(upTo: min(word.location, string.length))
            let start = result.utf16.count
            add(upTo: min(NSMaxRange(word), string.length))
            places.append(NSRange(location: start, length: result.utf16.count - start))
        }
        add(upTo: string.length)
        return (result, places)
    }
}

/// What marks the word that is being said.
nonisolated enum VideoCaptionHighlight: String, Codable, CaseIterable, Sendable {
    case none
    /// The word takes another color.
    case color
    /// A filled shape lies under it.
    case pill
}

extension VideoCaptionStyle {
    /// The sentinel for macOS's own font, as in text segments.
    nonisolated static let systemFont = "System"

    /// Whether only the settings are in use that captions have always had.
    nonisolated var isPlain: Bool {
        var plain = VideoCaptionStyle()
        (plain.show, plain.fontSize, plain.position, plain.background, plain.maxWords) = (show, fontSize, position, background, maxWords)
        // The colors of something that is off don't show.
        if !background { plain.boxColor = boxColor }
        if outline == 0 { plain.outlineColor = outlineColor }
        if highlight == .none { plain.highlightColor = highlightColor }
        return self == plain
    }
}

/// Ready-made caption styles.
nonisolated enum VideoCaptionPreset: String, CaseIterable, Sendable {
    case clean, boldSocial, karaoke, minimal

    var style: VideoCaptionStyle {
        var style = VideoCaptionStyle()
        switch self {
        case .clean:
            break
        case .boldSocial:
            style.fontSize = 76
            style.weight = .heavy
            style.letterCase = .upper
            style.background = false
            style.outline = 0.07
            style.highlight = .color
            style.maxLines = 2
            // Above the names and buttons apps lay over an upright video.
            style.offset = -0.12
        case .karaoke:
            style.fontSize = 54
            style.weight = .bold
            style.boxColor = VideoRGBA(0.06, 0.06, 0.09, 0.78)
            style.highlight = .pill
            style.highlightColor = VideoRGBA(0.36, 0.33, 0.96)
            style.maxLines = 2
        case .minimal:
            style.fontSize = 34
            style.weight = .medium
            style.background = false
        }
        return style
    }

    /// The style, for a video whose captions show or not as they did. Captions
    /// that were put somewhere by hand stay there.
    func applied(to current: VideoCaptionStyle) -> VideoCaptionStyle {
        var style = style
        style.show = current.show
        style.maxWords = current.maxWords
        if !Self.allCases.contains(where: { $0.style.position == current.position && $0.style.offset == current.offset }) {
            (style.position, style.offset) = (current.position, current.offset)
        }
        return style
    }

    /// The ready-made style that `style` still is, if any.
    static func of(_ style: VideoCaptionStyle) -> VideoCaptionPreset? {
        allCases.first { $0.applied(to: style) == style }
    }
}
