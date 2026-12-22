import CoreGraphics

/// Where everything in the scroll capture HUD sits.
///
/// The row of buttons keeps its width and its place for the whole capture: a
/// bar that grew with the numbers, or moved to make room for a message, would
/// take the button away from under the pointer.
nonisolated struct ScrollCaptureHUDLayout: Equatable {

    static let rowHeight: CGFloat = 36
    static let buttonHeight: CGFloat = 24
    static let padding: CGFloat = 8
    /// Messages need some room even beside short buttons.
    static let minimumWidth: CGFloat = 320
    static let iconSide: CGFloat = 14

    let size: CGSize
    let info: CGRect
    let undo: CGRect
    let autoScroll: CGRect
    let done: CGRect
    let icon: CGRect?
    let message: CGRect?

    /// - Parameters:
    ///   - infoWidth: room for the longest size the label may show.
    ///   - autoScrollWidth: room for the longer of the button's two titles.
    ///   - messageHeight: how high the message is at a width; nil without one.
    ///   - messageIsOnTop: whether it goes above the buttons, not below them.
    init(infoWidth: CGFloat, autoScrollWidth: CGFloat, doneWidth: CGFloat,
         messageHeight: ((CGFloat) -> CGFloat)?, messageIsOnTop: Bool = false) {
        let pad = Self.padding, height = Self.buttonHeight
        let undoWidth: CGFloat = 28
        let width = max(Self.minimumWidth, pad + infoWidth + pad + undoWidth + 4 + autoScrollWidth + 6 + doneWidth + pad)
        var rowY: CGFloat = 0, total = Self.rowHeight
        if let messageHeight {
            let x = pad + Self.iconSide + 6, room = width - x - pad
            let text = messageHeight(room).rounded(.up)
            total += text + pad
            // AppKit counts from the bottom.
            let y = messageIsOnTop ? Self.rowHeight : pad
            message = CGRect(x: x, y: y, width: room, height: text)
            icon = CGRect(x: pad, y: y + text - Self.iconSide, width: Self.iconSide, height: Self.iconSide)
            if !messageIsOnTop { rowY = text + pad }
        } else {
            message = nil
            icon = nil
        }
        size = CGSize(width: width, height: total)
        let y = rowY + (Self.rowHeight - height) / 2
        done = CGRect(x: width - pad - doneWidth, y: y, width: doneWidth, height: height)
        autoScroll = CGRect(x: done.minX - 6 - autoScrollWidth, y: y, width: autoScrollWidth, height: height)
        undo = CGRect(x: autoScroll.minX - 4 - undoWidth, y: y, width: undoWidth, height: height)
        info = CGRect(x: pad, y: y, width: undo.minX - 2 * pad, height: height)
    }
}
