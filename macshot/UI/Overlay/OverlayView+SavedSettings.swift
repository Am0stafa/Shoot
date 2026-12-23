import Cocoa

/// The tool settings macshot remembers: the colours, sizes and styles last
/// picked, as they are stored now.
extension OverlayView {

    static var savedColorOpacity: CGFloat { UserDefaults.standard.number("lastUsedColorOpacity", or: 1) }

    /// The picker's custom colour slots; nil for an empty one.
    static func savedCustomColors(count: Int = 7) -> [NSColor?] {
        let stored = UserDefaults.standard.array(forKey: "customColors") ?? []
        return (0..<count).map { slot in
            slot < stored.count ? (stored[slot] as? String).flatMap { NSColor(presetHex: $0) } : nil
        }
    }

    /// Reads them again. Every view reads its own copy when it is made, but
    /// overlays are made once and kept for the app's lifetime. They would go on
    /// with what was stored at launch, and hand it to the next editor window,
    /// which stored it again over the user's newer choice.
    func reloadSavedSettings() {
        let defaults = UserDefaults.standard

        let color = defaults.color("lastUsedColor") ?? .systemRed
        if !color.isEqual(currentColor) { currentColor = color }  // setting it stores it
        currentColorOpacity = Self.savedColorOpacity
        customColors = Self.savedCustomColors()

        currentStrokeWidth = defaults.number("currentStrokeWidth", or: 3)
        currentNumberSize = defaults.number("numberStrokeWidth", or: 3)
        currentMarkerSize = defaults.number("markerStrokeWidth", or: 3)
        currentStampSize = defaults.number("stampSize", or: 64)
        numberStartAt = defaults.object(forKey: "numberStartAt") as? Int ?? 1
        currentNumberFormat = defaults.style("numberFormat") ?? .decimal

        currentLineStyle = defaults.style("currentLineStyle") ?? .solid
        currentArrowStyle = defaults.style("currentArrowStyle") ?? .single
        arrowReversed = defaults.bool(forKey: "arrowReversed")
        currentRectFillStyle = defaults.style("currentRectFillStyle") ?? .stroke
        currentRectCornerRadius = defaults.number("currentRectCornerRadius", or: 0)
        pencilSmoothMode = defaults.object(forKey: "pencilSmoothMode") as? Int ?? 1
        pencilPressureEnabled = defaults.flag("pencilPressureEnabled", or: false)
        smartMarkerEnabled = defaults.flag("smartMarkerEnabled", or: false)
        currentMeasureInPoints = defaults.bool(forKey: "measureInPoints")
        currentMeasureClampToSelection = defaults.flag("measureClampToSelection", or: true)
        currentLoupeSize = defaults.number("loupeSize", or: 120)
        currentLoupeMagnification = defaults.number("loupeMagnification", or: 2)
        currentLoupeOutlineColor = defaults.color("loupeOutlineColor") ?? .systemRed
        currentLoupeOutlineEnabled = defaults.flag("loupeOutlineEnabled", or: false)
        textEditor.reloadSavedStyle()

        beautifyEnabled = defaults.bool(forKey: "beautifyEnabled")
        beautifyStyleIndex = defaults.integer(forKey: "beautifyStyleIndex")
        beautifyMode = defaults.style("beautifyMode") ?? .window
        beautifyPadding = defaults.number("beautifyPadding", or: 48)
        beautifyCornerRadius = defaults.number("beautifyCornerRadius", or: 10)
        beautifyShadowRadius = defaults.number("beautifyShadowRadius", or: 20)
        beautifyBackgroundEnabled = defaults.flag("beautifyBackgroundEnabled", or: true)
        let blur = defaults.number("beautifyBgBlur", or: 0)
        if blur != beautifyBackgroundBlur { beautifyBackgroundBlur = blur }  // setting it renders it

        effectsPreset = defaults.style("effectsPreset") ?? .none
        effectsBrightness = Float(defaults.number("effectsBrightness", or: 0))
        effectsContrast = Float(defaults.number("effectsContrast", or: 1))
        effectsSaturation = Float(defaults.number("effectsSaturation", or: 1))
        effectsSharpness = Float(defaults.number("effectsSharpness", or: 0))
    }
}

