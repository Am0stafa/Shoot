import CoreGraphics
import Foundation

/// How the speaker notes look and move. Whatever is stored comes back within
/// what the window can show.
nonisolated struct SpeakerNotesSettings: Equatable, Sendable {
    static let fontSizeKey = "speakerNotesFontSize"
    static let speedKey = "speakerNotesScrollSpeed"
    static let opacityKey = "speakerNotesOpacity"

    static let fontSizes: [Double] = [12, 14, 16, 18, 20, 24, 28, 32, 36, 42, 48, 56, 64, 72]
    /// In lines per minute, so that a text takes the same time at any size.
    static let speeds: ClosedRange<Double> = 5...60
    /// Of the background only: the text has to stay readable.
    static let opacities: ClosedRange<Double> = 0.5...1

    var fontSize: Double = 24
    var speed: Double = 20
    var opacity: Double = 0.9

    static func stored(in defaults: UserDefaults = .standard) -> SpeakerNotesSettings {
        func value(_ key: String, in range: ClosedRange<Double>, or standard: Double) -> Double {
            guard let value = defaults.object(forKey: key) as? Double, value.isFinite else { return standard }
            return min(max(value, range.lowerBound), range.upperBound)
        }
        let standard = SpeakerNotesSettings()
        return SpeakerNotesSettings(
            fontSize: value(fontSizeKey, in: fontSizes[0]...fontSizes[fontSizes.count - 1], or: standard.fontSize),
            speed: value(speedKey, in: speeds, or: standard.speed),
            opacity: value(opacityKey, in: opacities, or: standard.opacity))
    }

    /// The next size up or down, or nil at the end of the list.
    var largerFontSize: Double? { Self.fontSizes.first { $0 > fontSize } }
    var smallerFontSize: Double? { Self.fontSizes.last { $0 < fontSize } }
}

/// The text of the speaker notes and where their window was. Both stay on
/// this Mac: neither is part of exported settings.
nonisolated enum SpeakerNotesStore {
    static let textKey = "speakerNotesText"
    static let frameKey = "speakerNotesFrame"
    /// In UTF-16 units, about two hours of speech. Much more text would hold
    /// macshot up each time it is laid out.
    static let longestText = 100_000

    static func text(in defaults: UserDefaults = .standard) -> String {
        let text = defaults.string(forKey: textKey) ?? ""
        guard text.utf16.count > longestText else { return text }
        return String(decoding: Array(text.utf16.prefix(longestText)), as: UTF16.self)
    }

    static func store(text: String, in defaults: UserDefaults = .standard) {
        if text.isEmpty { defaults.removeObject(forKey: textKey) } else { defaults.set(text, forKey: textKey) }
    }

    static func frame(in defaults: UserDefaults = .standard) -> CGRect? {
        guard let text = defaults.string(forKey: frameKey) else { return nil }
        let frame = NSRectFromString(text)
        let values = [frame.minX, frame.minY, frame.width, frame.height]
        return values.allSatisfy(\.isFinite) && frame.width > 0 && frame.height > 0 ? frame : nil
    }

    static func store(frame: CGRect, in defaults: UserDefaults = .standard) {
        defaults.set(NSStringFromRect(frame), forKey: frameKey)
    }
}

/// Where the speaker notes open.
nonisolated enum SpeakerNotesPlacement {
    static let usualSize = CGSize(width: 480, height: 240)
    static let smallestSize = CGSize(width: 400, height: 120)
    static let titleHeight: CGFloat = 30

    /// Where they were last, if their title is still within reach there: the
    /// display can be gone. Else they keep their size and open in the middle
    /// of the top edge, where the presenter's eyes stay close to the camera.
    /// - Parameters:
    ///   - displays: All of every display. The title may be over a menu bar.
    ///   - current: What the menu bar and the Dock leave free on the display
    ///     in use.
    static func frame(last: CGRect?, displays: [CGRect], current: CGRect) -> CGRect {
        if let last, displays.contains(where: { isWithinReach(titleOf: last, on: $0) }) { return last }
        let size = last?.size ?? usualSize
        let width = min(max(size.width, smallestSize.width), current.width)
        let height = min(max(size.height, smallestSize.height), current.height)
        return CGRect(x: (current.midX - width / 2).rounded(), y: current.maxY - height, width: width, height: height)
    }

    /// The frame after its lower right corner was dragged. The title stays where
    /// it is, and there is always enough of the window to use it.
    static func frame(_ frame: CGRect, withCornerMovedBy offset: CGVector) -> CGRect {
        let width = max(frame.width + offset.dx, smallestSize.width)
        let height = max(frame.height - offset.dy, smallestSize.height)
        return CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
    }

    /// Enough of the title to take hold of.
    private static func isWithinReach(titleOf frame: CGRect, on display: CGRect) -> Bool {
        let title = CGRect(x: frame.minX, y: frame.maxY - titleHeight, width: frame.width, height: titleHeight)
        let visible = title.intersection(display)
        return !visible.isNull && visible.width >= 100 && visible.height >= titleHeight / 2
    }
}
