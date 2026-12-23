import Cocoa

/// Below the file name in the save panel: the format of this one file, how large the picture is in
/// it, and how large that makes the file. Nothing here is remembered.
final class SaveOptionsView: NSView, NSTextFieldDelegate {

    private let image: ImageEncoder.PreparedImage
    /// What is saved without a choice.
    private let fullSize: PictureSize
    private var size: PictureSize
    private var format: ImageEncoder.Format
    private let isSeeThrough: Bool
    private let faintCovers: [CGRect]?
    private var reading: (size: PictureSize, words: Task<[PDFImage.Word], Never>)?

    let formats = NSPopUpButton(frame: .zero, pullsDown: false)
    /// The panel has to know which kind of file it asks for.
    var onFormat: ((ImageEncoder.Format) -> Void)?
    let sizes = NSPopUpButton(frame: .zero, pullsDown: false)
    let widthField = NSTextField()
    private lazy var customWidth = NSStackView(views: [NSTextField(labelWithString: L("Width")), widthField])
    let result = NSTextField(labelWithString: "")
    /// Says what the format can not hold of this picture.
    let notice = NSTextField(labelWithString: "")
    /// Encoding is the only way to know how large the file gets. It runs beside the panel.
    private(set) var measuring: Task<Void, Never>?

    /// A PDF gets no text from `faintCovers`, and none at all without them, see `ImageSaveService`.
    init(_ image: ImageEncoder.PreparedImage, faintCovers: [CGRect]? = nil) {
        self.image = image
        self.faintCovers = faintCovers
        fullSize = image.size
        size = fullSize
        format = image.format
        isSeeThrough = ImageEncoder.isSeeThrough(image.image.pixels)
        super.init(frame: .zero)
        build()
        measure()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What is written.
    var output: ImageEncoder.PreparedImage {
        var output = image
        output.format = format
        output.outputSize = size
        return output
    }

    /// What can be selected in a PDF. It is read while the panel is open, so that saving seldom
    /// waits for it. Nil for the other formats.
    var words: Task<[PDFImage.Word], Never>? {
        guard format == .pdf, let faintCovers else { return nil }
        if let reading, reading.size == size { return reading.words }
        let output = output
        let words = Task { await PDFImage.words(in: output, outside: faintCovers) }
        reading = (size, words)
        return words
    }

    private func build() {
        let available = ImageEncoder.availableFormats + [.pdf]
        for choice in available {
            formats.addItem(withTitle: choice.displayName)
            formats.lastItem?.representedObject = choice.rawValue
        }
        formats.selectItem(at: available.firstIndex(of: format) ?? 0)
        formats.target = self
        formats.action = #selector(formatChosen)
        for (title, percent) in [("100%", 100), ("50%", 50), (L("Custom"), 0)] {
            sizes.addItem(withTitle: title)
            sizes.lastItem?.tag = percent
        }
        sizes.target = self
        sizes.action = #selector(sizeChosen)
        widthField.alignment = .right
        widthField.usesSingleLineMode = true
        widthField.delegate = self
        widthField.translatesAutoresizingMaskIntoConstraints = false
        widthField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        customWidth.isHidden = true
        result.textColor = .secondaryLabelColor
        result.font = UIFonts.monospacedDigit(ofSize: NSFont.systemFontSize)

        let sizeRow = NSStackView(views: [sizes, customWidth, result])
        sizeRow.spacing = 8
        let grid = NSGridView(views: [[NSTextField(labelWithString: L("Format:")), formats],
                                      [NSTextField(labelWithString: L("Size:")), sizeRow]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.columnSpacing = 8
        grid.rowSpacing = 8
        notice.textColor = .secondaryLabelColor
        // Its line is there for every format, as the panel doesn't grow for it.
        notice.isHidden = !isSeeThrough
        updateNotice()
        let content = NSStackView(views: [grid, notice])
        content.orientation = .vertical
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        // Room for a custom width and the size of a large file, so nothing moves out of the panel.
        frame.size = NSSize(width: 480, height: content.fittingSize.height + 24)
    }

    private func updateNotice() {
        notice.stringValue = format == .jpeg && isSeeThrough ? ImageEncoder.jpegTransparencyWarning : ""
    }

    @objc private func formatChosen() {
        guard let raw = formats.selectedItem?.representedObject as? String, let chosen = ImageEncoder.Format(rawValue: raw) else { return }
        format = chosen
        updateNotice()
        onFormat?(chosen)
        measure()
    }

    @objc private func sizeChosen() {
        let percent = sizes.selectedItem?.tag ?? 100
        customWidth.isHidden = percent != 0
        guard percent == 0 else {
            size = fullSize.scaled(toPercent: Double(percent)) ?? fullSize
            return measure()
        }
        widthField.stringValue = "\(size.width)"
        window?.makeFirstResponder(widthField)
    }

    /// Something that is no width changes nothing: the line beside it still says what is saved.
    func controlTextDidChange(_ notification: Notification) {
        guard let number = ResizeImagePopoverView.number(widthField.stringValue), number >= 1,
              let custom = fullSize.scaled(toWidth: Int(min(number, Double(Int32.max)))) else { return }
        size = custom
        measure(after: 0.3)
    }

    private func measure(after delay: TimeInterval = 0) {
        measuring?.cancel()
        let pixels = "\(size.width) × \(size.height) px"
        result.stringValue = pixels
        let output = output
        measuring = Task { [weak self] in
            // Not for every digit that is typed.
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            _ = self?.words
            let bytes = try? await MediaExportIO.perform { autoreleasepool { output.encode()?.count } }
            guard !Task.isCancelled, let self, let bytes = bytes ?? nil else { return }
            self.result.stringValue = pixels + " · "
                + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
    }
}
