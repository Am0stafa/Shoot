import AppKit
import CoreMedia

/// What the export panel needs from its editor.
@MainActor
protocol VideoExportPanelOwner: AnyObject {
    var exporter: VideoEditorExporter! { get }
    /// The export that is running, if one is.
    var activeExportJob: MediaExportCoordinator.Job? { get }
    var savedURL: URL? { get }
    /// The preset picked last.
    var exportPresetID: String? { get set }
    func exportSettingsChanged(_ settings: VideoExportSettings)
    /// Gives the canvas the shape of a phone, as the aspect menu does.
    func makeCanvasVertical()

    func saveAction()
    func saveAsAction()
    func copyAction()
    func revealAction()
    #if !OFFLINE
    func uploadAction()
    #endif
}

/// Popover with what an export writes and what to do with it. Only the rows
/// that mean something for the format are there. While an export runs, its
/// progress takes the place of the form.
final class VideoExportPanel: NSView, NSTextFieldDelegate {
    enum Row: CaseIterable {
        case preset, name, notice, format, formatHint, resolution, canvas, frameRate, gifRate, fileSize, limit, limitHint
        case quality, loop, transparency
    }
    /// What the name field is for.
    private enum Naming: Equatable { case save, rename(id: String) }

    /// As wide as the texts of a language need, and the same for every format:
    /// the controls must not move about.
    static let widths: ClosedRange<CGFloat> = 348...448
    /// Labels get no more than this in any language: the menus need the rest.
    private static let widestLabel: CGFloat = 150
    /// What the menus need for a size, a rate and the like.
    private static let narrowestControls: CGFloat = 190
    static let sizeLimits = [10, 25, 50]
    private static let qualities: [VideoQuality] = [.high, .medium, .low]
    private static let gifRates = [10, 15, 20, 25, 30]

    private weak var owner: VideoExportPanelOwner?
    private(set) var settings: VideoExportSettings
    private let form = NSStackView()
    private let progressView = VideoExportProgressView()
    private let grid = NSGridView()
    private var rows: [Row: NSGridRow] = [:]
    private var labels: [NSTextField] = []

    let presetMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let formatMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let resolutionMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let frameRateMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let fileSizeMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private var quality: InspectorSegmentRow!, gifRate: InspectorSegmentRow!, loop: InspectorSegmentRow!
    private let transparency = NSButton(checkboxWithTitle: L("Transparent"), target: nil, action: nil)
    let nameField = NSTextField(), widthField = NSTextField(), heightField = NSTextField(), limitField = NSTextField()
    private var nameButton: VideoPillButton!, saveButton: VideoPillButton!, revealButton: VideoPillButton!
    /// Everything that starts an export.
    private var exportButtons: [VideoPillButton] = []
    private var buttonRows: [NSStackView] = []
    private let formatHint = VideoExportPanel.note(), noticeText = VideoExportPanel.note()
    let summary = VideoEditorStyle.label("", size: 11.5, color: VideoEditorStyle.textSecondary)
    /// A warning, or why the export can't start.
    let message = VideoExportPanel.note()

    private var naming: Naming?
    /// "Custom…" was picked as the file size, which may well be one of the
    /// sizes the menu has.
    private var typesLimit = false
    /// What is wrong with a number being typed.
    private var inputProblem: String?

