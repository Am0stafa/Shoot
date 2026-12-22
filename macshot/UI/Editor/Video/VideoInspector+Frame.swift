import AppKit

/// Rows of the Background and Pointer panels for the picture as a whole: the
/// user's own gradient, the recording's place in its frame, its colors, the
/// fades of the whole video, and what a click looks like.
extension VideoInspectorView {

    // MARK: The user's own gradient

    /// Below the built-in gradients: a swatch that turns the user's own on,
    /// and its controls while it is.
    func customGradientRows() -> [NSView] {
        let background = look.frame.background, shown = background.shownCustomGradient != nil
        // Until there is one: what it would start as, from the gradient picked above.
        let start = background.customGradient
            ?? VideoCustomGradient(like: BeautifyRenderer.styles[VideoGradientCatalog.styleIndex(for: background.gradientID)])
        let target = ClosureTarget { [weak self] in
            guard let self, !shown else { return }
            self.document.edit([.render]) { p in
                p.look.frame.background.kind = .gradient
                p.look.frame.background.gradientID = VideoCustomGradient.id
                p.look.frame.background.customGradient = start
                p.look.frame.enabled = true
            }
            self.document.rememberLook()
            self.rebuildSoon()
        }
        let swatch = VideoGradientSwatch(gradient: start, target: target, action: #selector(ClosureTarget.run(_:)))
        objc_setAssociatedObject(swatch, &ClosureTarget.key, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        swatch.isChosen = shown
        swatch.setAccessibilityLabel(L("Custom gradient"))
        refreshers.append { [weak self, weak swatch] in
            guard let gradient = self?.look.frame.background.customGradient else { return }
            swatch?.gradient = gradient
        }
        let row = inlineRow(L("Custom gradient"), NSView(), swatch)
        return shown ? [row, InspectorCard(gradientControls(start))] : [row]
    }

    private func gradientControls(_ start: VideoCustomGradient) -> [NSView] {
        // Controls hold the document, never the panel that holds them.
        let document = document
        let current = { document.project.look.frame.background.customGradient ?? start }
        func change(_ body: (inout VideoCustomGradient) -> Void) {
            var gradient = current()
            body(&gradient)
            document.edit([.render]) { $0.look.frame.background.customGradient = gradient }
        }
        let bar = VideoGradientBar(gradient: start)
        bar.onBegin = { document.beginGesture() }
        bar.onChange = { gradient in change { $0 = gradient } }
        bar.onEnd = {
            document.endGesture()
            document.rememberLook()
        }
        let swatch = ColorSwatchButton(color: NSColor(start.stops[0].color)) { [weak bar] color in
            guard let bar else { return }
            change { $0.setColor(color.videoRGBA, at: bar.selected) }
            document.rememberLook()
        }
        func edit(_ body: @escaping (inout VideoCustomGradient, VideoGradientBar) -> Void) -> (NSView) -> Void {
            { [weak bar] _ in
                guard let bar else { return }
                change { body(&$0, bar) }
                document.rememberLook()
            }
        }
        let add = actionIcon("plus", L("Add a color"), run: edit { gradient, bar in
            if let index = gradient.addStop(at: gradient.roomiestLocation) {
                bar.gradient = gradient
                bar.selected = index
            }
        })
        let remove = actionIcon("minus", L("Remove this color"), run: edit { $0.removeStop(at: $1.selected) })
        let reverse = actionIcon("arrow.left.arrow.right", L("Reverse the colors"), run: edit { gradient, bar in
            gradient.reverse()
            // The same color stays selected.
            bar.selected = gradient.stops.count - 1 - bar.selected
        })
        let kinds = VideoCustomGradient.Kind.allCases
        let angle = slider(L("Angle"), 0...360, get: { current().angle }, format: { "\(Int($0.rounded()))°" }) { p, v in
            // Easy to hit: straight and diagonal.
            let nearest = (v / 45).rounded() * 45
            p.look.frame.background.customGradient?.angle = abs(v - nearest) < 3 ? nearest : v.rounded()
        }
        let refresh = { [weak bar, weak swatch, weak add, weak remove, weak angle] in
            guard let bar else { return }
            let gradient = current()
            if bar.gradient != gradient { bar.gradient = gradient }
            swatch?.color = NSColor(gradient.stops[bar.selected].color)
            add?.isEnabled = gradient.canAddStop
            remove?.isEnabled = gradient.canRemoveStop
            // A radial gradient looks the same from every side.
            angle?.slider.isEnabled = gradient.kind == .linear
        }
        refresh()
        refreshers.append(refresh)
        bar.onSelect = refresh
        return [bar, inlineRow(L("Color"), NSView(), swatch, add, remove, reverse),
                segments(nil, [L("Linear"), L("Radial")], get: { kinds.firstIndex(of: current().kind) ?? 0 }) { p, i in
                    p.look.frame.background.customGradient?.kind = kinds[i]
                }, angle]
    }

    // MARK: Frame

    /// One slider for all sides, or one for each.
    func paddingRows() -> [NSView] {
        let each = look.frame.paddingSides != nil
        let choice = toggle(L("Padding for each side"), subtitle: each ? L("Below 0% the recording runs off that edge") : nil,
                            get: { [unowned self] in self.look.frame.paddingSides != nil }) { [unowned self] p, on in
            p.look.frame.paddingSides = on ? VideoFramePadding(all: p.look.frame.padding) : nil
            p.look.frame.enabled = true
            self.rebuildSoon()
        }
        guard each else {
            return [slider(L("Padding"), VideoFrameStyle.paddingRange, get: { [unowned self] in self.look.frame.padding },
                           format: Self.percent) { p, v in p.look.frame.padding = v; p.look.frame.enabled = true }, choice]
        }
        func side(_ title: String, _ path: WritableKeyPath<VideoFramePadding, Double>) -> NSView {
            slider(title, VideoFramePadding.range, get: { [unowned self] in self.look.frame.paddingSides?[keyPath: path] ?? 0 },
                   format: Self.percent) { p, v in
                // Easy to hit: exactly on the edge.
                p.look.frame.paddingSides?[keyPath: path] = abs(v) < 0.02 ? 0 : v
                p.look.frame.enabled = true
            }
        }
        return [choice, pair(side(L("Top"), \.top), side(L("Bottom"), \.bottom)), pair(side(L("Left"), \.left), side(L("Right"), \.right))]
    }

    func shadowSizeRow() -> NSView {
        slider(L("Shadow size"), VideoFrameStyle.shadowSizeRange, get: { [unowned self] in self.look.frame.shadowSize },
               format: Self.percent) { p, v in p.look.frame.shadowSize = v; p.look.frame.enabled = true }
    }

    /// What the edge highlight looks like, while it is on.
    func borderRows() -> [NSView] {
        guard look.frame.border else { return [] }
        return [slider(L("Edge width"), VideoFrameStyle.borderWidthRange, get: { [unowned self] in self.look.frame.borderWidth },
                       format: { String(format: "%.1f pt", $0) }) { p, v in p.look.frame.borderWidth = v },
                colorRow(L("Edge color"), get: { [unowned self] in self.look.frame.borderColor }) { p, color in p.look.frame.borderColor = color }]
    }

    // MARK: The whole video

    /// Correction of the recording itself; not part of the look.
    func recordingColorCard() -> NSView {
        func row(_ title: String, _ path: WritableKeyPath<VideoColorAdjustment, Double>) -> NSView {
            slider(title, VideoColorAdjustment.range, get: { [unowned self] in self.document.project.color[keyPath: path] },
                   format: { v in
                       let n = Int((v * 100).rounded())
                       return n > 0 ? "+\(n)" : "\(n)"
                   }) { p, v in p.color[keyPath: path] = abs(v) < 0.03 ? 0 : v }
        }
        return InspectorCard([row(L("Brightness"), \.brightness), row(L("Contrast"), \.contrast), row(L("Saturation"), \.saturation)])
    }

    @objc func resetRecordingColor() { document.edit([.render]) { $0.color = VideoColorAdjustment() } }

    /// Fades of the whole video from and to black.
    func fadeCard() -> NSView {
        func row(_ title: String, _ path: ReferenceWritableKeyPath<VideoProject, Double>) -> NSView {
            slider(title, 0...VideoProject.maxFade, get: { [unowned self] in self.document.project[keyPath: path] },
                   format: { $0 < 0.05 ? L("Off") : String(format: "%.1fs", $0) }) { p, v in p[keyPath: path] = (v * 10).rounded() / 10 }
        }
        return InspectorCard([row(L("Fade in"), \.fadeIn), row(L("Fade out"), \.fadeOut)])
    }

    // MARK: Clicks

    /// Everything about a click but its style. Only what the style uses.
    func clickRows() -> [NSView] {
        let effect = look.cursor.clickEffect
        guard effect != .none else { return [] }
        var rows: [NSView] = [
            slider(L("Size"), VideoCursorStyle.clickSizeRange, get: { [unowned self] in self.look.cursor.clickSize },
                   format: { String(format: "%.1f×", $0) }) { p, v in p.look.cursor.clickSize = v },
            slider(L("Opacity"), VideoCursorStyle.clickOpacityRange, get: { [unowned self] in self.look.cursor.clickOpacity },
                   format: Self.percent) { p, v in p.look.cursor.clickOpacity = v },
            slider(L("Duration"), VideoCursorStyle.clickDurationRange, get: { [unowned self] in self.look.cursor.clickDuration },
                   format: { String(format: "%.1fs", $0) }) { p, v in p.look.cursor.clickDuration = v },
        ]
        // The spotlight darkens what is around it; it has no color.
        guard effect != .spotlight else { return rows }
        rows.append(colorRow(L("Click color"), get: { [unowned self] in self.look.cursor.clickColor }) { p, color in p.look.cursor.clickColor = color })
        rows.append(toggle(L("Another color for right clicks"), get: { [unowned self] in self.look.cursor.rightClickColor != nil }) { [unowned self] p, on in
            p.look.cursor.rightClickColor = on ? VideoRGBA(0.98, 0.62, 0.23, p.look.cursor.clickColor.a) : nil
            self.rebuildSoon()
        })
        if look.cursor.rightClickColor != nil {
            rows.append(colorRow(L("Right-click color"), get: { [unowned self] in self.look.cursor.rightClickColor ?? self.look.cursor.clickColor }) { p, color in
                p.look.cursor.rightClickColor = color
            })
        }
        return rows
    }

    // MARK: Rows

    private static let percent = { (v: Double) in "\(Int((v * 100).rounded()))%" }

    /// "Label …… controls" on one line; the first control takes what is left.
    func inlineRow(_ title: String, _ controls: NSView...) -> NSView {
        let label = VideoEditorStyle.label(title, size: 12)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let row = NSStackView(views: [label] + controls)
        row.orientation = .horizontal
        row.spacing = 8
        controls.first?.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        controls.first?.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return row
    }

    /// Two rows side by side.
    private func pair(_ left: NSView, _ right: NSView) -> NSView {
        let row = NSStackView(views: [left, right])
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 14
        return row
    }

    func actionIcon(_ symbol: String, _ tooltip: String, run: @escaping (NSView) -> Void) -> VideoIconButton {
        let button = VideoIconButton(symbol: symbol, size: 12, tooltip: tooltip, target: nil, action: nil)
        let target = ClosureTarget { [weak button] in if let button { run(button) } }
        button.target = target
        button.action = #selector(ClosureTarget.run(_:))
        objc_setAssociatedObject(button, &ClosureTarget.key, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    /// Shows other controls once the one being used is done with its click.
    func rebuildSoon() { DispatchQueue.main.async { [weak self] in self?.rebuildInPlace() } }
}
