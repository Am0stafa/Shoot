import Cocoa

/// A preview of several captures in one picture, and how they are arranged in it.
final class CombineView: NSView {

    private final class Item {
        let capture: CombinableCapture
        var thumbnail: CGImage?
        init(_ capture: CombinableCapture) { self.capture = capture }
    }

    /// In the order in which they are arranged.
    private var items: [Item]
    private var choices = CombineChoices.saved
    private var beautify = BeautifyConfig.saved
    /// Nil when there is nothing to combine.
    private(set) var arranged: CombinedPicture.Layout?

    /// Gets the finished picture.
    var onFinish: ((NSImage) -> Void)?
    var onCancel: (() -> Void)?
    /// Something went wrong while the picture was made.
    var onFailure: (() -> Void)?

    let preview = CombinePreview()
    let arrangement = NSSegmentedControl(labels: [L("Side by Side"), L("Stacked"), L("Grid")], trackingMode: .selectOne,
                                         target: nil, action: nil)
    let spacing = NSSlider(value: 0, minValue: Double(CombineChoices.spacings.lowerBound),
                           maxValue: Double(CombineChoices.spacings.upperBound), target: nil, action: nil)
    private let spacingValue = NSTextField(labelWithString: "")
    let sameSize = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let background = NSPopUpButton(frame: .zero, pullsDown: false)
    let color = NSColorWell(frame: NSRect(x: 0, y: 0, width: 44, height: 24))
    /// Beautify's background. Opens the choice of all of them.
    let style = NSButton(title: "", target: nil, action: nil)
    let result = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    let cancelButton = NSButton(title: L("Cancel"), target: nil, action: nil)
    let openButton = NSButton(title: L("Open in Editor"), target: nil, action: nil)

    private(set) var loading: Task<Void, Never>?
    private(set) var rendering: Task<Void, Never>?

