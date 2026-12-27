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
    private var begun: (size: PictureSize, reading: PDFImage.Reading)?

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
    var reading: PDFImage.Reading? {
        guard format == .pdf, let faintCovers else { return nil }
        if let begun, begun.size == size { return begun.reading }
        begun?.reading.text.cancel()
        let reading = PDFImage.read(output, outside: faintCovers)
        begun = (size, reading)
        return reading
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
        // Room for the size of any file: nothing moves when it comes.
        let longest = NSTextField(labelWithString: "\(fullSize.width) × \(fullSize.height) px · 999.9 MB")
        longest.font = result.font
        result.widthAnchor.constraint(greaterThanOrEqualToConstant: longest.fittingSize.width).isActive = true
        notice.textColor = .secondaryLabelColor
        let warnings = available.compactMap { ImageEncoder.sizeWarning(for: $0, fullSize) }
            + (isSeeThrough ? [ImageEncoder.jpegTransparencyWarning] : [])
        // Its line is there for every format, as the panel doesn't grow for it.
        notice.isHidden = warnings.isEmpty
        notice.stringValue = warnings.max { width(of: $0) < width(of: $1) } ?? ""
        let lines = warnings.isEmpty ? [grid] : [grid, notice]
        var height: CGFloat = 12
        for line in lines {
            line.translatesAutoresizingMaskIntoConstraints = false
            addSubview(line)
            NSLayoutConstraint.activate([line.centerXAnchor.constraint(equalTo: centerXAnchor),
                                         line.topAnchor.constraint(equalTo: topAnchor, constant: height)])
            height += line.fittingSize.height + 8
        }
        // As wide as the longest line, or it would reach out of the panel.
        frame.size = NSSize(width: 24 + (lines.map(\.fittingSize.width).max() ?? 0), height: height + 4)
        customWidth.isHidden = true
        updateNotice()
    }

    private func width(of text: String) -> CGFloat {
        notice.stringValue = text
        return notice.fittingSize.width
    }

    private func updateNotice() {
        notice.stringValue = ImageEncoder.sizeWarning(for: format, size)
            ?? (format == .jpeg && isSeeThrough ? ImageEncoder.jpegTransparencyWarning : "")
    }

    @objc private func formatChosen() {
        guard let raw = formats.selectedItem?.representedObject as? String, let chosen = ImageEncoder.Format(rawValue: raw) else { return }
        format = chosen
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
        updateNotice()
        let pixels = "\(size.width) × \(size.height) px"
        result.stringValue = pixels
        let output = output
        measuring = Task { [weak self] in
            // Not for every digit that is typed.
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            _ = self?.reading
            let bytes = try? await MediaExportIO.perform { autoreleasepool { output.encode()?.count } }
            guard !Task.isCancelled, let self, let bytes = bytes ?? nil else { return }
            self.result.stringValue = pixels + " · "
                + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
    }
}
