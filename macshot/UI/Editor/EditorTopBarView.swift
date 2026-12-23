import Cocoa

/// Real NSView top bar for the editor window. Pinned to top of container.
/// Contains: pixel dimensions, crop/rotate/flip/add-capture buttons, drag-out handle, zoom dropdown.
class EditorTopBarView: NSView {

    weak var overlayView: OverlayView?
    /// Drags the current image into other apps; the editor controller supplies the image.
    let dragHandle = EditorDragHandleView()
    /// The picture's size in pixels. A click resizes it.
    private let sizeButton = NSButton()
    private var zoomButton: NSButton!
    private var doneButton: NSButton?
    private var toolButtons: [NSButton] = []
    private let bottomBorder = NSView()
    var onDone: (() -> Void)?
    var onSaveProject: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .minYMargin]  // pin to top, stretch width
        layer?.backgroundColor = ToolbarLayout.bgColor.cgColor

        sizeButton.bezelStyle = .recessed
        sizeButton.isBordered = false
        sizeButton.title = ""
        sizeButton.font = UIFonts.monospacedDigit(ofSize: 11, weight: .medium)
        sizeButton.contentTintColor = ToolbarLayout.iconColor.withAlphaComponent(0.45)
        sizeButton.toolTip = L("Resize Image")
        sizeButton.target = self
        sizeButton.action = #selector(sizeClicked)

        let cropBtn = makeButton("crop", tooltip: L("Crop"), action: #selector(cropClicked))
        let rotateLeftBtn = makeButton("rotate.left", tooltip: L("Rotate Left"), action: #selector(rotateLeftClicked))
        let rotateRightBtn = makeButton("rotate.right", tooltip: L("Rotate Right"), action: #selector(rotateRightClicked))
        let flipHBtn = makeButton("arrow.left.and.right.righttriangle.left.righttriangle.right", tooltip: L("Flip Horizontal"), action: #selector(flipHClicked))
        let flipVBtn = makeButton("arrow.up.and.down.righttriangle.up.righttriangle.down", tooltip: L("Flip Vertical"), action: #selector(flipVClicked))
        let addCaptureBtn = makeButton("rectangle.badge.plus",
            tooltip: L("Add Capture. Right-click to combine with recent captures."), action: #selector(addCaptureClicked))
        let captureMenu = NSMenu()
        captureMenu.addItem(withTitle: L("Add Capture"), action: #selector(addCaptureClicked), keyEquivalent: "").target = self
        // Answered by the window's controller, as in the File menu.
        captureMenu.addItem(withTitle: L("Combine with Recent Captures..."),
            action: #selector(DetachedEditorWindowController.combineWithRecentCaptures(_:)), keyEquivalent: "")
        addCaptureBtn.menu = captureMenu
        let saveProjectBtn = makeButton("square.and.arrow.down.on.square",
            tooltip: L("Save as Editable Project (⇧⌘S)"), action: #selector(saveProjectClicked))
        toolButtons = [cropBtn, rotateLeftBtn, rotateRightBtn, flipHBtn, flipVBtn, addCaptureBtn, saveProjectBtn]

        // Zoom dropdown button
        zoomButton = NSButton()
        zoomButton.bezelStyle = .recessed
        zoomButton.isBordered = false
        zoomButton.title = "100% ▾"
        zoomButton.font = UIFonts.monospacedDigit(ofSize: 11, weight: .medium)
        zoomButton.contentTintColor = ToolbarLayout.iconColor.withAlphaComponent(0.45)
        zoomButton.target = self
        zoomButton.action = #selector(zoomButtonClicked)

        // Bottom border
        let border = bottomBorder
        border.wantsLayer = true
        border.translatesAutoresizingMaskIntoConstraints = false
        addSubview(border)

        // Layout with constraints
        for v: NSView in [sizeButton, cropBtn, rotateLeftBtn, rotateRightBtn, flipHBtn, flipVBtn,
                          addCaptureBtn, saveProjectBtn, dragHandle, zoomButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),

            sizeButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            sizeButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            cropBtn.leadingAnchor.constraint(equalTo: sizeButton.trailingAnchor, constant: 16),
            cropBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            cropBtn.widthAnchor.constraint(equalToConstant: 24),
            cropBtn.heightAnchor.constraint(equalToConstant: 22),

            rotateLeftBtn.leadingAnchor.constraint(equalTo: cropBtn.trailingAnchor, constant: 4),
            rotateLeftBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            rotateLeftBtn.widthAnchor.constraint(equalToConstant: 24),
            rotateLeftBtn.heightAnchor.constraint(equalToConstant: 22),

            rotateRightBtn.leadingAnchor.constraint(equalTo: rotateLeftBtn.trailingAnchor, constant: 4),
            rotateRightBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            rotateRightBtn.widthAnchor.constraint(equalToConstant: 24),
            rotateRightBtn.heightAnchor.constraint(equalToConstant: 22),

            flipHBtn.leadingAnchor.constraint(equalTo: rotateRightBtn.trailingAnchor, constant: 4),
            flipHBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            flipHBtn.widthAnchor.constraint(equalToConstant: 24),
            flipHBtn.heightAnchor.constraint(equalToConstant: 22),

            flipVBtn.leadingAnchor.constraint(equalTo: flipHBtn.trailingAnchor, constant: 4),
            flipVBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            flipVBtn.widthAnchor.constraint(equalToConstant: 24),
            flipVBtn.heightAnchor.constraint(equalToConstant: 22),

            addCaptureBtn.leadingAnchor.constraint(equalTo: flipVBtn.trailingAnchor, constant: 12),
            addCaptureBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            addCaptureBtn.widthAnchor.constraint(equalToConstant: 24),
            addCaptureBtn.heightAnchor.constraint(equalToConstant: 22),

            saveProjectBtn.leadingAnchor.constraint(equalTo: addCaptureBtn.trailingAnchor, constant: 12),
            saveProjectBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            saveProjectBtn.widthAnchor.constraint(equalToConstant: 24),
            saveProjectBtn.heightAnchor.constraint(equalToConstant: 22),

            zoomButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            zoomButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            dragHandle.trailingAnchor.constraint(equalTo: zoomButton.leadingAnchor, constant: -10),
            dragHandle.centerYAnchor.constraint(equalTo: centerYAnchor),
            dragHandle.widthAnchor.constraint(equalToConstant: 40),
            dragHandle.heightAnchor.constraint(equalToConstant: 22),

            border.leadingAnchor.constraint(equalTo: leadingAnchor),
            border.trailingAnchor.constraint(equalTo: trailingAnchor),
            border.bottomAnchor.constraint(equalTo: bottomAnchor),
            border.heightAnchor.constraint(equalToConstant: 0.5),
        ])

        applyHUDColors()
        NotificationCenter.default.addObserver(
            self, selector: #selector(hudColorsChanged),
            name: .toolbarColorsDidChange, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func hudColorsChanged() {
        applyHUDColors()
    }

    private func applyHUDColors() {
        appearance = ToolbarLayout.appearance  // the title of Done takes its color from it
        layer?.backgroundColor = ToolbarLayout.bgColor.cgColor
        bottomBorder.layer?.backgroundColor = (ToolbarLayout.usesLightPalette
            ? NSColor(white: 0.82, alpha: 1.0) : NSColor(white: 0.25, alpha: 1.0)).cgColor
        sizeButton.contentTintColor = ToolbarLayout.iconColor.withAlphaComponent(0.45)
        zoomButton.contentTintColor = ToolbarLayout.iconColor.withAlphaComponent(0.45)
        for button in toolButtons {
            button.contentTintColor = ToolbarLayout.iconColor.withAlphaComponent(0.85)
        }
        doneButton?.contentTintColor = ToolbarLayout.accentColor
        dragHandle.needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private func makeButton(_ symbol: String, tooltip: String, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.bezelStyle = .recessed
        btn.isBordered = false
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        btn.contentTintColor = ToolbarLayout.iconColor.withAlphaComponent(0.85)
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        return btn
    }

    func updateSizeLabel(width: Int, height: Int) {
        sizeButton.title = "\(width) × \(height) ▾"
    }

    func updateZoom(_ magnification: CGFloat) {
        zoomButton.title = "\(Int(magnification * 100))% ▾"
    }

    // MARK: - Zoom dropdown

    @objc private func zoomButtonClicked() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let zoomIn = NSMenuItem(title: L("Zoom In"), action: #selector(zoomInAction), keyEquivalent: "+")
        zoomIn.keyEquivalentModifierMask = .command
        zoomIn.target = self
        menu.addItem(zoomIn)

        let zoomOut = NSMenuItem(title: L("Zoom Out"), action: #selector(zoomOutAction), keyEquivalent: "-")
        zoomOut.keyEquivalentModifierMask = .command
        zoomOut.target = self
        menu.addItem(zoomOut)

        menu.addItem(.separator())

        let fitCanvas = NSMenuItem(title: L("Fit Canvas"), action: #selector(fitCanvasAction), keyEquivalent: "1")
        fitCanvas.keyEquivalentModifierMask = .command
        fitCanvas.target = self
        menu.addItem(fitCanvas)

        menu.addItem(.separator())

        let presets: [(String, CGFloat, String)] = [
            ("50%", 0.5, ""),
            ("100%", 1.0, "0"),
            ("200%", 2.0, ""),
        ]
        let currentMag = overlayView?.enclosingScrollView?.magnification ?? 1.0
        for (title, mag, key) in presets {
            let item = NSMenuItem(title: title, action: #selector(zoomPresetAction(_:)), keyEquivalent: key)
            if !key.isEmpty { item.keyEquivalentModifierMask = .command }
            item.target = self
            item.tag = Int(mag * 100)
            if abs(currentMag - mag) < 0.01 { item.state = .on }
            menu.addItem(item)
        }

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: zoomButton.bounds.height + 2), in: zoomButton)
    }

    @objc private func zoomInAction() {
        guard let sv = overlayView?.enclosingScrollView, let doc = sv.documentView else { return }
        let newMag = min(sv.maxMagnification, sv.magnification * 1.25)
        sv.setMagnification(newMag, centeredAt: NSPoint(x: doc.bounds.midX, y: doc.bounds.midY))
        updateZoom(newMag)
    }

    @objc private func zoomOutAction() {
        guard let sv = overlayView?.enclosingScrollView, let doc = sv.documentView else { return }
        let newMag = max(sv.minMagnification, sv.magnification / 1.25)
        sv.setMagnification(newMag, centeredAt: NSPoint(x: doc.bounds.midX, y: doc.bounds.midY))
        updateZoom(newMag)
    }

    @objc func fitCanvasAction() { overlayView?.fitEditorCanvasToWindow() }

    @objc private func zoomPresetAction(_ sender: NSMenuItem) {
        let mag = CGFloat(sender.tag) / 100.0
        guard let sv = overlayView?.enclosingScrollView else { return }
        sv.magnification = mag
        updateZoom(mag)
    }

    // MARK: - Top bar actions

    /// Show a "Done" button for committing edits back to history.
    func showDoneButton() {
        guard doneButton == nil else { return }
        let btn = NSButton()
        btn.bezelStyle = .recessed
        btn.isBordered = true
        btn.title = L("Done")
        btn.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        btn.contentTintColor = ToolbarLayout.accentColor
        btn.target = self
        btn.action = #selector(doneClicked)
        btn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(btn)
        NSLayoutConstraint.activate([
            btn.trailingAnchor.constraint(equalTo: dragHandle.leadingAnchor, constant: -12),
            btn.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        doneButton = btn
    }

    /// Remove the Done button (used until the user makes an edit).
    func hideDoneButton() {
        doneButton?.removeFromSuperview()
        doneButton = nil
    }

    @objc private func doneClicked() { onDone?() }

    @objc private func sizeClicked() {
        guard !PopoverHelper.toggleClosedIfOpen(), let size = overlayView?.pictureSize else { return }
        let popover = ResizeImagePopoverView(size)
        popover.onResize = { [weak self] size in
            PopoverHelper.dismiss()
            self?.overlayView?.resizePicture(to: size)
        }
        PopoverHelper.show(popover, size: popover.frame.size, relativeTo: sizeButton.bounds, of: sizeButton)
    }

    @objc private func cropClicked() {
        overlayView?.handleToolbarAction(.tool(.crop))
    }

    @objc private func rotateLeftClicked() { overlayView?.rotateImage(.left) }
    @objc private func rotateRightClicked() { overlayView?.rotateImage(.right) }
    @objc private func flipHClicked() { overlayView?.flipImageHorizontally() }
    @objc private func flipVClicked() { overlayView?.flipImageVertically() }
    @objc private func saveProjectClicked() {
        overlayView?.commitTextFieldIfNeeded()
        onSaveProject?()
    }

    // Through the toolbar path, so a label still being typed is committed
    // before the editor hides for the new capture.
    @objc private func addCaptureClicked() { overlayView?.handleToolbarAction(.addCapture) }

    private var barTracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = barTracking { removeTrackingArea(ta) }
        let ta = NSTrackingArea(rect: bounds,
                                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways],
                                owner: self, userInfo: nil)
        addTrackingArea(ta)
        barTracking = ta
    }

    override func mouseEntered(with event: NSEvent) {
        overlayView?.clearDrawingCursorPreview()
        // Read when the pointer comes in: the shortcut and whether tooltips
        // show it can change in Settings while the editor is open.
        toolButtons.first?.toolTip = overlayView?.toolbarTooltipText(for: .tool(.crop), base: L("Crop"))
        NSCursor.arrow.set()
    }
    override func mouseMoved(with event: NSEvent) {
        overlayView?.clearDrawingCursorPreview()
        NSCursor.arrow.set()
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}
