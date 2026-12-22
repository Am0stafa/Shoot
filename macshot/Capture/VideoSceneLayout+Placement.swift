import CoreGraphics

nonisolated extension VideoSceneLayout {
    /// Where a new text, blur or picture starts: its usual place, unless the
    /// canvas or the crop would hide it there. Then the same place in the part
    /// of the recording that shows. A recording can run off an edge, and
    /// nobody finds what was added out there. Where it fills the canvas, the
    /// picture is only a part of it: things start at their usual place there.
    /// - Parameter usual: The usual rect, normalized like a text's, for a
    ///   recording of a pixel size.
    func startingRect(_ usual: (CGSize) -> CGRect) -> CGRect {
        let start = contentNormalized(forScene: .zero), end = contentNormalized(forScene: CGPoint(x: 1, y: 1))
        let canvas = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
        let shown = crop.intersection(canvas), rect = usual(contentSize)
        let isVisible = fill == nil && canvas.contains(rect) && shown.contains(CGPoint(x: rect.midX, y: rect.midY))
        guard !isVisible, !shown.isEmpty else { return rect }
        let within = usual(CGSize(width: contentSize.width * shown.width, height: contentSize.height * shown.height))
        return CGRect(x: shown.minX + within.minX * shown.width, y: shown.minY + within.minY * shown.height,
                      width: within.width * shown.width, height: within.height * shown.height)
    }
}
