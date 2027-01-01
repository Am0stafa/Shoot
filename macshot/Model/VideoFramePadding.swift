import CoreGraphics

/// Space around the recording set side by side, instead of one padding for
/// all four. Each value is a fraction of the recording's shorter side, like
/// `VideoFrameStyle.padding`. Below zero the recording runs off that edge.
nonisolated struct VideoFramePadding: Codable, Equatable, Sendable {
    var top: Double
    var left: Double
    var bottom: Double
    var right: Double

    /// Opposite sides at the lower end still leave a fifth of the recording.
    static let range: ClosedRange<Double> = -0.4...0.6
    private static let standard = 0.08

    init(top: Double, left: Double, bottom: Double, right: Double) {
        func valid(_ value: Double) -> Double { VideoProjectLimits.clamp(value, Self.range, Self.standard) }
        self.top = valid(top)
        self.left = valid(left)
        self.bottom = valid(bottom)
        self.right = valid(right)
    }

    /// The same space on every side: where the sides start when they are
    /// first set one by one.
    init(all value: Double) { self.init(top: value, left: value, bottom: value, right: value) }

    private enum CodingKeys: String, CodingKey { case top, left, bottom, right }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(top: c.decode(.top, or: Self.standard), left: c.decode(.left, or: Self.standard),
                  bottom: c.decode(.bottom, or: Self.standard), right: c.decode(.right, or: Self.standard))
    }

    // MARK: Placement

    /// Where the recording sits on a canvas that has these sides.
    struct Placement: Equatable, Sendable {
        /// Unrounded canvas size and the recording's place on it.
        var canvas: CGSize
        var video: CGRect
        /// The left and the top side's part of any space added along their
        /// axis; nil when the recording touches or runs off both edges.
        var leftShare: CGFloat?
        var topShare: CGFloat?
        /// Some edge has no space between it and the recording.
        var touchesEdge: Bool

        /// The recording's place on an output whose even pixel size is a
        /// hair off the canvas. The difference goes where added space goes,
        /// so an edge the recording touches never shows a line of
        /// background; without room on either side it is stretched instead.
        func videoRect(in output: CGSize) -> CGRect {
            let scale = min(output.width / canvas.width, output.height / canvas.height)
            func fitted(_ start: CGFloat, _ length: CGFloat, _ canvas: CGFloat, _ output: CGFloat,
                        _ share: CGFloat?) -> (start: CGFloat, length: CGFloat) {
                guard let share else { return (start * output / canvas, length * output / canvas) }
                return (start * scale + (output - canvas * scale) * share, length * scale)
            }
            let x = fitted(video.minX, video.width, canvas.width, output.width, leftShare)
            let y = fitted(video.minY, video.height, canvas.height, output.height, topShare)
            return CGRect(x: x.start, y: y.start, width: x.length, height: y.length)
        }
    }

    /// A fixed aspect `ratio` only ever adds space, and gives it to the
    /// sides that have some, in proportion: an edge the recording touches or
    /// runs off stays that way.
    func placement(video: CGSize, ratio: CGFloat?) -> Placement {
        let short = min(video.width, video.height)
        let l = CGFloat(left) * short, r = CGFloat(right) * short
        let t = CGFloat(top) * short, b = CGFloat(bottom) * short
        func share(_ leading: CGFloat, _ trailing: CGFloat) -> CGFloat? {
            let a = max(0, leading), b = max(0, trailing)
            return a + b > 0 ? a / (a + b) : nil
        }
        let leftShare = share(l, r), topShare = share(t, b)
        var w = video.width + l + r, h = video.height + t + b
        var x = l, y = t
        if let ratio {
            if w / h < ratio {
                x += (h * ratio - w) * (leftShare ?? 0.5)
                w = h * ratio
            } else {
                y += (w / ratio - h) * (topShare ?? 0.5)
                h = w / ratio
            }
        }
        return Placement(canvas: CGSize(width: w, height: h),
                         video: CGRect(x: x, y: y, width: video.width, height: video.height),
                         leftShare: leftShare, topShare: topShare, touchesEdge: min(l, r, t, b) <= 0)
    }
}