    init(_ captures: [CombinableCapture]) {
        items = captures.map { Item($0) }
        super.init(frame: NSRect(x: 0, y: 0, width: 760, height: 560))
        build()
        update()
        loadThumbnails()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Nothing is waited for any more.
    func stop() {
        loading?.cancel()
        rendering?.cancel()
    }

    // MARK: - Controls

    private func build() {
        for (control, action) in [(arrangement, #selector(arrangementChanged)), (spacing, #selector(spacingChanged)),
                                  (sameSize, #selector(sameSizeChanged)), (background, #selector(backgroundChanged)),
                                  (color, #selector(colorChanged)), (style, #selector(chooseStyle)),
                                  (cancelButton, #selector(cancel)), (openButton, #selector(open))] as [(NSControl, Selector)] {
            control.target = self
            control.action = action
        }
        spacing.isContinuous = true
        spacing.setAccessibilityLabel(L("Spacing"))
        spacing.widthAnchor.constraint(equalToConstant: 160).isActive = true
        spacingValue.font = UIFonts.monospacedDigit(ofSize: NSFont.systemFontSize)
        spacingValue.widthAnchor.constraint(equalToConstant: 48).isActive = true
        background.addItems(withTitles: [L("None"), L("Color"), L("Beautify")])
        color.widthAnchor.constraint(equalToConstant: 44).isActive = true
        color.heightAnchor.constraint(equalToConstant: 24).isActive = true
        style.isBordered = false
        style.imagePosition = .imageOnly
        style.setAccessibilityLabel(L("Beautify"))
        result.textColor = .secondaryLabelColor
        result.font = UIFonts.monospacedDigit(ofSize: NSFont.systemFontSize)
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        cancelButton.keyEquivalent = "\u{1b}"
        openButton.keyEquivalent = "\r"
        preview.onSwap = { [weak self] one, other in
            self?.items.swapAt(one, other)
            self?.updatePreview()
        }

        func label(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.alignment = .right
            return label
        }
        let grid = NSGridView(views: [
            [label(L("Layout")), NSStackView(views: [arrangement, sameSize])],
            [label(L("Spacing")), NSStackView(views: [spacing, spacingValue])],
            [label(L("Background")), NSStackView(views: [background, color, style])],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .none
        grid.yPlacement = .center
        grid.rowSpacing = 10
        // The same for each, so that a choice doesn't move the others.
        for row in 0..<grid.numberOfRows { grid.row(at: row).height = 26 }
        grid.columnSpacing = 10
        let buttons = NSStackView()
        buttons.setViews([result], in: .leading)
        buttons.setViews([progress, cancelButton, openButton], in: .trailing)

        for view in [preview, grid, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: topAnchor),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            grid.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 16),
            grid.centerXAnchor.constraint(equalTo: centerXAnchor),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            buttons.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 16),
            buttons.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            buttons.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
    }

    /// The choices as the controls show them, and what follows from them.
    private func update() {
        arrangement.selectedSegment = choices.arrangement.rawValue
        spacing.doubleValue = Double(choices.spacing)
        spacingValue.stringValue = "\(Int(choices.spacing)) pt"
        sameSize.title = choices.arrangement == .sideBySide ? L("Same height") : L("Same width")
        sameSize.state = choices.matchesSizes ? .on : .off
        background.selectItem(at: choices.background.rawValue)
        color.color = choices.color
        color.isHidden = choices.background != .color
        style.isHidden = choices.background != .beautify
        if choices.background == .beautify { style.image = swatch() }
        updatePreview()
    }

    private func change(_ change: (inout CombineChoices) -> Void) {
        change(&choices)
        choices.save()
        update()
    }

    @objc private func arrangementChanged() {
        change { $0.arrangement = CombinedPicture.Arrangement(rawValue: arrangement.selectedSegment) ?? .sideBySide }
    }

    @objc private func spacingChanged() { change { $0.spacing = CGFloat(spacing.doubleValue).rounded() } }
    @objc private func sameSizeChanged() { change { $0.matchesSizes = sameSize.state == .on } }
    @objc private func colorChanged() { change { $0.color = color.color } }

    @objc private func backgroundChanged() {
        change { $0.background = CombineChoices.Background(rawValue: background.indexOfSelectedItem) ?? .color }
    }

    /// Beautify has one style for everything: the one chosen here is the next capture's too.
    @objc private func chooseStyle() {
        let picker = GradientPickerView(selectedIndex: beautify.styleIndex, addsImages: false)
        picker.onSelect = { [weak self] index in
            UserDefaults.standard.set(index, forKey: "beautifyStyleIndex")
            self?.beautify = .saved
            self?.update()
        }
        PopoverHelper.show(picker, size: picker.preferredSize, relativeTo: style.bounds, of: style, preferredEdge: .maxY)
    }

    private func swatch() -> NSImage? {
        let size = NSSize(width: 44, height: 24), pixels = PictureSize(width: 88, height: 48)
        guard let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = NSRect(x: 0, y: 0, width: pixels.width, height: pixels.height)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        context.clip()
        BeautifyRenderer.drawGradientBackground(
            in: rect, config: beautify, context: context,
            prerenderedMesh: BeautifyRenderer.prerenderBackground(config: beautify, width: pixels.width, height: pixels.height))
        return context.makeImage().map { NSImage(cgImage: $0, size: size) }
    }

    // MARK: - Picture

    /// What Beautify draws around the captures. Their corners are rounded already, and their
    /// shadows are made from their shapes.
    private var frameConfig: BeautifyConfig {
        var config = beautify
        config.mode = .rounded
        config.cornerRadius = 0
        return config
    }

    private var cornerRadius: CGFloat { choices.background == .beautify ? beautify.cornerRadius : 0 }
    private var fillColor: CGColor? { choices.background == .color ? choices.color.cgColor : nil }
    private var padding: CGFloat { choices.background == .beautify ? beautify.padding : 0 }
    private var space: CGColorSpace { CombinedPicture.commonSpace(of: items.map(\.capture.colorSpace)) }

    private func updatePreview() {
        arranged = choices.picture.layout(of: items.map(\.capture.part))
        guard let layout = arranged else { return preview.show(nil, places: []) }
        let isSavable = layout.isSavable(margin: padding)
        openButton.isEnabled = isSavable && items.count > 1 && rendering == nil
        if isSavable {
            let margin = Int((padding * layout.density).rounded()) * 2
            result.stringValue = "\(layout.size.width + margin) × \(layout.size.height + margin)"
        } else {
            result.stringValue = L("That is too large.")
        }

        let small = layout.reduced(to: 1400)
        guard let pixels = CombinedPicture.render(small, cornerRadius: cornerRadius, color: fillColor, in: space, pixels: {
            self.items[$0].thumbnail ?? Self.placeholder
        }) else { return preview.show(nil, places: []) }
        let picture = finished(pixels, size: small.pointSize)
        let origin = choices.background == .beautify
            ? BeautifyRenderer.contentRect(forImageSize: small.pointSize, config: frameConfig).origin : .zero
        preview.show(picture, places: small.places.map {
            NSRect(x: origin.x + $0.minX / small.density, y: origin.y + $0.minY / small.density,
                   width: $0.width / small.density, height: $0.height / small.density)
        })
    }

    private func finished(_ pixels: CGImage, size: NSSize) -> NSImage {
        let picture = NSImage(cgImage: pixels, size: size)
        return choices.background == .beautify ? BeautifyRenderer.render(image: picture, config: frameConfig) : picture
    }

    /// Stands for a capture that is still being read.
    private static let placeholder: CGImage? = {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.setFillColor(gray: 0.6, alpha: 1)
        context?.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context?.makeImage()
    }()

    private func loadThumbnails() {
        let side = max(240, min(1200, 3600 / max(1, items.count)))
        loading = Task { [weak self, items] in
            for item in items {
                let preview = item.capture.preview
                let thumbnail = try? await MediaExportIO.perform { preview(side) }
                guard let self, !Task.isCancelled else { return }
                item.thumbnail = thumbnail ?? nil
                self.updatePreview()
            }
        }
    }

    @objc private func cancel() { onCancel?() }

    @objc private func open() {
        guard let layout = arranged, rendering == nil else { return }
        let captures = items.map(\.capture), corner = cornerRadius, color = fillColor, space = space
        progress.startAnimation(nil)
        openButton.isEnabled = false
        rendering = Task { [weak self] in
            let pixels = try? await MediaExportIO.perform {
                CombinedPicture.render(layout, cornerRadius: corner, color: color, in: space) { captures[$0].pixels() }
            }
            guard let self, !Task.isCancelled else { return }
            self.rendering = nil
            self.progress.stopAnimation(nil)
            self.updatePreview()
            if let pixels = pixels ?? nil {
                self.onFinish?(self.finished(pixels, size: layout.pointSize))
            } else {
                self.onFailure?()
            }
        }
    }
}
