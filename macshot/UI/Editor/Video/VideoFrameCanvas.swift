import Cocoa

/// The canvas of Annotate Frame. It offers what a drawing in the video can
/// hold, and nothing else of the screenshot editor.
///
/// The video shows the drawing over its own picture, at the size of the frame it
/// was drawn on. So this frame stays as it is: whatever changes how it looks
/// (Adjust, Beautify, Invert Colors) or moves it under the drawing (Crop, a
/// canvas that grows) would show here what the video never gets.
final class VideoFrameCanvas: EditorView {

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Remembered from the last screenshot; the video has none of it.
        beautifyEnabled = false
        effectsPreset = .none
        effectsBrightness = 0
        effectsContrast = 1
        effectsSaturation = 1
        effectsSharpness = 0
        // The tool used last may be one that has no button here.
        if !offers(.tool(currentTool)) { currentTool = .arrow }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func offers(_ action: ToolbarButtonAction) -> Bool {
        switch action {
        // Pixels that Move Area moved would stay while the video plays on.
        case .tool(.crop), .tool(.translateOverlay), .tool(.moveArea): return false
        case .tool, .loupe, .color, .sizeDisplay, .undo, .redo, .autoRedact: return true
        default: return false
        }
    }

    /// There is nothing behind the video that could show through.
    override func offers(_ mode: CensorMode) -> Bool { mode != .transparent }

    override var canvasGrows: Bool { false }

    /// In the middle of the frame, no larger than it.
    override func placeForAddedImage(of size: NSSize) -> NSRect {
        let factor = min(1, selectionRect.width / size.width, selectionRect.height / size.height)
        let width = size.width * factor, height = size.height * factor
        return NSRect(x: selectionRect.midX - width / 2, y: selectionRect.midY - height / 2, width: width, height: height)
    }
}
