import CoreGraphics
import Foundation

/// A cover for the pictures along the timeline: they come straight from the
/// recording, not out of the compositor.
@MainActor
struct PictureCover {
    let times: CoverTimes
    /// What it hides at a moment of the recording, normalized with a top-left origin.
    let place: (Double) -> CGRect

    /// Everything this hides in a picture taken at `time`. Nil when it hides nothing
    /// then. A cover that fades in counts from its first moment.
    func hides(at time: Double) -> CGRect? {
        guard time.isFinite, times.end > times.start, time >= times.start - VideoCensorPath.margin,
              time <= times.end + VideoCensorPath.margin else { return nil }
        return place(min(max(time, times.start), times.end))
    }

    /// Paints over what is hidden in a small picture of the recording, drawn in
    /// `rect` of a context whose y grows downwards. In black whatever the
    /// style: a blur of a picture this small would hide too little.
    /// - Parameters:
    ///   - shown: The moment of the frame that is on the picture.
    ///   - time: The moment it stands for. The frame may have been on screen
    ///     since long before the cover starts.
    static func paint(_ covers: [PictureCover], over rect: CGRect, shown: Double, for time: Double, in context: CGContext) {
        let hidden = covers.compactMap { $0.hides(at: shown) ?? $0.hides(at: time) }
        guard !hidden.isEmpty else { return }
        context.saveGState()
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for place in hidden {
            // A pixel of the picture is many of the recording.
            context.fill(CGRect(x: rect.minX + place.minX * rect.width, y: rect.minY + place.minY * rect.height,
                                width: place.width * rect.width, height: place.height * rect.height).insetBy(dx: -1.5, dy: -1.5).intersection(rect))
        }
        context.restoreGState()
    }
}