    init(settings: VideoExportSettings, owner: VideoExportPanelOwner) {
        self.settings = settings
        self.owner = owner
        super.init(frame: NSRect(x: 0, y: 0, width: Self.widths.lowerBound, height: 300))
        appearance = NSAppearance(named: .darkAqua)
        let content = NSStackView(views: [form, progressView])
        content.orientation = .vertical
        content.spacing = 0
        content.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
            form.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32),
            progressView.widthAnchor.constraint(equalTo: form.widthAnchor),
        ])
        buildForm()
        content.widthAnchor.constraint(equalToConstant: widthForTexts()).isActive = true
        follow(owner.activeExportJob)
        reload()
        setFrameSize(fittingSize)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Building

    private static func note() -> NSTextField {
        let label = VideoEditorStyle.label("", size: 11, color: VideoEditorStyle.textTertiary)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 4
        label.cell?.wraps = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func buildForm() {
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 12
        form.addArrangedSubview(VideoEditorStyle.label(L("Export"), size: 14, weight: .semibold))
        buildRows()
        form.addArrangedSubview(grid)
        let results = NSStackView(views: [summary, message])
        results.orientation = .vertical
        results.alignment = .leading
        results.spacing = 4
        form.addArrangedSubview(results)

        saveButton = VideoPillButton(title: L("Save"), symbol: "square.and.arrow.down", target: self, action: #selector(save))
        saveButton.fill = VideoEditorStyle.accent
        saveButton.textColor = .white
        let saveAs = VideoPillButton(title: L("Save As…"), symbol: nil, target: self, action: #selector(saveAs))
        let copy = VideoPillButton(title: L("Copy"), symbol: "doc.on.doc", target: self, action: #selector(copyVideo))
        exportButtons = [copy, saveAs, saveButton]
        let primary = buttonRow(exportButtons)
        var others: [VideoPillButton] = []
        #if !OFFLINE
        let upload = VideoPillButton(title: L("Upload"), symbol: "icloud.and.arrow.up", target: self, action: #selector(upload))
        exportButtons.append(upload)
        others.append(upload)
        #endif
        revealButton = VideoPillButton(title: L("Show in Finder"), symbol: "folder", target: self, action: #selector(reveal))
        others.append(revealButton)
        let secondary = buttonRow(others)
        for view in [grid, results, primary, secondary, summary, message] as [NSView] {
            view.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        }
    }

    /// Also decides how the buttons share it: equally as long as that fits.
    private func widthForTexts() -> CGFloat {
        // Not `presetMenu`: the user's own names may be of any length.
        let names = NSPopUpButton()
        names.controlSize = presetMenu.controlSize
        names.font = presetMenu.font
        names.addItems(withTitles: [L("Custom")] + VideoExportPresetStore.builtIns.map(\.name))
        let controls = [names, formatMenu, quality.control, gifRate.control, loop.control].map { ceil($0.intrinsicContentSize.width) }
        var needs = [grid.column(at: 0).width + grid.columnSpacing + max(Self.narrowestControls, controls.max() ?? 0)]
        let margins: CGFloat = 32
        for row in buttonRows {
            let widths = row.arrangedSubviews.map { ceil($0.intrinsicContentSize.width) }
            let gaps = row.spacing * CGFloat(widths.count - 1), equal = (widths.max() ?? 0) * CGFloat(widths.count) + gaps
            let fits = equal + margins <= Self.widths.upperBound
            row.distribution = fits ? .fillEqually : .fillProportionally
            needs.append(fits ? equal : widths.reduce(gaps, +))
        }
        return min(max((needs.max() ?? 0) + margins, Self.widths.lowerBound), Self.widths.upperBound)
    }

    private func buttonRow(_ buttons: [VideoPillButton]) -> NSStackView {
        let row = NSStackView(views: buttons)
        row.spacing = 8
        form.addArrangedSubview(row)
        buttonRows.append(row)
        return row
    }

    private func buildRows() {
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.setContentHuggingPriority(.defaultHigh, for: .vertical)
        quality = InspectorSegmentRow(title: nil, labels: [L("High"), L("Medium"), L("Low")], selected: 0) { [weak self] index in
            self?.change { $0.quality = Self.qualities[index] }
        }
        gifRate = InspectorSegmentRow(title: nil, labels: Self.gifRates.map { "\($0)" }, selected: 0) { [weak self] index in
            self?.change { $0.gifFPS = Self.gifRates[index] }
        }
        loop = InspectorSegmentRow(title: nil, labels: [L("Forever"), L("Once"), L("3 times")], selected: 0) { [weak self] index in
            self?.change { $0.gifLoop = GIFLoop.allCases[index] }
        }
        transparency.controlSize = .small
        transparency.font = VideoEditorStyle.font(11)
        transparency.target = self
        transparency.action = #selector(transparencyChanged)

        nameButton = VideoPillButton(title: L("Save"), target: self, action: #selector(commitName))
        let cancel = VideoPillButton(title: L("Cancel"), target: self, action: #selector(cancelNaming))
        nameField.placeholderString = L("Name")
        nameField.setAccessibilityLabel(L("Name"))
        nameField.setContentHuggingPriority(.init(1), for: .horizontal)
        let name = NSStackView(views: [nameField, cancel, nameButton])
        let vertical = VideoPillButton(title: L("Switch to 9:16"), target: self, action: #selector(makeVertical))
        noticeText.textColor = VideoEditorStyle.text
        let notice = NSStackView(views: [noticeText, vertical])
        for row in [name, notice] { row.spacing = 6 }
        for button in [nameButton!, cancel, vertical] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        for (field, label) in [(widthField, L("Width")), (heightField, L("Height")), (limitField, L("File size"))] {
            field.setAccessibilityLabel(label)
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: 58).isActive = true
        }
        for field in [nameField, widthField, heightField, limitField] {
            field.controlSize = .small
            field.font = field === nameField ? VideoEditorStyle.font(11) : VideoEditorStyle.mono(11, .regular)
            field.bezelStyle = .roundedBezel
            field.cell?.isScrollable = true
            field.delegate = self
        }
        func unit(_ text: String) -> NSTextField { VideoEditorStyle.label(text, size: 11, color: VideoEditorStyle.textSecondary) }
        let canvas = NSStackView(views: [widthField, unit("×"), heightField, unit("px")])
        let limit = NSStackView(views: [limitField, unit("MB")])
        for row in [canvas, limit] { row.spacing = 5 }

        add(.preset, L("Preset"), presetMenu, #selector(presetPicked))
        add(.name, nil, name)
        add(.notice, nil, notice)
        add(.format, L("Format"), formatMenu, #selector(formatPicked))
        add(.formatHint, nil, formatHint)
        add(.resolution, L("Resolution"), resolutionMenu, #selector(resolutionPicked))
        add(.canvas, nil, canvas, fills: false)
        add(.frameRate, L("Frame rate"), frameRateMenu, #selector(frameRatePicked))
        add(.gifRate, L("Frame rate"), gifRate)
        add(.fileSize, L("File size"), fileSizeMenu, #selector(fileSizePicked))
        add(.limit, nil, limit, fills: false)
        let limitHint = Self.note()
        limitHint.stringValue = L("Gives up quality first, then frame rate and resolution, until the file fits.")
        add(.limitHint, nil, limitHint)
        add(.quality, L("Quality"), quality)
        add(.loop, L("GIF Plays"), loop)
        add(.transparency, L("Background"), transparency, fills: false)
        grid.column(at: 1).xPlacement = .fill
        // One width for every format, or the controls would move about.
        grid.column(at: 0).width = min(Self.widestLabel, labels.map { ceil($0.intrinsicContentSize.width) }.max() ?? 0)
        // Notes belong to the row above them.
        for row in [Row.formatHint, .limitHint] { rows[row]?.topPadding = -3 }
        for row in [Row.name, .notice] { rows[row]?.mergeCells(in: NSRange(location: 0, length: 2)) }
        VideoExportFormat.available.forEach { formatMenu.addItem(withTitle: $0.title) }
    }

    private func add(_ row: Row, _ title: String?, _ view: NSView, _ action: Selector? = nil, fills: Bool = true) {
        if let menu = view as? NSPopUpButton {
            menu.controlSize = .small
            menu.font = VideoEditorStyle.font(11)
            menu.target = self
            menu.action = action
            menu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        if let title {
            let control: NSView = (view as? InspectorSegmentRow)?.control ?? view
            control.setAccessibilityLabel(title)
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        let merged = title == nil && [Row.name, .notice].contains(row)
        let label = title.map { VideoEditorStyle.label($0, size: 12) }
        if let label {
            label.toolTip = title
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            labels.append(label)
        }
        let gridRow = grid.addRow(with: merged ? [view, NSGridCell.emptyContentView] : [label ?? NSGridCell.emptyContentView, view])
        gridRow.yPlacement = .center
        if !fills { gridRow.cell(at: 1).xPlacement = .leading }
        if merged { gridRow.cell(at: 0).xPlacement = .fill }
        rows[row] = gridRow
    }

    // MARK: Showing the settings

    /// Which rows mean something now.
    static func visibleRows(for settings: VideoExportSettings) -> Set<Row> {
        var rows: Set<Row> = [.preset, .format, .formatHint]
        if settings.format.hasPicture { rows.insert(.resolution) }
        switch settings.format {
        case .mp4, .hevc:
            rows.formUnion([.frameRate, .fileSize])
            // A size limit decides the quality.
            rows.insert(settings.sizeLimit == nil ? .quality : .limitHint)
        case .prores422: rows.insert(.frameRate)
        case .prores4444: rows.formUnion([.frameRate, .transparency])
        case .gif: rows.formUnion([.gifRate, .loop])
        case .audio: break
        }
        if settings.format.hasPicture, case .exact = settings.resolution { rows.insert(.canvas) }
        return rows
    }

    /// Changes settings from a control. A preset is only what it says, so
    /// afterwards the menu shows another one or none.
    private func change(_ edit: (inout VideoExportSettings) -> Void) {
        var next = settings
        edit(&next)
        if next != settings {
            settings = next
            owner?.exportSettingsChanged(next)
        }
        reload()
    }

    /// Shows the settings on this canvas. That never rewrites them: a 2560
    /// choice shown as Original on a small take still means 2560 on a large one.
    func reload() {
        guard let exporter = owner?.exporter else { return }
        let preset = VideoExportPresetStore.preset(for: settings, picked: owner?.exportPresetID)
        fillPresets(selected: preset)
        formatMenu.selectItem(at: VideoExportFormat.available.firstIndex(of: settings.format) ?? 0)
        formatHint.stringValue = settings.format.hint
        fillResolutions(exporter)
        fillFrameRates(exporter)
        fillFileSizes()
        quality.control.selectedSegment = Self.qualities.firstIndex(of: settings.quality) ?? 0
        gifRate.control.selectedSegment = Self.gifRates.firstIndex(of: settings.gifFPS) ?? -1
        loop.control.selectedSegment = GIFLoop.allCases.firstIndex(of: settings.gifLoop) ?? 0
        transparency.state = settings.transparentBackground ? .on : .off

        var visible = Self.visibleRows(for: settings)
        if visible.contains(.fileSize), isLimitTyped { visible.insert(.limit) }
        if naming != nil { visible.insert(.name) }
        if preset?.isVertical == true, let canvas = exporter.outputSize(settings), canvas.width >= canvas.height {
            noticeText.stringValue = L("This video isn't vertical.")
            visible.insert(.notice)
        }
        for (row, view) in rows { view.isHidden = !visible.contains(row) }

        let forecast = exporter.forecast(settings)
        summary.stringValue = forecast.summary
        let problem = inputProblem ?? forecast.problem, nameProblem = showNameProblem()
        message.stringValue = nameProblem ?? problem ?? forecast.warning ?? ""
        message.isHidden = message.stringValue.isEmpty
        message.textColor = nameProblem ?? problem == nil ? VideoEditorStyle.text : Self.problemColor
        exportButtons.forEach { $0.isEnabled = problem == nil }
        revealButton.isHidden = owner?.savedURL == nil
        fit()
    }

    private static let problemColor = NSColor(srgbRed: 1, green: 0.5, blue: 0.5, alpha: 1)

    /// Follows the rows that are there now.
    private func fit() {
        layoutSubtreeIfNeeded()
        let size = fittingSize
        guard size != frame.size else { return }
        setFrameSize(size)
        PopoverHelper.resize(self, to: size)
    }

    /// Added through the menu: `addItem(withTitle:)` drops equal titles.
    private func item(_ title: String, _ value: Any?, in menu: NSPopUpButton) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = value
        menu.menu?.addItem(item)
    }

    // MARK: Format, size and rate

    @objc private func formatPicked() {
        guard VideoExportFormat.available.indices.contains(formatMenu.indexOfSelectedItem) else { return }
        inputProblem = nil
        change { $0.format = VideoExportFormat.available[formatMenu.indexOfSelectedItem] }
    }

    /// Lists the sizes this canvas offers for the format, each titled with
    /// the exact size an export writes.
    private func fillResolutions(_ exporter: VideoEditorExporter) {
        resolutionMenu.removeAllItems()
        for (choice, size) in exporter.resolutionChoices(for: settings.format) {
            item(VideoExportResolutionMenu.title(for: choice.resolution, size: size), choice.resolution, in: resolutionMenu)
        }
        resolutionMenu.menu?.addItem(.separator())
        item(L("Custom…"), nil, in: resolutionMenu)
        if case .exact(let width, let height) = settings.resolution {
            resolutionMenu.selectItem(at: resolutionMenu.numberOfItems - 1)
            show(width, in: widthField)
            show(height, in: heightField)
        } else {
            let selected = exporter.resolutionChoice(for: settings).resolution
            resolutionMenu.selectItem(at: resolutionMenu.itemArray.firstIndex { $0.representedObject as? VideoExportResolution == selected } ?? 0)
        }
    }

    /// The pop-up sends its action even when the selected row is picked
    /// again; that keeps the intent the row stands for (such as GIF's
    /// on-screen size shown as the 1280 row).
    @objc private func resolutionPicked() {
        guard let exporter = owner?.exporter else { return }
        inputProblem = nil
        if let picked = resolutionMenu.selectedItem?.representedObject as? VideoExportResolution {
            change { $0.resolution = exporter.resolution(afterPicking: picked, in: settings) }
            return
        }
        if case .exact = settings.resolution {} else if let size = exporter.outputSize(settings),
            let custom = VideoExportResolution.custom(Int(size.width), Int(size.height)) {
            change { $0.resolution = custom }
        }
        window?.makeFirstResponder(widthField)
    }

    /// The recording's own rate, then every other one that would change
    /// something.
    private func fillFrameRates(_ exporter: VideoEditorExporter) {
        frameRateMenu.removeAllItems()
        guard settings.format.hasPicture, settings.format != .gif else { return }
        func duration(_ rate: VideoExportFrameRate) -> CMTime {
            var other = settings
            other.frameRate = rate
            return exporter.frameDuration(for: other)
        }
        func title(_ duration: CMTime) -> String {
            String(format: L("%@ fps"), VideoExportForecast.rate(1 / max(duration.seconds, 0.0001)))
        }
        let source = duration(.source)
        item(title(source) + "  (" + L("Original") + ")", VideoExportFrameRate.source, in: frameRateMenu)
        for rate in VideoExportFrameRate.rates.map(VideoExportFrameRate.fixed) where CMTimeCompare(duration(rate), source) != 0 {
            item(title(duration(rate)), rate, in: frameRateMenu)
        }
        let current = duration(settings.frameRate)
        frameRateMenu.selectItem(at: frameRateMenu.itemArray.firstIndex {
            ($0.representedObject as? VideoExportFrameRate).map { CMTimeCompare(duration($0), current) == 0 } ?? false
        } ?? 0)
    }

    @objc private func frameRatePicked() {
        guard let rate = frameRateMenu.selectedItem?.representedObject as? VideoExportFrameRate, let exporter = owner?.exporter else { return }
        change { next in
            // 60 fps shows as the original rate of a 30 fps take. Picking that
            // again still means 60 for the next one.
            var picked = next
            picked.frameRate = rate
            guard CMTimeCompare(exporter.frameDuration(for: picked), exporter.frameDuration(for: next)) != 0 else { return }
            next = picked
        }
    }

    // MARK: File size

    private var isLimitTyped: Bool { typesLimit || settings.sizeLimit.map { !Self.sizeLimits.contains($0) } ?? false }

    private func fillFileSizes() {
        fileSizeMenu.removeAllItems()
        item(L("No limit"), nil, in: fileSizeMenu)
        for limit in Self.sizeLimits {
            item(String(format: L("Under %@"), VideoExportForecast.bytes(Int64(limit) * 1_000_000)), limit, in: fileSizeMenu)
        }
        fileSizeMenu.menu?.addItem(.separator())
        item(L("Custom…"), -1, in: fileSizeMenu)
        if isLimitTyped {
            fileSizeMenu.selectItem(at: fileSizeMenu.numberOfItems - 1)
        } else {
            fileSizeMenu.selectItem(at: fileSizeMenu.itemArray.firstIndex { $0.representedObject as? Int == settings.sizeLimit } ?? 0)
        }
        if let limit = settings.sizeLimit { show(limit, in: limitField) }
    }

    @objc private func fileSizePicked() {
        inputProblem = nil
        let picked = fileSizeMenu.selectedItem?.representedObject as? Int
        typesLimit = picked == -1
        change { $0.sizeLimit = typesLimit ? $0.sizeLimit ?? 100 : picked }
        if typesLimit { window?.makeFirstResponder(limitField) }
    }

    @objc private func transparencyChanged() { change { $0.transparentBackground = transparency.state == .on } }

    // MARK: Typed numbers

    /// Not while it is typed in.
    private func show(_ number: Int, in field: NSTextField) {
        guard field.currentEditor() == nil else { return }
        field.stringValue = String(number)
    }

    /// Reads "1920", and digits of the user's language.
    static func number(in text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let number = Int(text) { return number }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.number(from: text).flatMap { Int(exactly: $0.doubleValue) }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === nameField { reload(); return }
        inputProblem = nil
        if field === limitField {
            if let limit = Self.number(in: field.stringValue), VideoExportSettings.sizeLimits.contains(limit) {
                typesLimit = true
                change { $0.sizeLimit = limit }
                return
            }
            inputProblem = String(format: L("Enter a number from %d to %d."), VideoExportSettings.sizeLimits.lowerBound, VideoExportSettings.sizeLimits.upperBound)
        } else {
            if let width = Self.number(in: widthField.stringValue), let height = Self.number(in: heightField.stringValue),
               let custom = VideoExportResolution.custom(width, height) {
                change { $0.resolution = custom }
                return
            }
            inputProblem = String(format: L("Enter a number from %d to %d."), VideoExportResolution.customSides.lowerBound, VideoExportResolution.customSides.upperBound)
        }
        reload()
    }

    /// A field that is left shows what it stands for.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field !== nameField else { return }
        inputProblem = nil
        // The field is still being edited while this runs.
        DispatchQueue.main.async { [weak self] in self?.reload() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === nameField else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): commitName(); return true
        // Leaves the name, not the panel.
        case #selector(NSResponder.cancelOperation(_:)): cancelNaming(); return true
        default: return false
        }
    }

    // MARK: Presets

    private enum PresetItem { case preset(VideoExportPreset), save, rename(VideoExportPreset), delete(VideoExportPreset) }

    private func fillPresets(selected: VideoExportPreset?) {
        presetMenu.removeAllItems()
        if selected == nil {
            item(L("Custom"), nil, in: presetMenu)
            presetMenu.menu?.addItem(.separator())
        }
        // One from another Mac may need an encoder this one lacks.
        func add(_ presets: [VideoExportPreset]) {
            for preset in presets where VideoExportFormat.available.contains(preset.settings.format) {
                item(preset.name, PresetItem.preset(preset), in: presetMenu)
                if preset.id == selected?.id { presetMenu.select(presetMenu.lastItem) }
            }
        }
        add(VideoExportPresetStore.builtIns)
        let custom = VideoExportPresetStore.custom()
        if !custom.isEmpty { presetMenu.menu?.addItem(.separator()) }
        add(custom)
        presetMenu.menu?.addItem(.separator())
        item(L("Save as Preset…"), PresetItem.save, in: presetMenu)
        if let selected, custom.contains(where: { $0.id == selected.id }) {
            item(String(format: L("Rename “%@”…"), selected.name), PresetItem.rename(selected), in: presetMenu)
            item(String(format: L("Delete “%@”"), selected.name), PresetItem.delete(selected), in: presetMenu)
        }
    }

    @objc private func presetPicked() {
        switch presetMenu.selectedItem?.representedObject as? PresetItem {
        case .preset(let preset):
            naming = nil
            inputProblem = nil
            typesLimit = false
            owner?.exportPresetID = preset.id
            change { $0 = preset.applied(to: $0) }
        case .save: beginNaming(.save, name: "")
        case .rename(let preset): beginNaming(.rename(id: preset.id), name: preset.name)
        case .delete(let preset):
            // What it said stays in the panel, so saving it again undoes this.
            VideoExportPresetStore.delete(id: preset.id)
            naming = nil
            reload()
        case nil: reload()
        }
    }

    private func beginNaming(_ naming: Naming, name: String) {
        self.naming = naming
        nameField.stringValue = name
        reload()
        window?.makeFirstResponder(nameField)
    }

    /// Fits the button beside the name to it, and says why a name can't be used.
    private func showNameProblem() -> String? {
        guard let naming else { return nil }
        var id: String?
        if case .rename(let renamed) = naming { id = renamed }
        let problem = VideoExportPresetStore.problem(withName: nameField.stringValue, for: id)
        // Saving under a name that is in use puts the new settings there.
        let replaces = problem == .taken && naming == .save
        nameButton.title = replaces ? L("Replace") : L("Save")
        nameButton.isEnabled = problem == nil || replaces
        return nameButton.isEnabled || problem == .empty ? nil : L("There is already a preset with this name.")
    }

    @objc private func commitName() {
        guard let naming, nameButton.isEnabled else { return }
        switch naming {
        case .save:
            guard let preset = VideoExportPresetStore.save(settings, named: nameField.stringValue) else { return }
            owner?.exportPresetID = preset.id
        case .rename(let id):
            guard VideoExportPresetStore.rename(id: id, to: nameField.stringValue) else { return }
        }
        cancelNaming()
    }

    @objc private func cancelNaming() {
        naming = nil
        window?.makeFirstResponder(nil)
        reload()
    }

    @objc private func makeVertical() {
        owner?.makeCanvasVertical()
        reload()
    }

    // MARK: Progress

    private func follow(_ job: MediaExportCoordinator.Job?) {
        let job = job.flatMap { $0.isFinished ? nil : $0 }
        form.isHidden = job != nil
        progressView.isHidden = job == nil
        guard let job else { return }
        progressView.show(job)
        job.observe { [weak self, weak job] in
            guard let self, let job else { return }
            guard job.isFinished else { self.progressView.show(job); return }
            // The export's completion runs after this: it says where the file is.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.follow(self.owner?.activeExportJob)
                self.reload()
            }
        }
    }

    // MARK: Actions

    @objc private func save() { owner?.saveAction() }
    @objc private func saveAs() { owner?.saveAsAction() }
    @objc private func copyVideo() { owner?.copyAction() }
    @objc private func reveal() { owner?.revealAction() }
    #if !OFFLINE
    @objc private func upload() { owner?.uploadAction() }
    #endif
}

/// The running export: name, bar, speed, time left and Cancel.
final class VideoExportProgressView: NSStackView {
    private weak var job: MediaExportCoordinator.Job?
    private let title = VideoEditorStyle.label("", size: 13, weight: .semibold)
    let status = VideoEditorStyle.label("", size: 12)
    let pace = VideoEditorStyle.label("", size: 11, color: VideoEditorStyle.textSecondary)
    private let bar = NSProgressIndicator()
    private var cancelButton: VideoPillButton!

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        title.lineBreakMode = .byTruncatingMiddle
        pace.font = VideoEditorStyle.mono(11, .regular)
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 1
        cancelButton = VideoPillButton(title: L("Cancel"), target: self, action: #selector(cancel))
        let footer = NSStackView(views: [pace, NSView(), cancelButton])
        for view in [title, bar, status, footer] as [NSView] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ job: MediaExportCoordinator.Job) {
        self.job = job
        title.stringValue = job.title
        status.stringValue = job.statusText
        pace.stringValue = job.paceText ?? ""
        bar.setAccessibilityLabel(job.status)
        // Finishing the file has no progress of its own.
        let fraction = job.progress ?? 1
        bar.isIndeterminate = fraction >= 1 || job.isCancelling
        if bar.isIndeterminate { bar.startAnimation(nil) } else { bar.doubleValue = fraction }
        cancelButton.isEnabled = job.canCancel
    }

    @objc private func cancel() { job?.cancel() }
}
