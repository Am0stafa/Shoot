import AppKit

/// The cards, with the keys of a list in Finder: arrows select, Return opens,
/// Space shows a preview, Delete asks to move to the Trash.
final class RecordingsGrid: NSCollectionView {
    var onOpen: () -> Void = {}
    var onPreview: () -> Void = {}
    var onDelete: () -> Void = {}
    var onRename: () -> Void = {}
    var menuForSelection: () -> NSMenu? = { nil }

    override func keyDown(with event: NSEvent) {
        // Keys that produce no character are the same on every layout.
        switch event.keyCode {
        case 36, 76: onOpen()
        case 49: onPreview()
        case 51, 117: onDelete()
        case 120: onRename()
        case 53: window?.performClose(nil)
        case 123...126 where selectionIndexPaths.isEmpty && numberOfItems(inSection: 0) > 0:
            selectAlone(IndexPath(item: 0, section: 0))
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2, indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil else { return }
        onOpen()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let place = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        // As in Finder: a click on something selected acts on all of it.
        if !selectionIndexPaths.contains(place) { selectAlone(place) }
        return menuForSelection()
    }

    func selectAlone(_ place: IndexPath) {
        deselectItems(at: selectionIndexPaths)
        selectItems(at: [place], scrollPosition: .nearestHorizontalEdge)
        // Only what the user does is reported by itself.
        delegate?.collectionView?(self, didSelectItemsAt: [place])
    }
}

/// The content of the Recordings window: what there is and how much, a search
/// field, the cards, and what can be done with the selected ones.
final class RecordingsView: NSView, NSSearchFieldDelegate, NSCollectionViewDelegateFlowLayout {
    let grid = RecordingsGrid()
    let searchField = NSSearchField()
    let openButton = RecordingsView.button(L("Open"))
    let trashButton = RecordingsView.button(L("Move to Trash"))
    let joinButton = RecordingsView.button(L("Join into One..."))
    let moreButton = RecordingsView.button("")
    var onSelect: () -> Void = {}
    var onSearch: () -> Void = {}

    private let loader: TakeFactsLoader
    private let summary = NSTextField(labelWithString: "")
    private let selection = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let layout = NSCollectionViewFlowLayout()
    private let scroll = NSScrollView()
    private lazy var source = NSCollectionViewDiffableDataSource<Int, String>(collectionView: grid) { [weak self] grid, place, id in
        let item = grid.makeItem(withIdentifier: RecordingCardItem.identifier, for: place)
        if let item = item as? RecordingCardItem, let take = self?.takes[id] { self?.fill(item, with: take) }
        return item
    }
    private var takes: [String: RecordedTake] = [:]
    private var order: [String] = []

    private static let gap: CGFloat = 14, side: CGFloat = 20, smallestCard: CGFloat = 196
    private static let barHeight: CGFloat = 48

