import AppKit

/// How the captions look, in the Captions panel: ready-made styles, and each
/// part of them by hand.
extension VideoInspectorView {

    func addCaptionStyle() {
        add(InspectorSectionHeader(L("Style")))
        add(toggle(L("Show captions"), get: { [unowned self] in self.look.captions.show }) { p, on in p.look.captions.show = on })
        add(captionPresetTiles())
        add(InspectorCard(captionTextRows()))
        add(InspectorCard([
            toggle(L("Background"), get: { [unowned self] in self.look.captions.background }) { p, on in p.look.captions.background = on },
            shown(colorRow(L("Background color"), get: { [unowned self] in self.look.captions.boxColor }) { p, color in
                p.look.captions.boxColor = color
            }) { $0.background },
        ]))
        let highlights = VideoCaptionHighlight.allCases
        add(InspectorCard([
            segments(L("Spoken word"), [L("None"), L("Color"), L("Pill")],
                     get: { [unowned self] in highlights.firstIndex(of: self.look.captions.highlight) ?? 0 }) { p, i in
                p.look.captions.highlight = highlights[i]
            },
            shown(colorRow(L("Highlight color"), get: { [unowned self] in self.look.captions.highlightColor }) { p, color in
                p.look.captions.highlightColor = color
            }) { $0.highlight != .none },
        ]))
        add(InspectorSectionHeader(L("Position")))
        add(positionGrid(get: { [unowned self] in self.look.captions.position }) { p, pos in p.look.captions.position = pos })
        add(InspectorCard([
            slider(L("Move up or down"), -0.5...0.5, get: { [unowned self] in -self.look.captions.offset },
                   format: { $0.magnitude < 0.005 ? "0%" : String(format: "%+d%%", Int(($0 * 100).rounded())) }) { p, v in
                // Up is to the right. Easy to hit: exactly where the grid puts it.
                p.look.captions.offset = v.magnitude < 0.015 ? 0 : -v
            },
            captionLinesRow(),
        ]))
    }

    /// A row that is only there while the style makes use of it.
    private func shown(_ row: NSView, while isUsed: @escaping (VideoCaptionStyle) -> Bool) -> NSView {
        let refresh = { [weak self, weak row] in
            guard let self, let row else { return }
            row.isHidden = !isUsed(self.look.captions)
        }
        refresh()
        refreshers.append(refresh)
        return row
    }

    // MARK: Text

    private func captionTextRows() -> [NSView] {
        let weights = VideoCaptionWeight.allCases, cases = VideoCaptionCase.allCases
        let letterCase = segments(L("Letter case"), ["Aa", "AA", "aa"],
                                  get: { [unowned self] in cases.firstIndex(of: self.look.captions.letterCase) ?? 0 }) { p, i in
            p.look.captions.letterCase = cases[i]
        }
        for (index, name) in [L("As typed"), L("Uppercase"), L("Lowercase")].enumerated() { letterCase.control.setToolTip(name, forSegment: index) }
        return [
            captionFontRow(),
            popup(L("Weight"), [L("Regular"), L("Medium"), L("Semibold"), L("Bold"), L("Heavy")],
                  get: { [unowned self] in weights.firstIndex(of: self.look.captions.weight) ?? 0 }) { p, i in p.look.captions.weight = weights[i] },
            slider(L("Size"), 16...120, get: { [unowned self] in self.look.captions.fontSize },
                   format: { "\(Int($0.rounded())) pt" }) { p, v in p.look.captions.fontSize = v },
            colorRow(L("Color"), get: { [unowned self] in self.look.captions.color }) { p, color in p.look.captions.color = color },
            slider(L("Outline"), 0...0.2, get: { [unowned self] in self.look.captions.outline },
                   format: { $0 == 0 ? L("None") : "\(Int(($0 * 100).rounded()))%" }) { p, v in p.look.captions.outline = v < 0.005 ? 0 : v },
            shown(colorRow(L("Outline color"), get: { [unowned self] in self.look.captions.outlineColor }) { p, color in
                p.look.captions.outlineColor = color
            }) { $0.outline > 0 },
            letterCase,
        ]
    }

    /// Every font on this Mac, and the style's own when it came from another one.
    private func captionFontRow() -> NSView {
        let system = VideoCaptionStyle.systemFont, current = look.captions.fontFamily
        var families = [system] + NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
        let isMissing = !families.contains(current)
        if isMissing { families.insert(current, at: 1) }
        let titles = families.map { $0 == system ? L("System") : isMissing && $0 == current ? String(format: L("%@ (not installed)"), $0) : $0 }
        return popup(L("Font"), titles, get: { [unowned self] in families.firstIndex(of: self.look.captions.fontFamily) ?? 0 }) { p, i in
            p.look.captions.fontFamily = families[i]
        }
    }

