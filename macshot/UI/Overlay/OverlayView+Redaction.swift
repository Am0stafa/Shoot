import Cocoa

extension SensitiveTextDetector.Kind {
    /// The name in the menu beside the PII button.
    var title: String {
        switch self {
        case .email: return L("Emails")
        case .phone: return L("Phone Numbers")
        case .ssn: return L("SSN")
        case .creditCard: return L("Credit Cards")
        case .cvv: return L("CVV Codes")
        case .expiry: return L("Expiry Dates")
        case .secretAssignment: return L("Passwords and Secrets")
        case .serviceToken: return L("Service Tokens")
        case .awsKey: return L("AWS Keys")
        case .jwt: return L("JWTs")
        case .bearer: return L("Bearer Tokens")
        case .privateKey: return L("Private Keys")
        case .hexKey: return L("Hex Keys")
        case .randomString: return L("Long Random Strings")
        case .ipv4: return L("IPv4 Addresses")
        case .ipv6: return L("IPv6 Addresses")
        case .macAddress: return L("MAC Addresses")
        case .url: return L("URLs")
        case .host: return L("Host Names")
        case .domain: return L("Domains")
        }
    }
}

/// The menu beside the PII button: one row for each kind of text to look for,
/// with the ones that are off by default under a heading of their own.
enum RedactTypeMenu {
    /// Nil for the heading.
    static let rows: [SensitiveTextDetector.Kind?] = {
        let kinds = SensitiveTextDetector.Kind.allCases
        return kinds.filter(\.isOnByDefault) + [nil] + kinds.filter { !$0.isOnByDefault }
    }()

    static var items: [ListPickerView.Item] {
        rows.map { kind in
            guard let kind else { return .init(title: L("Technical Identifiers"), isSelected: false, isEnabled: false) }
            return .init(title: kind.title, isSelected: RedactionPreferences.isEnabled(kind))
        }
    }

    static func toggle(row: Int) {
        guard rows.indices.contains(row), let kind = rows[row] else { return }
        RedactionPreferences.setEnabled(!RedactionPreferences.isEnabled(kind), for: kind)
    }
}

extension OverlayView {

    func showRedactTypePopover(anchorRect: NSRect, anchorView: NSView? = nil) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        let picker = ListPickerView()
        picker.items = RedactTypeMenu.items
        picker.onSelect = { [weak picker] row in
            RedactTypeMenu.toggle(row: row)
            picker?.items = RedactTypeMenu.items
        }
        // The whole list is taller than the room above the toolbar on a small display.
        let full = picker.preferredSize
        let size = NSSize(width: full.width, height: min(350, full.height))
        picker.frame.size.width = size.width
        let scrollView = NSScrollView(frame: NSRect(origin: .zero, size: size))
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = picker
        if let anchor = anchorView {
            PopoverHelper.show(
                scrollView, size: size, relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        } else {
            PopoverHelper.showAtPoint(
                scrollView, size: size, at: NSPoint(x: anchorRect.maxX + 4, y: anchorRect.midY),
                in: self, preferredEdge: .maxX)
        }
        picker.scroll(NSPoint(x: 0, y: picker.frame.height))
    }
}

// MARK: - Automatic redaction

extension OverlayView {

    func performAutoRedact() { redact(.sensitiveText) }
    func performRedactAllText() { redact(.allText) }
    func performRedactFaces() { redact(.faces) }
    func performRedactPeople() { redact(.people) }

    private func redact(_ subject: AutoRedactor.Subject) {
        guard state == .selected else { return }
        redact(subject, in: selectionRect, cover: RedactionPreferences.cover, color: currentColor)
    }

    /// The censor tool in Text Only mode: what it covers, and how, is the
    /// user's own choice.
    func censorText(in rect: NSRect, mode: CensorMode, color: NSColor) {
        redact(.allText, in: rect, cover: mode, color: color)
    }

    private func redact(_ subject: AutoRedactor.Subject, in area: NSRect, cover: CensorMode, color: NSColor) {
        guard let image = screenshotImage else { return }
        let request = AutoRedactor.Request(subject: subject, image: image, imageBounds: captureDrawRect,
                                           area: area, cover: cover, color: color)
        AutoRedactor.run(request) { [weak self] outcome in
            guard let self, case .found(let censors) = outcome else { return }
            self.annotations.append(contentsOf: censors)
            self.undoStack.append(contentsOf: censors.map { .added($0) })
            self.redoStack.removeAll()
            self.cachedCompositedImage = nil
            self.needsDisplay = true
        }
    }
}