    init(loader: TakeFactsLoader) {
        self.loader = loader
        super.init(frame: NSRect(x: 0, y: 0, width: 880, height: 600))
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ title: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.bezelStyle = .rounded
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    private func build() {
        layout.minimumInteritemSpacing = Self.gap
        layout.minimumLineSpacing = Self.gap
        layout.sectionInset = NSEdgeInsets(top: 4, left: Self.side, bottom: Self.side, right: Self.side)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.backgroundColors = [.clear]
        grid.register(RecordingCardItem.self, forItemWithIdentifier: RecordingCardItem.identifier)
        grid.delegate = self
        grid.setAccessibilityLabel(L("Recordings"))
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false

        summary.font = .systemFont(ofSize: 13, weight: .medium)
        selection.font = .systemFont(ofSize: 11)
        selection.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 14, weight: .medium)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.isHidden = true
        for label in [summary, selection] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        searchField.placeholderString = L("Search by name or date")
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        // Its clear button is no typing.
        (searchField.target, searchField.action) = (self, #selector(searched))
        searchField.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        moreButton.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: L("More actions"))
        moreButton.imagePosition = .imageOnly
        moreButton.setAccessibilityLabel(L("More actions"))
        moreButton.toolTip = L("More actions")

        let top = NSStackView(views: [summary, searchField]), bottom = NSStackView(views: [selection, moreButton, joinButton, trashButton, openButton])
        let line = NSBox()
        line.boxType = .separator
        for view in [top, bottom, scroll, message, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        bottom.setCustomSpacing(12, after: selection)
        let searchWidth = searchField.widthAnchor.constraint(equalToConstant: 230)
        searchWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor), top.heightAnchor.constraint(equalToConstant: Self.barHeight),
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.side),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.side),
            searchWidth, searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor), scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottom.topAnchor), line.heightAnchor.constraint(equalToConstant: 1),
            bottom.bottomAnchor.constraint(equalTo: bottomAnchor), bottom.heightAnchor.constraint(equalToConstant: Self.barHeight),
            bottom.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.side),
            bottom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.side),
            message.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * Self.side),
        ])
        _ = source
    }

    /// The width the buttons need, with enough left for "12 selected  ·  1:05".
    var smallestWidth: CGFloat {
        [moreButton, joinButton, trashButton, openButton].reduce(2 * Self.side + 120) { $0 + $1.fittingSize.width + 8 }
    }

    // MARK: Showing takes

    /// Shows `takes` in their order. The selection stays with the takes that
    /// are still there.
    func show(_ shown: [RecordedTake], summary: String, message: String?, animated: Bool) {
        let changed = Set(shown.filter { takes[$0.id] != $0 }.map(\.id))
        takes = Dictionary(shown.map { ($0.id, $0) }) { first, _ in first }
        self.summary.stringValue = summary
        self.message.stringValue = message ?? ""
        self.message.isHidden = message == nil
        if order != shown.map(\.id) {
            let selected = selectedIDs, wasEmpty = order.isEmpty
            order = shown.map(\.id)
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(order)
            source.apply(snapshot, animatingDifferences: animated && !wasEmpty && window?.isVisible == true
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            select(selected)
        }
        for item in grid.visibleItems() {
            guard let item = item as? RecordingCardItem, let id = item.card.take?.id, changed.contains(id), let take = takes[id] else { continue }
            fill(item, with: take)
        }
    }

    /// Shows every card anew: "Today" is over, or the user chose another accent
    /// color.
    func redraw() {
        for case let item as RecordingCardItem in grid.visibleItems() {
            if let take = item.card.take { fill(item, with: take) }
            item.card.needsDisplay = true
        }
    }

    private func fill(_ item: RecordingCardItem, with take: RecordedTake) {
        loader.cancel(item.request)
        item.request = nil
        item.card.show(take, facts: loader.facts(of: take), movieFailed: loader.hasFailed(take))
        item.card.onPress = { [weak self, weak item] in
            guard let self, let item, let place = self.grid.indexPath(for: item) else { return }
            self.grid.selectAlone(place)
            self.grid.onOpen()
        }
        // Asked for even when the numbers are known: the picture may be gone.
        item.request = loader.load(take) { [weak self, weak item] facts in
            guard let self, let item, item.card.take == take else { return }
            item.card.show(take, facts: facts, movieFailed: self.loader.hasFailed(take))
            self.onSelect()
        }
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        guard let item = item as? RecordingCardItem else { return }
        loader.cancel(item.request)
        item.request = nil
    }

    func setSelectionText(_ text: String) { selection.stringValue = text }

    /// How many takes are listed.
    var count: Int { order.count }
    var summaryText: String { summary.stringValue }
    var messageText: String? { message.isHidden ? nil : message.stringValue }

    // MARK: Selection

    var selectedIDs: [String] { grid.selectionIndexPaths.map(\.item).sorted().compactMap { order.indices.contains($0) ? order[$0] : nil } }

    func select(_ ids: [String], scrolls: Bool = false) {
        let places = Set(ids.compactMap { id in order.firstIndex(of: id).map { IndexPath(item: $0, section: 0) } })
        if places != grid.selectionIndexPaths {
            grid.deselectItems(at: grid.selectionIndexPaths.subtracting(places))
            grid.selectItems(at: places, scrollPosition: [])
        }
        if scrolls, !places.isEmpty { grid.scrollToItems(at: places, scrollPosition: .nearestHorizontalEdge) }
        onSelect()
    }

    /// On screen, for the zoom of a preview.
    func frameOnScreen(of id: String) -> NSRect? {
        guard let window, let index = order.firstIndex(of: id), let view = grid.item(at: index)?.view else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { onSelect() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { onSelect() }

    // MARK: Layout

    /// As many cards side by side as fit, together as wide as the window.
    static func cardWidth(inWidth width: CGFloat) -> CGFloat {
        let room = max(smallestCard, width - 2 * side)
        let columns = max(1, ((room + gap) / (smallestCard + gap)).rounded(.down))
        return ((room - (columns - 1) * gap) / columns).rounded(.down)
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
        let width = Self.cardWidth(inWidth: scroll.contentSize.width)
        return NSSize(width: width, height: RecordingCardView.height(forWidth: width))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layout.invalidateLayout()
    }

    // MARK: Search

    func controlTextDidChange(_ notification: Notification) { onSearch() }

    @objc private func searched() { onSearch() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
            // On to what was found.
            guard !order.isEmpty else { return false }
            window?.makeFirstResponder(grid)
            if selectedIDs.isEmpty { grid.selectAlone(IndexPath(item: 0, section: 0)) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // The first Escape clears the search, the next one closes.
            guard searchField.stringValue.isEmpty else {
                searchField.stringValue = ""
                onSearch()
                return true
            }
            window?.performClose(nil)
            return true
        default: return false
        }
    }
}