extension BeautifyConfig {
    /// What `OverlayView.beautifyConfig` would be for the next capture, without one.
    static var saved: BeautifyConfig {
        let defaults = UserDefaults.standard
        var config = BeautifyConfig(
            mode: defaults.style("beautifyMode") ?? .window,
            styleIndex: defaults.integer(forKey: "beautifyStyleIndex"),
            padding: defaults.number("beautifyPadding", or: 48).rounded(),
            cornerRadius: defaults.number("beautifyCornerRadius", or: 10),
            shadowRadius: defaults.number("beautifyShadowRadius", or: 20),
            bgRadius: 0,
            backgroundBlur: defaults.number("beautifyBgBlur", or: 0),
            backgroundEnabled: defaults.flag("beautifyBackgroundEnabled", or: true))
        if config.styleIndex == -1 {
            config.customBackgroundImage = defaults.data(forKey: "beautifyCustomBgImageData").flatMap(NSImage.init(data:))
            config.prepareBackgroundCache()
        }
        return config
    }
}

extension TextEditingController {
    /// The next label starts like the one styled last, as Studio's texts do.
    func rememberStyle() {
        let defaults = UserDefaults.standard
        if !formatsOnlyPart {  // a word made bold says nothing about the next label
            defaults.set(Double(fontSize), forKey: "textFontSize")
            defaults.set(fontFamily, forKey: "textFontFamily")
            defaults.set(bold, forKey: "textBold")
            defaults.set(italic, forKey: "textItalic")
            defaults.set(underline, forKey: "textUnderline")
            defaults.set(strikethrough, forKey: "textStrikethrough")
        }
        defaults.set(Self.alignmentNames[alignment], forKey: "textAlignment")
        defaults.set(bgEnabled, forKey: "textBgEnabled")
        defaults.setColor(bgColor, forKey: "textBgColor")
        defaults.set(outlineEnabled, forKey: "textOutlineEnabled")
        defaults.setColor(outlineColor, forKey: "textOutlineColor")
        defaults.set(glyphStrokeEnabled, forKey: "textGlyphStrokeEnabled")
        defaults.setColor(glyphStrokeColor, forKey: "textGlyphStrokeColor")
    }

    /// The numbers of centered and right differ between Apple silicon and Intel, and settings can be
    /// taken to another Mac.
    private static let alignmentNames: [NSTextAlignment: String] = [.left: "left", .center: "center", .right: "right"]

    func reloadSavedStyle() {
        let defaults = UserDefaults.standard
        fontSize = defaults.number("textFontSize", or: 20)
        fontFamily = defaults.string(forKey: "textFontFamily") ?? "System"
        bold = defaults.bool(forKey: "textBold")
        italic = defaults.bool(forKey: "textItalic")
        underline = defaults.bool(forKey: "textUnderline")
        strikethrough = defaults.bool(forKey: "textStrikethrough")
        let name = defaults.string(forKey: "textAlignment")
        alignment = Self.alignmentNames.first { $0.value == name }?.key ?? .left
        bgEnabled = defaults.bool(forKey: "textBgEnabled")
        bgColor = defaults.color("textBgColor") ?? NSColor.black.withAlphaComponent(0.5)
        outlineEnabled = defaults.bool(forKey: "textOutlineEnabled")
        outlineColor = defaults.color("textOutlineColor") ?? .white
        glyphStrokeEnabled = defaults.bool(forKey: "textGlyphStrokeEnabled")
        glyphStrokeColor = defaults.color("textGlyphStrokeColor") ?? .white
    }
}

private extension UserDefaults {
    func number(_ key: String, or fallback: CGFloat) -> CGFloat {
        (object(forKey: key) as? Double).map { CGFloat($0) } ?? fallback
    }

    func flag(_ key: String, or fallback: Bool) -> Bool {
        object(forKey: key) as? Bool ?? fallback
    }

    func style<Style: RawRepresentable>(_ key: String) -> Style? where Style.RawValue == Int {
        Style(rawValue: integer(forKey: key))
    }

    func color(_ key: String) -> NSColor? {
        data(forKey: key).flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: $0) }
    }

    func setColor(_ color: NSColor, forKey key: String) {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: false) else { return }
        set(data, forKey: key)
    }
}
