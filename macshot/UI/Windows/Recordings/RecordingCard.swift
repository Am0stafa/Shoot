import AppKit

/// One take in the Recordings window: a picture of it, its name, and what is
/// known about it. It has the look of the history panel's cards.
final class RecordingCardView: NSView {
    private(set) var take: RecordedTake?
    /// What VoiceOver's press does.
    var onPress: () -> Void = {}
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            setAccessibilitySelected(isSelected)
            needsDisplay = true
        }
    }
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    private let picture = RecordingPictureView()
    private let nameLabel = RecordingCardView.label(size: 12, weight: .medium, color: .labelColor)
    private let dateLabel = RecordingCardView.label(size: 11, weight: .regular, color: .secondaryLabelColor)
    private let detailLabel = RecordingCardView.label(size: 11, weight: .regular, color: .secondaryLabelColor)
    private let badges = NSStackView()

    private static let inset: CGFloat = 8

    /// The picture area is as wide as a card allows, in the shape of a screen.
    static func height(forWidth width: CGFloat) -> CGFloat { inset + pictureHeight(forWidth: width) + 66 }
    private static func pictureHeight(forWidth width: CGFloat) -> CGFloat { ((width - 2 * inset) * 0.62).rounded() }

    override init(frame: NSRect) {
        super.init(frame: frame)
        badges.orientation = .horizontal
        badges.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5)
        badges.wantsLayer = true
        badges.layer?.backgroundColor = RecordingPictureView.pillColor.cgColor
        badges.layer?.cornerRadius = 4
        badges.spacing = 5
        [picture, nameLabel, dateLabel, detailLabel, badges].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        // It follows the visible part by itself.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }

    private static func label(size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        return label
    }

    func show(_ take: RecordedTake, facts: TakeFacts?, movieFailed: Bool) {
        self.take = take
        let problem = RecordingTexts.problem(of: take, movieFailed: movieFailed)
        picture.content = .init(image: facts?.picture, length: facts.map { RecordingTexts.length($0.duration) }, message: problem,
                                isRecording: take.state == .recording)
        nameLabel.stringValue = RecordingTexts.name(of: take)
        dateLabel.stringValue = RecordingTexts.date(take.createdAt)
        // Nothing is known about a folder that can't be read, its size included.
        detailLabel.stringValue = [facts.map { RecordingTexts.pixels($0.size) }, take.state == .unreadable ? nil : RecordingTexts.bytes(take.byteCount)]
            .compactMap { $0 }.joined(separator: "  ·  ")
        badges.setViews(RecordingBadge.badges(of: take).map(badgeView), in: .leading)
        badges.isHidden = badges.arrangedSubviews.isEmpty
        // Laid out before this card is: without room for its own edges, even an
        // empty row is a conflict that AppKit logs.
        badges.setFrameSize(NSSize(width: badges.fittingSize.width, height: RecordingPictureView.pillHeight))
        toolTip = RecordingTexts.description(of: take, facts: facts, movieFailed: movieFailed)
        setAccessibilityLabel(RecordingTexts.description(of: take, facts: facts, movieFailed: movieFailed, isSpoken: true))
        needsLayout = true
    }

    private func badgeView(_ badge: RecordingBadge) -> NSView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: badge.symbol, accessibilityDescription: badge.title)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        view.toolTip = badge.title
        view.contentTintColor = .white
        view.setAccessibilityElement(false)
        return view
    }

    override func layout() {
        super.layout()
        let inset = Self.inset, width = bounds.width - 2 * inset, height = Self.pictureHeight(forWidth: bounds.width)
        picture.frame = NSRect(x: inset, y: inset, width: width, height: height)
        let top = inset + height + 8
        nameLabel.frame = NSRect(x: inset, y: top, width: width, height: 16)
        dateLabel.frame = NSRect(x: inset, y: top + 17, width: width, height: 15)
        detailLabel.frame = NSRect(x: inset, y: top + 33, width: width, height: 15)
        badges.frame = NSRect(x: inset + 6, y: inset + height - 6 - RecordingPictureView.pillHeight,
                              width: badges.fittingSize.width, height: RecordingPictureView.pillHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let lifted = isHovered || isSelected
        (isDark ? NSColor.white : .black).withAlphaComponent(lifted ? 0.12 : 0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        guard isSelected || isHovered else { return }
        ToolbarLayout.accentColor.withAlphaComponent(isSelected ? 1 : 0.5).setStroke()
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        outline.lineWidth = isSelected ? 2 : 1.5
        outline.stroke()
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isSelected = false
    }
}

/// The picture of a take, or what stands in for it.
final class RecordingPictureView: NSView {
    struct Content {
        var image: CGImage?
        /// How long the take is, in a corner of the picture.
        var length: String?
        /// Why there is no picture.
        var message: String?
        var isRecording = false
    }

    var content = Content() { didSet { needsDisplay = true } }

    /// Whatever the picture and the appearance are, white can be read on it.
    static let pillColor = NSColor.black.withAlphaComponent(0.62)
    static let pillHeight: CGFloat = 17

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let area = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        (isDark ? NSColor.white.withAlphaComponent(0.04) : .black.withAlphaComponent(0.05)).setFill()
        area.fill()
        if let image = content.image {
            drawPicture(image)
        } else if let message = content.message {
            drawMessage(message)
        }
        if let length = content.length, content.message == nil { drawLength(length) }
    }

    private func drawPicture(_ image: CGImage) {
        let scale = min(bounds.width / CGFloat(max(1, image.width)), bounds.height / CGFloat(max(1, image.height)))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        NSImage(cgImage: image, size: size).draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                                                 hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
    }

    private func drawLength(_ length: String) {
        let text = NSAttributedString(string: length, attributes: [
            .font: UIFonts.monospacedDigit(ofSize: 10.5, weight: .semibold), .foregroundColor: NSColor.white])
        let size = text.size()
        let pill = NSRect(x: bounds.maxX - size.width - 16, y: bounds.maxY - 6 - Self.pillHeight, width: size.width + 10, height: Self.pillHeight)
        Self.pillColor.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
        text.draw(at: NSPoint(x: pill.minX + 5, y: pill.midY - size.height / 2))
    }

    private func drawMessage(_ message: String) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let text = NSAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
        let symbol = NSImage(systemSymbolName: content.isRecording ? "record.circle" : "exclamationmark.triangle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        let width = bounds.width - 20
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let iconHeight = symbol.map { $0.size.height + 6 } ?? 0
        let height = min(bounds.height - 12 - iconHeight, ceil(text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: options).height))
        var top = bounds.midY - (height + iconHeight) / 2
        if let symbol {
            let place = NSRect(x: bounds.midX - symbol.size.width / 2, y: top, width: symbol.size.width, height: symbol.size.height)
            tinted(symbol, content.isRecording ? .systemRed : .secondaryLabelColor)
                .draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            top += iconHeight
        }
        text.draw(with: NSRect(x: bounds.midX - width / 2, y: top, width: width, height: height), options: options)
    }

    private func tinted(_ symbol: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            return true
        }
    }
}

final class RecordingCardItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("RecordingCard")
    /// What to stop waiting for when the card leaves the screen.
    var request: UUID?

    var card: RecordingCardView { view as! RecordingCardView }

    override func loadView() { view = RecordingCardView() }

    override var isSelected: Bool { didSet { card.isSelected = isSelected } }

    override func prepareForReuse() {
        super.prepareForReuse()
        card.prepareForReuse()
    }
}
