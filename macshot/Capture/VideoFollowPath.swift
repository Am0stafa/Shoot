import CoreGraphics
import Foundation

/// Where the window of a recording that fills the canvas is at every moment.
/// Built once per change of what it depends on and read per frame. It is a pure
/// function of the source time, so scrubbing, playback and every export show
/// the same window; while the edit holds the recording, it stands still too.
///
/// What is stored is the middle of what shows. At its own size the window has
/// it in its middle. When the camera zooms in, it can get closer to the
/// recording's edge than that: a zoom and the window follow the pointer as one
/// movement.
nonisolated struct VideoFollowPath: Sendable {
    /// Samples at equal distances: a part of the recording that plays at one
    /// speed.
    struct Span: Equatable, Sendable {
        /// Source seconds.
        let start: Double
        let interval: Double
        /// Its first sample in `xs` and `ys`.
        let first: Int
        let count: Int
        /// The first moment of what plays without a jump up to here.
        let since: Double
        var end: Double { start + Double(count - 1) * interval }
    }

    let window: VideoFillWindow
    let spans: [Span]
    /// The middle of what shows, in source pixels.
    let xs: [Float]
    let ys: [Float]
    /// Where the window's corner stays without a pointer to follow.
    let fixedOrigin: CGPoint

    /// A window that doesn't move.
    init(window: VideoFillWindow, at position: CGPoint) {
        self.init(window: window, from: window.origin(at: position))
    }

    /// - Parameter origin: Its top left corner, in source pixels.
    init(window: VideoFillWindow, from origin: CGPoint) {
        self.init(window: window, spans: [], xs: [], ys: [], fixedOrigin: origin)
    }

    init(window: VideoFillWindow, spans: [Span], xs: [Float], ys: [Float], fixedOrigin: CGPoint) {
        self.window = window
        self.spans = spans
        self.xs = xs
        self.ys = ys
        self.fixedOrigin = fixedOrigin
    }

    var isFixed: Bool { spans.isEmpty }

    /// The middle of what shows at `t`, in source pixels. What was cut away
    /// has no place of its own: it is where the picture before it was.
    func middle(at t: Double) -> CGPoint {
        guard let span = span(at: t) else {
            return CGPoint(x: fixedOrigin.x + window.size.width / 2, y: fixedOrigin.y + window.size.height / 2)
        }
        let place = min(Double(span.count - 1), max(0, (t - span.start) / span.interval))
        let i = min(span.count - 1, Int(place)), j = min(span.count - 1, i + 1)
        let w = Float(place - Double(i))
        func between(_ values: [Float]) -> CGFloat {
            let a = values[span.first + i]
            return CGFloat(a + (values[span.first + j] - a) * w)
        }
        return CGPoint(x: between(xs), y: between(ys))
    }

    /// The span that `t` falls into. A time a hair before one is its first
    /// frame's: it went through several clocks on its way here.
    private func span(at t: Double) -> Span? {
        guard !spans.isEmpty, t.isFinite else { return spans.first }
        var low = 0, high = spans.count
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].start <= t + CursorRecording.cutTolerance { low = middle + 1 } else { high = middle }
        }
        return spans[max(0, low - 1)]
    }

    /// `t`, or the first moment that belongs together with the one of `frame`:
    /// what was before a cut is no part of a movement after it.
    func time(_ t: Double, of frame: Double) -> Double {
        guard t < frame, let span = span(at: frame) else { return t }
        return max(t, min(span.since, frame))
    }

    /// The window's top left corner at `t` in source pixels, without a zoom.
    func origin(at t: Double) -> CGPoint {
        window.origin(around: middle(at: t))
    }
}

