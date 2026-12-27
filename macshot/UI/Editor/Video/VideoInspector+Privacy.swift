import AppKit

/// Finding private text in the recording, and choosing what of it to hide.
extension VideoInspectorView {

    /// How many entries of a kind there are at first, and how many more each click brings.
    private static let entriesAtFirst = 12, moreEntries = 40

    func buildPrivacyPanel() {
        let search = document.privacySearch
        if search.isSearching {
            addSearchProgress(of: search)
        } else if let results = search.results {
            add(results, of: search)
        } else {
            add(note(L("Finds e-mail addresses, card numbers, passwords, keys and other private text in the recording. You then choose what to hide."), symbol: "hand.raised"))
            addSearchButton(L("Find Private Information"), primary: true)
            addLimits()
        }
        addCoversOfSearches(search)
    }

    /// The search has begun or ended, or there is another list.
    func privacySearchChanged() {
        if document.selection == nil, section == .privacy { rebuildWhenFree() }
    }

    // MARK: Searching

    private func addSearchButton(_ title: String, primary: Bool) {
        let row = NSStackView()
        row.orientation = .horizontal
        let kinds = VideoPillButton(title: "", chevron: true, target: nil, action: nil)
        kinds.heightAnchor.constraint(equalToConstant: 26).isActive = true
        for view in [VideoEditorStyle.label(L("Look for"), size: 12), NSView(), kinds] { row.addArrangedSubview(view) }
        let search = actionButton(title, symbol: "magnifyingglass", primary: primary) { [weak self] in self?.document.privacySearch.start() }
        let update = { [weak kinds, weak search] in
            let count = RedactionPreferences.enabledKinds.count
            kinds?.title = String(format: L("%1$d of %2$d kinds of text"), count, SensitiveTextDetector.Kind.allCases.count)
            search?.isEnabled = count > 0
        }
        update()
        let open = ClosureTarget { [weak kinds] in
            guard let kinds, !PopoverHelper.toggleClosedIfOpen() else { return }
            let list = RedactTypeMenu.list(onChange: update)
            PopoverHelper.show(list, size: list.frame.size, relativeTo: kinds.bounds, of: kinds, preferredEdge: .maxY)
        }
        (kinds.target, kinds.action) = (open, #selector(ClosureTarget.run(_:)))
        objc_setAssociatedObject(kinds, &ClosureTarget.key, open, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        add(InspectorCard([row]), search)
    }

    private func addSearchProgress(of search: VideoPrivacySearch) {
        let row = VideoJobProgressView(search.progress.text, progress: search.progress.share) { [weak search] in search?.cancel() }
        refreshers.append { [weak row, weak search] in
            if let search { row?.show(search.progress.text, progress: search.progress.share) }
        }
        add(InspectorCard([row]))
        add(note(L("You can go on editing. A video that you save or copy meanwhile waits for the search.")))
    }

    private func addLimits() {
        add(note(L("Small, blurred or cut-off text can be missed, so watch the video before you share it. Captions, keystrokes, the camera and added clips aren't searched.")))
    }

    // MARK: Results

    private func add(_ results: VideoPrivacySearch.Results, of search: VideoPrivacySearch) {
        if !results.isComplete { addUnread(results) }
        guard !results.entries.isEmpty else {
            // What nobody could read may be private all the same.
            if results.isComplete { add(note(L("No private information was found."), symbol: "checkmark.circle")) }
            addSearchButton(L("Search Again"), primary: !results.isComplete)
            addLimits()
            return
        }
        let styles: [VideoCensorSegment.Style] = [.blur, .pixelate, .solid]
        let style = InspectorSegmentRow(title: L("Style"), labels: [L("Blur"), L("Pixelate"), L("Solid")], selected: styles.firstIndex(of: search.style) ?? 2) { [weak self, weak search] index in
            search?.style = styles[index]
            self?.rebuildSoon()
        }
        let hide = actionButton("", symbol: "eye.slash", primary: true) { [weak search] in search?.hide() }
        let summary = note(""), text = summary.subviews.lazy.compactMap { $0 as? NSTextField }.first
        let warning = search.style == .solid ? nil
            : note(L("Use Solid to hide sensitive information: blur and pixelation can sometimes be reversed."), symbol: "exclamationmark.triangle")
        add(summary, style)
        if let warning { add(warning) }
        add(hide)

        var updates: [(Set<UUID>) -> Void] = []
        // Every row says what is chosen, wherever that was clicked.
        let choose: (Bool, Set<UUID>) -> Void = { [weak self, weak search] isChosen, ids in
            search?.choose(isChosen, ids)
            self?.refreshLiveValues()
            self?.controller?.stage.overlay.needsDisplay = true
        }
        for kind in results.kinds {
            let entries = results.entries(of: kind), shown = min(entries.count, search.shownEntries[kind] ?? Self.entriesAtFirst)
            let (list, update) = listOfFindings(kind, Array(entries.prefix(shown)), all: entries.map(\.id), choose: choose)
            updates.append(update)
            add(list)
            if shown < entries.count {
                add(actionButton(String(format: L("Show %d More"), min(Self.moreEntries, entries.count - shown)), symbol: "chevron.down") { [weak self, weak search] in
                    search?.shownEntries[kind] = shown + Self.moreEntries
                    self?.rebuildInPlace()
                })
            }
        }
        var seen: (UInt64, Int)?
        let refresh = { [weak self, weak search, weak hide, weak style, weak warning] in
            guard let self, let search, let results = search.results, seen.map({ $0 != (self.document.revision, search.version) }) ?? true else { return }
            seen = (self.document.revision, search.version)
            let hidden = search.hidden, chosen = search.chosen.count
            updates.forEach { $0(hidden) }
            hide?.title = chosen > 0 ? String(format: L("Hide Selected (%d)"), chosen) : L("Hide Selected")
            hide?.isEnabled = chosen > 0
            let isDone = hidden.count == results.entries.count
            for view in [hide, style, warning] as [NSView?] { view?.isHidden = isDone }
            text?.stringValue = isDone ? L("Everything that was found is hidden.")
                : hidden.isEmpty ? String(format: L("Found: %d. Nothing is hidden yet. Choose what to hide."), results.entries.count)
                : String(format: L("Found: %1$d. Hidden: %2$d."), results.entries.count, hidden.count)
        }
        refreshers.append(refresh)
        refresh()

        addSearchButton(L("Search Again"), primary: false)
        add(actionButton(L("Clear List"), symbol: "xmark") { [weak search] in search?.clear() })
        addLimits()
    }

    /// Nobody may take the rest for clean.
    private func addUnread(_ results: VideoPrivacySearch.Results) {
        let places = results.unread, text: String
        if let first = places.first, places.count == 1 {
            text = String(format: L("The text on screen couldn't be read from %1$@ to %2$@, so private information there is missing from the list. Look at it yourself."),
                          finishedTime(first.lowerBound), finishedTime(first.upperBound))
        } else {
            text = String(format: L("The text on screen couldn't be read in %d places, so private information there is missing from the list. Look at them yourself."), places.count)
        }
        add(note(text, symbol: "exclamationmark.triangle"))
        if results.isReaderFailing { add(note(L("Text recognition doesn't work at the moment. Search again later, or restart your Mac."))) }
        if !places.isEmpty { add(actionButton(L("Show Me"), symbol: "arrow.right.to.line") { [weak self] in self?.controller?.showUnreadPlace() }) }
    }

    private func finishedTime(_ time: Double) -> String { VideoTransportBar.format(VideoOutputClock.time(forSource: time, in: finishedPieces)) }

    private var finishedPieces: [VideoSpeeds.Piece] {
        let project = document.project
        return controller?.playback.finishedPieces ?? VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
    }

    /// The entries of one kind under a heading that stands for all of them, and what
    /// brings them up to date.
    private func listOfFindings(_ kind: SensitiveTextDetector.Kind, _ entries: [VideoPrivacySearch.Entry], all: [UUID],
                                choose: @escaping (Bool, Set<UUID>) -> Void) -> (NSView, (Set<UUID>) -> Void) {
        let search = document.privacySearch
        let count = VideoEditorStyle.label("\(all.count)", size: 11.5, color: VideoEditorStyle.textSecondary)
        count.font = VideoEditorStyle.mono(11.5)
        let heading = VideoChoiceBox(kind.title) { [weak search] in
            // One click chooses all of them, the next one none.
            let open = Set(all).subtracting(search?.hidden ?? []), chosen = Set(search?.chosen.map(\.id) ?? [])
            choose(!open.isSubset(of: chosen), open)
        }
        let top = NSStackView(views: [heading, NSView(), count])
        top.orientation = .horizontal
        top.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        let rows = entries.map { entry in
            VideoFindingRow(entry.finding, choose: { [weak search] in
                let isChosen = search?.results?.entries.first { $0.id == entry.id }?.isChosen == true
                choose(!isChosen, [entry.id])
            }, go: { [weak self] in self?.controller?.showFinding(entry.finding) })
        }
        let list = NSStackView(views: [top] + rows)
        list.orientation = .vertical
        list.spacing = 1
        list.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        list.wantsLayer = true
        list.layer?.backgroundColor = NSColor(white: 1, alpha: 0.045).cgColor
        list.layer?.cornerRadius = 10
        for view in [top] + rows as [NSView] { view.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -8).isActive = true }

        return (list, { [weak self, weak search, weak heading] hidden in
            guard let self, let search else { return }
            let chosen = Set(search.chosen.map(\.id)), pieces = self.finishedPieces, open = Set(all).subtracting(hidden)
            for (row, entry) in zip(rows, entries) {
                row.show(isHidden: hidden.contains(entry.id), isChosen: chosen.contains(entry.id), at: entry.finding.finishedTime(in: pieces))
            }
            let count = open.intersection(chosen).count
            heading?.state = count == 0 ? .off : count == open.count ? .on : .mixed
            heading?.isEnabled = !open.isEmpty
        })
    }

    // MARK: Covers of a search

    private func addCoversOfSearches(_ search: VideoPrivacySearch) {
        let count = search.covers().count
        whenProjectChanges { [weak self, weak search] in
            // One came or went, by Undo or on the timeline.
            if let search, search.covers().count != count { self?.rebuildSoon() }
        }
        guard count > 0 else { return }
        add(InspectorSectionHeader(L("Already hidden")))
        add(note(String(format: L("Covers that a search has added: %d. They are on the timeline, where you can change each of them."), count), symbol: "eye.slash"))
        add(actionButton(L("Remove These Covers"), symbol: "trash") { [weak search] in search?.removeCovers() })
    }

    /// Below the settings of a cover that a search has added.
    func addSearchOfCover(id: UUID) {
        guard let cover = document.project.censors.first(where: { $0.id == id }), let group = cover.group else { return }
        let search = document.privacySearch, count = search.covers(of: group).count
        guard count > 1 else { return }
        add(InspectorSectionHeader(L("Privacy")))
        add(actionButton(String(format: L("Remove All %d Covers of This Search"), count), symbol: "trash") { [weak search] in search?.removeCovers(of: group) })
    }
}

extension PrivateInfoSearch.Progress {
    /// What the panel says meanwhile.
    var text: String {
        if isWaiting { return L("Waiting for text recognition. The first time this can take a minute.") }
        return found > 0 ? String(format: L("Reading what is on screen… Found so far: %d"), found) : L("Reading what is on screen…")
    }
}

/// A checkbox that shows what is chosen and never changes by itself.
final class VideoChoiceBox: NSButton {
    private let handler: ClosureTarget

