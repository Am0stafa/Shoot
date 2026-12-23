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

    /// The rows, for a popover. Several can be clicked while it is open. The whole list
    /// is taller than the room above the toolbar on a small display, so it scrolls.
    static func list(onChange: @escaping () -> Void = {}) -> NSScrollView {
        let picker = ListPickerView()
        picker.items = items
        picker.onSelect = { [weak picker] row in
            toggle(row: row)
            picker?.items = items
            onChange()
        }
        let full = picker.preferredSize
        let size = NSSize(width: full.width, height: min(350, full.height))
        picker.frame.size.width = size.width
        let scrollView = NSScrollView(frame: NSRect(origin: .zero, size: size))
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = picker
        picker.scroll(NSPoint(x: 0, y: picker.frame.height))
        return scrollView
    }
}

extension OverlayView {

    func showRedactTypePopover(anchorRect: NSRect, anchorView: NSView? = nil) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        let list = RedactTypeMenu.list()
        if let anchor = anchorView {
            PopoverHelper.show(
                list, size: list.frame.size, relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        } else {
            PopoverHelper.showAtPoint(
                list, size: list.frame.size, at: NSPoint(x: anchorRect.maxX + 4, y: anchorRect.midY),
                in: self, preferredEdge: .maxX)
        }
    }
}

// MARK: - Automatic redaction

extension AutoRedactor.Subject {
    /// What the user reads when there was nothing to cover.
    var emptyNotice: String {
        switch self {
        case .sensitiveText: return L("No sensitive text found")
        case .allText: return L("No text found")
        case .faces: return L("No faces found")
        case .people: return L("No people found")
        }
    }

    var failureNotice: String {
        switch self {
        case .sensitiveText, .allText: return L("Text recognition failed, so nothing was redacted")
        case .faces, .people: return L("The image could not be searched, so nothing was redacted")
        }
    }
}

extension OverlayView {

    func performAutoRedact() { redactSelection(.sensitiveText) }
    func performRedactAllText() { redactSelection(.allText) }
    func performRedactFaces() { redactSelection(.faces) }
    func performRedactPeople() { redactSelection(.people) }

    private func redactSelection(_ subject: AutoRedactor.Subject) {
        guard state == .selected, let source = redactionSource else { return }
        let area = source.area
        var request = AutoRedactor.Request(subject: subject, image: source.image, imageBounds: source.imageBounds,
                                           area: area, cover: offered(RedactionPreferences.cover), color: currentColor)
        // Of a selection over several displays this one has only a part.
        if let stitched = overlayDelegate?.overlayViewStitchedSelection() {
            request.image = stitched
            request.imageBounds = NSRect(origin: pixelSnappedSelectionRect.origin, size: stitched.size)
        }
        search(for: request) {
            // It can be moved and resized during the search.
            area.insetBy(dx: -1, dy: -1).contains($0.selectionRect)
        }
    }

    /// The censor tool in Text Only mode: what it covers, and how, is the
    /// user's own choice.
    func censorText(in rect: NSRect, mode: CensorMode, color: NSColor) {
        guard let screenshot = screenshotImage else { return }
        let request = AutoRedactor.Request(subject: .allText, image: screenshot, imageBounds: captureDrawRect,
                                           area: rect, cover: mode, color: color)
        search(for: request) { _ in true }
    }

    /// Looks for text where it is now: areas that were moved are part of the picture.
    /// `isSearched` says whether what is selected at the end was all searched.
    private func search(for request: AutoRedactor.Request, isSearched: @escaping (OverlayView) -> Bool) {
        guard let picture = annotations.movedAreas(on: request.image, in: request.imageBounds) else {
            showOverlayError(request.subject.failureNotice)
            return
        }
        var request = request
        request.image = picture
        let moved = movedPixels
        redactions.search(for: request) { [weak self, subject = request.subject] outcome in
            guard let self else { return false }
            guard self.movedPixels == moved else {
                self.showOverlayError(L("The image changed, so the redaction was stopped. Run it again."), isError: false)
                return false
            }
            return self.apply(outcome, of: subject, selectionIsSearched: isSearched(self))
        }
    }

