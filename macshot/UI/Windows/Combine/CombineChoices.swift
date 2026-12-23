import Cocoa

/// What was chosen for a combined picture. The next one begins with the same.
struct CombineChoices: Equatable {

    /// What is between the captures and around them.
    enum Background: Int, CaseIterable {
        case none = 0
        case color = 1
        /// The background, corners, shadow and padding of Beautify, as they are set there.
        case beautify = 2
    }

    static let spacings: ClosedRange<CGFloat> = 0...100

    var arrangement = CombinedPicture.Arrangement.sideBySide
    /// In points.
    var spacing: CGFloat = 16
    var matchesSizes = false
    var background = Background.color
    var color = NSColor.white

    static var saved: CombineChoices {
        let defaults = UserDefaults.standard
        var choices = CombineChoices()
        choices.arrangement = CombinedPicture.Arrangement(rawValue: defaults.integer(forKey: "combineArrangement")) ?? choices.arrangement
        if let spacing = defaults.object(forKey: "combineSpacing") as? Double, spacing.isFinite {
            choices.spacing = min(spacings.upperBound, max(spacings.lowerBound, CGFloat(spacing)))
        }
        choices.matchesSizes = defaults.bool(forKey: "combineMatchesSizes")
        choices.background = (defaults.object(forKey: "combineBackground") as? Int).flatMap(Background.init) ?? choices.background
        choices.color = defaults.string(forKey: "combineColor").flatMap { NSColor(presetHex: $0) } ?? choices.color
        return choices
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(arrangement.rawValue, forKey: "combineArrangement")
        defaults.set(Double(spacing), forKey: "combineSpacing")
        defaults.set(matchesSizes, forKey: "combineMatchesSizes")
        defaults.set(background.rawValue, forKey: "combineBackground")
        defaults.set(PresetColorPalette.hex(color), forKey: "combineColor")
    }

    /// A color also goes around the captures, like a frame. Beautify adds its own padding.
    var picture: CombinedPicture {
        CombinedPicture(arrangement: arrangement, spacing: spacing, margin: background == .color ? spacing : 0,
                        matchesSizes: matchesSizes)
    }
}