    init(_ title: String, click: @escaping () -> Void) {
        handler = ClosureTarget(click)
        super.init(frame: .zero)
        setButtonType(.switch)
        allowsMixedState = !title.isEmpty
        controlSize = .small
        attributedTitle = NSAttributedString(string: title, attributes: [.font: VideoEditorStyle.font(12, .medium), .foregroundColor: VideoEditorStyle.textPrimary])
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        // Space and the arrow keys stay the editor's.
        refusesFirstResponder = true
        target = handler
        action = #selector(ClosureTarget.run(_:))
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// One private text of the list: whether to hide it, how it looks and when it is in
/// sight. A click goes there.
final class VideoFindingRow: NSButton {
    private let kind: SensitiveTextDetector.Kind, times: Int
    private let handler: ClosureTarget
    private let box: VideoChoiceBox
    private let hiddenIcon = NSImageView(image: VideoEditorStyle.symbol("eye.slash", size: 11) ?? NSImage())
    private let time = VideoEditorStyle.label("", size: 11), more = VideoEditorStyle.label("", size: 10.5, color: VideoEditorStyle.textSecondary)
    private var hovering = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    static let height: CGFloat = 38, pictureSize = NSSize(width: 128, height: 28)

    init(_ finding: PrivateFinding, choose: @escaping () -> Void, go: @escaping () -> Void) {
        kind = finding.kind
        times = finding.covers.count
        handler = ClosureTarget(go)
        box = VideoChoiceBox("", click: choose)
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        target = handler
        action = #selector(ClosureTarget.run(_:))
        toolTip = L("Show Me")
        translatesAutoresizingMaskIntoConstraints = false

        let picture = NSImageView(image: finding.picture.map { NSImage(cgImage: $0, size: .zero) } ?? NSImage())
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.imageAlignment = .alignCenter
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 4
        picture.layer?.masksToBounds = true
        picture.layer?.backgroundColor = VideoEditorStyle.stage.cgColor
        // What it says belongs to nobody but the one who looks at it.
        picture.setAccessibilityElement(false)
        hiddenIcon.contentTintColor = VideoEditorStyle.textSecondary
        hiddenIcon.toolTip = L("Already hidden")
        time.font = VideoEditorStyle.mono(11)
        let labels = NSStackView(views: times > 1 ? [time, more] : [time])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        more.stringValue = String(format: L("%d times"), times)
        for view in [box, hiddenIcon, picture, labels] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            box.centerYAnchor.constraint(equalTo: centerYAnchor),
            hiddenIcon.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            hiddenIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            picture.centerYAnchor.constraint(equalTo: centerYAnchor),
            picture.widthAnchor.constraint(equalToConstant: Self.pictureSize.width),
            picture.heightAnchor.constraint(equalToConstant: Self.pictureSize.height),
            labels.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 10),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// - Parameter shownAt: Nil when the finished video doesn't show it.
    func show(isHidden: Bool, isChosen: Bool, at shownAt: Double?) {
        box.isHidden = isHidden
        hiddenIcon.isHidden = !isHidden
        box.state = isChosen ? .on : .off
        time.stringValue = shownAt.map(VideoTransportBar.format) ?? "–"
        toolTip = shownAt == nil ? L("Not in the finished video") : L("Show Me")
        let name = "\(kind.title), \(shownAt.map(VideoTransportBar.format) ?? L("Not in the finished video"))"
        setAccessibilityLabel(isHidden ? "\(name), \(L("Already hidden"))" : name)
        box.setAccessibilityLabel(name)
    }

    /// Everything but the checkbox goes there.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === box || hit.isDescendant(of: box) ? box : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        VideoEditorStyle.controlHover.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}