    /// Adds the censors, or says why there are none or could be too few. True
    /// when the capture can be shared as it is now.
    private func apply(_ outcome: AutoRedactor.Outcome, of subject: AutoRedactor.Subject,
                       selectionIsSearched: Bool) -> Bool {
        switch outcome {
        case .found(let censors), .incomplete(let censors): addFoundCensors(censors)
        case .nothing: break
        case .failed:
            showOverlayError(subject.failureNotice)
            return false
        }
        guard selectionIsSearched else {
            showOverlayError(L("The selection changed during the search. Redact it again before you share it."))
            return false
        }
        // Said before anything leaves, not after: the overlay would be gone.
        if case .incomplete = outcome {
            showOverlayError(redactions.holdsOutput
                ? L("Some text could only be read roughly. Check the result, then repeat the last action.")
                : L("Some text could only be read roughly. Check the result before you share it."))
            return false
        }
        guard case .nothing = outcome else { return true }
        showOverlayError(redactions.holdsOutput
            ? String(format: L("%@. Repeat the last action to use the capture as it is."), subject.emptyNotice)
            : subject.emptyNotice, isError: false)
        return false
    }

    /// One undo step, in every place that shows or renders annotations.
    private func addFoundCensors(_ censors: [Annotation]) {
        guard !censors.isEmpty else { return }
        annotations.append(contentsOf: censors)
        undoStack.append(contentsOf: censors.map { .added($0) })
        redoStack.removeAll()
        cachedCompositedImage = nil
        needsDisplay = true
    }

    /// Takes back what the first click of a double-click drew, but not the
    /// censors that were found between the two clicks: the copy that follows
    /// would go out without them.
    func undoClick(downTo count: Int) {
        guard undoStack.count > count else { return }
        let censors = undoStack[count...].compactMap { entry -> Annotation? in
            guard case .added(let annotation) = entry, annotation.isCensor, annotation.groupID != nil else { return nil }
            return annotation
        }
        while undoStack.count > count { undo() }
        if !censors.isEmpty { addFoundCensors(censors) }
    }

    // MARK: Waiting

    func makeRedactionGate() -> RedactionGate {
        let gate = RedactionGate()
        let searching = { L("Still searching. The first time this can take a minute. Press Esc to cancel.") }
        gate.onChange = { [weak self] in
            guard let self else { return }
            updateRecognitionIndicator()
            if !redactions.isBusy, overlayErrorMessage == searching() { hideOverlayError() }
        }
        gate.onLongSearch = { [weak self] in
            // Another notice has its time first.
            guard let self, overlayErrorMessage == nil || overlayErrorMessage == searching() else { return }
            showOverlayError(searching(), isError: false)
        }
        return gate
    }

    /// For everything that lets the image leave the canvas: true when `output`
    /// has to wait for a redaction. It then runs by itself, or never.
    func holdForRedactions(_ output: @escaping () -> Void) -> Bool {
        let isHeld = redactions.hold { [weak self] in
            self?.hideOverlayError()
            output()
        }
        guard isHeld else { return false }
        showOverlayError(L("Waiting for the redaction to finish. Press Esc to cancel."), isError: false)
        return true
    }

    /// Ends the searches that are still running. A result on its way is ignored
    /// and an output that waits for it never runs.
    @discardableResult
    func cancelRedactions(notice: String? = nil) -> Bool {
        guard redactions.cancel() else { return false }
        if let notice { showOverlayError(notice, isError: false) }
        return true
    }

    /// Everything that was read from the previous image, or still is being
    /// read, has no place on this one. Overlays are reused, so that includes
    /// the end of a capture.
    func forgetPreviousImage() {
        cancelRedactions(notice: screenshotImage == nil ? nil
            : L("The image changed, so the redaction was stopped. Run it again."))
        // Its text would land on the wrong place, or on the wrong image.
        if isTranslating {
            isTranslating = false
            translateEnabled = false
            rebuildToolbarLayout()
        }
        (toolHandlers[.marker] as? MarkerToolHandler)?.forgetText()
    }
}