/// A filled canvas as a camera: the recording lies still where `scene` has it,
/// and the camera is over the part that shows. So everything that is on the
/// recording needs one transform, whether the window moves or a zoom does.
nonisolated struct VideoFillCamera: Sendable {
    let path: VideoFollowPath
    /// `VideoFillWindow.layout`: the window in the middle of its ways.
    let scene: VideoSceneLayout

    /// - Parameters:
    ///   - zoom: How close the camera is. In a window that stays where it is, a
    ///     zoom also says where to look, inside the window.
    ///   - frame: See `CameraPath.state`.
    func state(zoom: CameraState, at t: Double, of frame: Double) -> CameraState {
        let window = path.window, content = window.contentSize, level = max(1, zoom.zoom)
        var middle = path.middle(at: path.time(t, of: frame))
        if path.isFixed {
            let focus = CameraState.clampedFocus(zoom.focus, zoom: level)
            middle = CGPoint(x: path.fixedOrigin.x + focus.x * window.size.width, y: path.fixedOrigin.y + focus.y * window.size.height)
        }
        // Whatever the zoom is, what shows stays inside the recording.
        let half = CGSize(width: window.size.width / 2 / level, height: window.size.height / 2 / level)
        middle.x = min(max(middle.x, CGFloat(window.xs.lowerBound) + half.width),
                       CGFloat(window.xs.upperBound) + window.size.width - half.width)
        middle.y = min(max(middle.y, CGFloat(window.ys.lowerBound) + half.height),
                       CGFloat(window.ys.upperBound) + window.size.height - half.height)
        let place = scene.canvasPoint(forContent: CGPoint(x: middle.x / content.width, y: middle.y / content.height))
        let video = scene.videoRect
        return CameraState(zoom: level, focus: CGPoint(x: place.x / scene.canvasSize.width, y: place.y / scene.canvasSize.height),
                           placement: CGAffineTransform(a: level, b: 0, c: 0, d: level, tx: Self.whole(video.midX - place.x * level),
                                                        ty: Self.whole(video.midY - place.y * level)))
    }

    /// A move by whole pixels up to rounding is one: it leaves the picture as
    /// it was recorded.
    private static func whole(_ value: CGFloat) -> CGFloat {
        abs(value - value.rounded()) < 0.000_1 ? value.rounded() : value
    }
}