    private func captionLinesRow() -> NSView {
        let counts = [0, 1, 2, 3]
        // A style from elsewhere can ask for more: then none of these is on.
        return segments(L("Lines at a time"), [L("All"), "1", "2", "3"],
                        get: { [unowned self] in counts.firstIndex(of: self.look.captions.maxLines) ?? -1 }) { p, i in
            p.look.captions.maxLines = counts[i]
        }
    }

    // MARK: Ready-made styles

    private func captionPresetTiles() -> NSView {
        let tiles = VideoCaptionPreset.allCases.map { preset -> CaptionStyleTile in
            let target = ClosureTarget { [weak self] in
                self?.document.edit([.render]) { $0.look.captions = preset.applied(to: $0.look.captions) }
                self?.document.rememberLook()
            }
            let tile = CaptionStyleTile(preset, target: target, action: #selector(ClosureTarget.run(_:)))
            objc_setAssociatedObject(tile, &ClosureTarget.key, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return tile
        }
        let refresh = { [weak self] in
            guard let self else { return }
            let chosen = VideoCaptionPreset.of(self.look.captions)
            for tile in tiles where tile.isChosen != (tile.preset == chosen) { tile.isChosen.toggle() }
        }
        refresh()
        refreshers.append(refresh)
        let rows = stride(from: 0, to: tiles.count, by: 2).map { index -> NSStackView in
            let row = NSStackView(views: Array(tiles[index..<min(tiles.count, index + 2)]))
            row.distribution = .fillEqually
            row.spacing = 8
            return row
        }
        let grid = NSStackView(views: rows)
        grid.orientation = .vertical
        grid.spacing = 8
        for row in rows { row.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true }
        return grid
    }
}

extension VideoCaptionPreset {
    var title: String {
        switch self {
        case .clean: return L("Clean")
        case .boldSocial: return L("Bold social")
        case .karaoke: return L("Karaoke")
        case .minimal: return L("Minimal")
        }
    }
}

/// A ready-made caption style, shown by what it makes of a few words.
final class CaptionStyleTile: NSButton {
    /// Whether the captions have exactly this style.
    var isChosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(isChosen)
        }
    }

    let preset: VideoCaptionPreset
    private let sample: NSImage?
    private static let pictureHeight: CGFloat = 50

    init(_ preset: VideoCaptionPreset, target: AnyObject?, action: Selector?) {
        self.preset = preset
        sample = Self.sample(of: preset.style)
        super.init(frame: .zero)
        isBordered = false
        title = ""
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.pictureHeight + 20).isActive = true
        focusRingType = .none
        toolTip = preset.title
        setAccessibilityLabel(preset.title)
        setAccessibilityRole(.radioButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Drawn like the captions in the video, with the second word being said.
    private static func sample(of style: VideoCaptionStyle) -> NSImage? {
        // Large styles stay larger than small ones, but all of them can be read.
        let size = 30 / (CGFloat(style.fontSize) * 44).squareRoot(), side = CaptionLayout.reference * size
        let caption = VideoCaptionSegment(startTime: 0, endTime: 2, text: L("Your words"))
        guard let picture = CaptionArtwork.picture(of: caption, at: CaptionMoment(source: 1.5), style: style,
                                                   canvas: CGSize(width: side * 16 / 9, height: side)),
              let image = picture.image.cgImage else { return nil }
        // Two pixels to a point.
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: 0, y: 0, width: bounds.width, height: Self.pictureHeight).insetBy(dx: 1.5, dy: 1.5)
        let shape = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        // Neither light nor dark, like most videos.
        NSGradient(starting: NSColor(srgbRed: 0.42, green: 0.48, blue: 0.60, alpha: 1),
                   ending: NSColor(srgbRed: 0.25, green: 0.27, blue: 0.38, alpha: 1))?.draw(in: shape, angle: 60)
        if let sample {
            let scale = min(1, (box.width - 8) / sample.size.width)
            let size = NSSize(width: sample.size.width * scale, height: sample.size.height * scale)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            sample.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height),
                        from: .zero, operation: .sourceOver, fraction: isHighlighted ? 0.7 : 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        (isChosen ? VideoEditorStyle.accent : NSColor(white: 1, alpha: 0.12)).setStroke()
        shape.lineWidth = isChosen ? 2 : 1
        shape.stroke()
        let label = NSAttributedString(string: preset.title, attributes: [
            .font: VideoEditorStyle.font(11, isChosen ? .semibold : .regular),
            .foregroundColor: isChosen ? VideoEditorStyle.textPrimary : VideoEditorStyle.textSecondary,
        ])
        let width = min(label.size().width, bounds.width)
        label.draw(with: NSRect(x: (bounds.width - width) / 2, y: Self.pictureHeight + 3, width: width, height: 16),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
