import AppKit

// How a recording is shown on a canvas of another shape: small on a background,
// or filling it, with a window that follows the pointer or stays put.

extension VideoEditorDocument {
    struct FillState: Equatable {
        /// The canvas has another shape than the recording, so there is a choice.
        var isOffered: Bool
        var fills: Bool
        /// The window goes after the pointer; else it stays where it is put.
        var follows: Bool

        /// The window goes around by itself.
        var moves: Bool { fills && follows }

        /// The names of the two ways.
        @MainActor var titles: [String] {
            [L("Fit on background"), follows ? L("Fill and follow pointer") : L("Fill the canvas")]
        }
    }

    var fillState: FillState {
        let crop = VideoProjectLimits.normalizedRect(project.crop), frame = project.look.frame
        let size = CGSize(width: contentSize.width * crop.width, height: contentSize.height * crop.height)
        return FillState(isOffered: frame.canvasRatio(otherThan: size) != nil, fills: fillWindow != nil,
                         follows: frame.followsPointer && hasPointerData)
    }

    /// Texts and added pictures keep their place in the picture (`edit`).
    func setFillsCanvas(_ fills: Bool) {
        edit([.render, .segments]) { $0.look.frame.fillsCanvas = fills }
        rememberLook()
    }
}

extension VideoInspectorView {
    /// The choice, and where the window is while the recording fills the canvas.
    func fillRows() -> [NSView] {
        let document = document, state = document.fillState
        // The canvas's shape, the crop, a look and Undo change it too.
        refreshers.append { [weak self] in
            if document.fillState != state { self?.rebuildSoon() }
        }
        guard state.isOffered else { return [] }
        let choice = InspectorPopupRow(title: L("Recording"), options: state.titles, selected: state.fills ? 1 : 0) {
            document.setFillsCanvas($0 == 1)
        }
        guard state.fills else { return [choice] }
        var rows: [NSView] = [choice]
        if document.hasPointerData {
            rows.append(toggle(L("Follow pointer"), subtitle: L("Texts, captions and the camera keep their place"),
                               get: { document.project.look.frame.followsPointer }) { $0.look.frame.followsPointer = $1 })
        }
        if !state.follows, let window = document.fillWindow, window.movesHorizontally || window.movesVertically {
            // It has room in one direction only.
            let way: WritableKeyPath<CGPoint, CGFloat> = window.movesHorizontally ? \.x : \.y
            rows.append(slider(L("Position"), 0...1, get: { Double(document.project.look.frame.windowPosition[keyPath: way]) },
                               format: { "\(Int(($0 * 100).rounded()))%" }) { p, v in
                // Easy to hit: the middle.
                p.look.frame.windowPosition[keyPath: way] = abs(v - 0.5) < 0.02 ? 0.5 : CGFloat(v)
            })
            rows.append(note(L("Drag the picture on the preview to move it."), symbol: "hand.draw"))
        }
        return rows
    }
}

/// The same choice beside the canvas's shape, where the need for it comes up.
final class VideoFillPopup: NSPopUpButton {
    init() {
        super.init(frame: .zero, pullsDown: false)
        translatesAutoresizingMaskIntoConstraints = false
        controlSize = .regular
        isBordered = false
        font = VideoEditorStyle.font(12.5, .semibold)
        toolTip = L("How the recording is shown on this canvas")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ state: VideoEditorDocument.FillState) {
        isHidden = !state.isOffered
        if itemTitles != state.titles {
            removeAllItems()
            addItems(withTitles: state.titles)
        }
        selectItem(at: state.fills ? 1 : 0)
    }
}