/// Builds the window's path from the pointer's. Pure and deterministic.
///
/// The window rests while the pointer stays near the middle of what shows (the
/// dead zone). When the pointer leaves it, the window glides after it and rests
/// again where the pointer stays for a while. It looks a moment ahead, so it is
/// on its way before a click and not after it.
///
/// All of this runs on the edited clock: where the video plays four times as
/// fast, the window still takes its time. Every part that plays without a jump
/// starts with the window settled.
nonisolated enum VideoFollowPathBuilder {
    /// A part of the recording that plays without a jump: between cuts, inside
    /// or outside of the trim, and in one take of a joined recording.
    struct Run: Equatable, Sendable {
        enum Start: Equatable, Sendable {
            /// With the pointer in the middle.
            case fresh
            /// After a cut: where the window was, when the pointer is still
            /// near its middle. Cutting out a pause doesn't move it.
            case cut
            /// Right where the run before it ends, without a jump.
            case goesOn
        }

        struct Piece: Equatable, Sendable {
            /// Source seconds.
            let start: Double
            let end: Double
            /// Source seconds per second of the edited video.
            let rate: Double
        }

        var start: Start
        /// Its parts at one speed each, one right after the other.
        var pieces: [Piece]
    }

    struct Input: Sendable {
        var window: VideoFillWindow
        /// `VideoFrameStyle.windowPosition`: where it is while there is no
        /// pointer.
        var position = CGPoint(x: 0.5, y: 0.5)
        var track: CursorTrack
        var runs: [Run]
        /// How far the pointer may be from the middle before the window moves,
        /// as a fraction of half of what shows.
        var deadZone = 0.45
        var zooms: [CameraPathBuilder.Zoom] = []
        var connectsZooms = true
        /// The range whose end glides back to its start, for a video that loops.
        var loop: ClosedRange<Double>?
    }

    /// Samples a second of the edited video.
    static let sampleRate: Double = 60
    /// How far ahead the window looks, in seconds of the edited video.
    static let lead = 0.3
    /// The window comes to rest where the pointer stays inside the dead zone
    /// for this long.
    static let stay = 1.0

    static func build(_ input: Input) -> VideoFollowPath {
        var simulation = Simulation(input)
        for run in input.runs { simulation.add(run) }
        return VideoFollowPath(window: input.window, spans: simulation.spans, xs: simulation.xs, ys: simulation.ys,
                               fixedOrigin: input.window.origin(at: input.position))
    }

    /// One direction of the movement.
    private struct Axis {
        /// The middle of what shows and its speed, in source pixels and seconds
        /// of the edited video.
        var place = 0.0
        var speed = 0.0
        /// Where it is going, or rests.
        var goal = 0.0
        /// Under way after a pointer that hasn't come to rest yet.
        var isFollowing = false
        /// The window's size and the limits of its corner.
        let window: Double
        let limits: ClosedRange<Double>

        init(window: CGFloat, limits: ClosedRange<Double>) {
            self.window = Double(window)
            self.limits = limits
        }

        /// The nearest middle that has `half` of what shows on each side of it
        /// inside the recording.
        func reachable(_ value: Double, half: Double) -> Double {
            min(max(value, limits.lowerBound + half), limits.upperBound + window - half)
        }

        /// The nearest place that puts the window's edges between whole pixels:
        /// a picture at rest is as sharp as the recording.
        func aligned(_ value: Double) -> Double { (value - window / 2).rounded() + window / 2 }

        mutating func settle(at value: Double, half: Double) {
            goal = value
            place = reachable(aligned(value), half: half)
            speed = 0
            isFollowing = false
        }

        mutating func head(for value: Double) {
            goal = value
            isFollowing = false
        }

        /// Whether the pointer is far enough from the middle for the window to
        /// move. At a limit, where the middle is not where it wants to be, both
        /// count: the pointer comes back without moving the window.
        func leaves(_ p: Double, half: Double, zone: Double) -> Bool {
            min(abs(p - goal), abs(p - reachable(goal, half: half))) > zone
        }

        /// Goes after the pointer once it left the middle, until there is a place
        /// where it stays.
        mutating func follow(_ pointer: [Double], at index: Int, half: Double, zone: Double) {
            let p = pointer[index]
            guard !p.isNaN else { isFollowing = false; return }
            if !isFollowing, leaves(p, half: half, zone: zone) { isFollowing = true }
            guard isFollowing else { return }
            switch Samples.next(pointer, from: index, within: zone) {
            case .stays(let place): goal = place; isFollowing = false
            case .goesOn: goal = p
            case .leaves: isFollowing = false
            }
        }

        mutating func step(half: Double, omega: Double, dt: Double) {
            // Aiming at a place it can reach, it slows down in front of a limit
            // instead of running into it.
            let target = reachable(isFollowing ? goal : aligned(goal), half: half)
            let gap = target - place
            if abs(gap) < 1, abs(speed) < 12 {
                // A spring takes another second for the last pixel, and the
                // picture shimmers all the while.
                place += min(abs(gap), 4 * dt) * (gap < 0 ? -1 : 1)
                speed = 0
            } else {
                (place, speed) = CursorMotion.criticallyDamped(position: place, velocity: speed, target: target, omega: omega, dt: dt)
            }
            let inside = reachable(place, half: half)
            if inside != place { place = inside; speed = 0 }
        }
    }

    /// Every moment a run is sampled at.
    private struct Samples {
        var times: [Double] = []
        /// Seconds of the edited video since the moment before.
        var steps: [Double] = []
        /// The pointer in source pixels; not a number where it isn't on what may
        /// show.
        var xs: [Double] = []
        var ys: [Double] = []

        /// What the pointer does from a moment on.
        enum Next {
            /// It is around a place for a while. Circling around a button is
            /// staying.
            case stays(Double)
            case goesOn
            /// It is about to be somewhere that doesn't show.
            case leaves
        }

        static func next(_ values: [Double], from index: Int, within zone: Double) -> Next {
            let rate = VideoFollowPathBuilder.sampleRate
            let end = min(values.count - 1, index + Int(VideoFollowPathBuilder.stay * rate)), soon = index + Int(0.3 * rate)
            var low = Double.infinity, high = -Double.infinity, last = index, goesOn = false
            for n in index...end {
                let value = values[n]
                if value.isNaN {
                    // On its way out it isn't anywhere long enough to be looked at.
                    if n < soon { return .leaves }
                    break
                }
                low = min(low, value); high = max(high, value)
                goesOn = high - low > 2 * zone
                if goesOn, n >= soon { break }
                last = n
            }
            // A place is where it is most of the time, not on its way there.
            return goesOn ? .goesOn : .stays(values[index...last].sorted()[(last - index) / 2])
        }
    }

    private struct Simulation {
        private(set) var spans: [VideoFollowPath.Span] = []
        private(set) var xs: [Float] = []
        private(set) var ys: [Float] = []
        private let input: Input
        private let chains: [[CameraPathBuilder.Zoom]]
        private let fixed: CGPoint
        private var x: Axis
        private var y: Axis
        /// The window at the start of the range that loops.
        private var home: CGPoint?

        init(_ input: Input) {
            self.input = input
            chains = CameraPathBuilder.chains(of: input.zooms, connect: input.connectsZooms)
            let window = input.window, origin = window.origin(at: input.position)
            fixed = CGPoint(x: origin.x + window.size.width / 2, y: origin.y + window.size.height / 2)
            x = Axis(window: window.size.width, limits: window.xs)
            y = Axis(window: window.size.height, limits: window.ys)
        }

        mutating func add(_ run: Run) {
            let goesOn = run.start == .goesOn && !xs.isEmpty
            let samples = samples(of: run, goesOn: goesOn)
            let last = samples.times.count - 1
            let ahead = Int((VideoFollowPathBuilder.lead * VideoFollowPathBuilder.sampleRate).rounded())
            for n in samples.times.indices {
                let level = max(1, zoom(at: samples.times[n])?.level ?? 1)
                let half = CGSize(width: input.window.size.width / 2 / level, height: input.window.size.height / 2 / level)
                if n == 0, !goesOn {
                    settle(samples, after: run.start, half: half)
                } else {
                    let omega = aim(samples, at: min(last, n + ahead), half: half)
                    x.step(half: Double(half.width), omega: omega, dt: samples.steps[n])
                    y.step(half: Double(half.height), omega: omega, dt: samples.steps[n])
                }
                let place = looped(at: samples.times[n], half: half)
                xs.append(Float(place.x)); ys.append(Float(place.y))
            }
        }

        private mutating func samples(of run: Run, goesOn: Bool) -> Samples {
            var result = Samples()
            for piece in run.pieces where piece.end > piece.start {
                let rate = piece.rate > 0 && piece.rate.isFinite ? piece.rate : 1
                let count = max(1, Int(((piece.end - piece.start) / rate * VideoFollowPathBuilder.sampleRate).rounded()))
                let interval = (piece.end - piece.start) / Double(count)
                // Two pieces share the moment between them.
                let isFirst = result.times.isEmpty
                spans.append(.init(start: piece.start, interval: interval,
                                   first: xs.count + max(0, result.times.count - 1), count: count + 1,
                                   since: goesOn ? spans.last?.since ?? piece.start : result.times.first ?? piece.start))
                for n in (isFirst ? 0 : 1)...count {
                    result.times.append(n == count ? piece.end : piece.start + Double(n) * interval)
                    result.steps.append(n == 0 ? 0 : interval / rate)
                }
            }
            guard let begin = result.times.first, let end = result.times.last else { return result }
            // Its last moment is where the next one starts, and that can be
            // another take.
            let limit = max(begin, end - 2 * CursorRecording.cutTolerance)
            let content = input.window.contentSize, travel = input.window.travel.insetBy(dx: -0.01, dy: -0.01)
            for t in result.times {
                // A pointer that left what may show went to do something else:
                // the window waits for it where it is.
                let p = input.track.position(at: min(t, limit)).flatMap { travel.contains($0) ? $0 : nil }
                result.xs.append(p.map { Double($0.x * content.width) } ?? .nan)
                result.ys.append(p.map { Double($0.y * content.height) } ?? .nan)
            }
            return result
        }

        /// The first frame after a jump.
        private mutating func settle(_ samples: Samples, after start: Run.Start, half: CGSize) {
            let zoom = zoom(at: samples.times[0]).flatMap { $0.zoom.follows ? nil : place(of: $0.zoom) }
            let deadZone = input.deadZone
            func settle(_ axis: inout Axis, half: CGFloat, zoom: CGFloat?, fixed: CGFloat, _ pointer: [Double]) {
                let half = Double(half), zone = half * deadZone
                var goal = start == .cut ? axis.goal : Double(fixed)
                if let zoom {
                    goal = Double(zoom)
                } else if let first = pointer.firstIndex(where: { !$0.isNaN }),
                          start != .cut || axis.leaves(pointer[first], half: half, zone: zone) {
                    if case .stays(let place) = Samples.next(pointer, from: first, within: zone) { goal = place } else { goal = pointer[first] }
                }
                axis.settle(at: goal, half: half)
            }
            settle(&x, half: half.width, zoom: zoom?.x, fixed: fixed.x, samples.xs)
            settle(&y, half: half.height, zoom: zoom?.y, fixed: fixed.y, samples.ys)
        }

        /// Sets where the window goes from what is known a moment ahead.
        /// - Returns: how fast it reacts.
        private mutating func aim(_ samples: Samples, at index: Int, half: CGSize) -> Double {
            if let zoom = zoom(at: samples.times[index])?.zoom, !zoom.follows {
                let place = place(of: zoom)
                x.head(for: Double(place.x))
                y.head(for: Double(place.y))
                return CameraPathBuilder.panOmega
            }
            let width = Double(half.width), height = Double(half.height)
            x.follow(samples.xs, at: index, half: width, zone: width * input.deadZone)
            y.follow(samples.ys, at: index, half: height, zone: height * input.deadZone)
            return CameraPathBuilder.followOmega
        }

        private func place(of zoom: CameraPathBuilder.Zoom) -> CGPoint {
            CGPoint(x: zoom.center.x * input.window.contentSize.width, y: zoom.center.y * input.window.contentSize.height)
        }

        /// The zoom that decides what shows at `t`, and how close it is.
        private func zoom(at t: Double) -> (level: CGFloat, zoom: CameraPathBuilder.Zoom)? {
            var low = 0, high = chains.count
            while low < high {
                let middle = (low + high) / 2
                if chains[middle][0].start <= t { low = middle + 1 } else { high = middle }
            }
            guard low > 0, let last = chains[low - 1].last, t <= last.end else { return nil }
            let chain = chains[low - 1]
            let (level, index, inGap) = CameraPathBuilder.level(at: t, chain: chain)
            return (level, chain[inGap ? min(index + 1, chain.count - 1) : index])
        }

        /// The place at `t`, which goes back to the start at the end of a video
        /// that loops, in step with the pointer (`VideoCursorLayer.position(at:)`).
        private mutating func looped(at t: Double, half: CGSize) -> CGPoint {
            let place = CGPoint(x: x.place, y: y.place)
            guard let loop = input.loop, t >= loop.lowerBound - 0.000_001, t <= loop.upperBound + 0.000_001 else { return place }
            guard let home else { self.home = place; return place }
            let glide = min(0.9, (loop.upperBound - loop.lowerBound) / 3), from = loop.upperBound - glide
            guard glide > 0, t > from else { return place }
            let w = CGFloat(CameraPathBuilder.smootherstep((t - from) / glide))
            if w >= 1 {
                // What comes after the trim goes on from there.
                x.settle(at: Double(home.x), half: Double(half.width))
                y.settle(at: Double(home.y), half: Double(half.height))
                return home
            }
            return CGPoint(x: place.x + (home.x - place.x) * w, y: place.y + (home.y - place.y) * w)
        }
    }
}
