import Cocoa

/// Below the file name in the save panel: how large the picture is in this one file, and how
/// large that makes the file. Nothing here is remembered.
final class SaveOptionsView: NSView, NSTextFieldDelegate {

    private let image: ImageEncoder.PreparedImage
    /// What is saved without a choice.
    private let fullSize: PictureSize
    private var size: PictureSize

    let sizes = NSPopUpButton(frame: .zero, pullsDown: false)
    let widthField = NSTextField()
    private lazy var customWidth = NSStackView(views: [NSTextField(labelWithString: L("Width")), widthField])
    let result = NSTextField(labelWithString: "")
    /// Says what the format can not hold of this picture.
    let notice = NSTextField(labelWithString: "")
    /// Encoding is the only way to know how large the file gets. It runs beside the panel.
    private(set) var measuring: Task<Void, Never>?

    init(_ image: ImageEncoder.PreparedImage) {
        self.image = image
        fullSize = image.size
        size = fullSize
        super.init(frame: .zero)
        build()
        measure()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What is written.
    var output: ImageEncoder.PreparedImage {
        var output = image
        output.outputSize = size
        return output
    }

    private func build() {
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

        let row = NSStackView(views: [NSTextField(labelWithString: L("Size:")), sizes, customWidth, result])
        row.spacing = 8
        notice.textColor = .secondaryLabelColor
        if image.format == .jpeg, ImageEncoder.isSeeThrough(image.image.pixels) {
            notice.stringValue = ImageEncoder.jpegTransparencyWarning
        }
        notice.isHidden = notice.stringValue.isEmpty
        let content = NSStackView(views: [row, notice])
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
            let bytes = try? await MediaExportIO.perform { autoreleasepool { output.encode()?.count } }
            guard !Task.isCancelled, let self, let bytes = bytes ?? nil else { return }
            self.result.stringValue = pixels + " · "
                + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
    }
}
