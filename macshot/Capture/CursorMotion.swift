import Foundation
import CoreGraphics

/// Render-ready pointer motion on the media clock. Built once per settings
/// change (off the main thread for long recordings) and sampled per frame.
/// Every query is a pure function of time, so scrubbing, playback and export
/// produce identical cursor positions.
nonisolated struct CursorTrack: Sendable {
    /// Uniform sampling of the smoothed path. Empty when smoothing is off, in
    /// which case `raw` samples are interpolated directly.
    let start: Double
    let interval: Double
    let xs: [Float]
    let ys: [Float]
    /// Raw samples (always kept: idle detection and click positions use them).
    let rawTimes: [Double]
    let rawXs: [Float]
    let rawYs: [Float]
    /// Start times of movement bursts following an idle period, and the time
    /// of the last movement in each burst. Used for idle hiding.
    let burstStarts: [Double]
    let burstEnds: [Double]
    /// Where the smoothed path gives way to the real pointer around clicks.
    /// Empty without smoothing: the raw path is already exact.
    var clickSnap = CursorClickSnap()
    /// Tells whether two tracks are the same one without comparing them.
    var stamp = UUID()
    /// The takes of a joined recording, each with a track of its own; empty
    /// for an ordinary one.
    var stretches: [Stretch] = []

    var isEmpty: Bool { rawTimes.isEmpty }

    func position(at t: Double) -> CGPoint? {
        if !stretches.isEmpty { return track(at: t)?.position(at: t) }
        if !xs.isEmpty {
            let smoothed = sampled(at: t)
            let w = clickSnap.weight(at: t)
            guard w > 0, let raw = CursorTrack.interpolate(times: rawTimes, xs: rawXs, ys: rawYs, at: t) else {
                return smoothed
            }
            if w >= 1 { return raw }
            let k = CGFloat(w)
            return CGPoint(x: smoothed.x + (raw.x - smoothed.x) * k, y: smoothed.y + (raw.y - smoothed.y) * k)
        }
        return CursorTrack.interpolate(times: rawTimes, xs: rawXs, ys: rawYs, at: t)
    }

    /// The uniformly sampled smoothed path, linearly interpolated.
    private func sampled(at t: Double) -> CGPoint {
        let f = (t - start) / interval
        guard f > 0 else { return CGPoint(x: CGFloat(xs[0]), y: CGFloat(ys[0])) }
        guard f < Double(xs.count - 1) else { return CGPoint(x: CGFloat(xs[xs.count - 1]), y: CGFloat(ys[ys.count - 1])) }
        let i = Int(f)
        let w = Float(f - Double(i))
        return CGPoint(x: CGFloat(xs[i] + (xs[i + 1] - xs[i]) * w), y: CGFloat(ys[i] + (ys[i + 1] - ys[i]) * w))
    }

    static func interpolate(times: [Double], xs: [Float], ys: [Float], at t: Double) -> CGPoint? {
        guard !times.isEmpty else { return nil }
        guard let i = CursorRecording.index(in: times, atOrBefore: t) else {
            return CGPoint(x: CGFloat(xs[0]), y: CGFloat(ys[0]))
        }
        guard i + 1 < times.count else { return CGPoint(x: CGFloat(xs[i]), y: CGFloat(ys[i])) }
        let span = times[i + 1] - times[i]
        let w = span > 0 ? Float((t - times[i]) / span) : 0
        return CGPoint(x: CGFloat(xs[i] + (xs[i + 1] - xs[i]) * w), y: CGFloat(ys[i] + (ys[i + 1] - ys[i]) * w))
    }

    /// Opacity from idle hiding: 1 while moving, fades out `delay` seconds
    /// after the last movement, fades back in when movement resumes.
    func idleOpacity(at t: Double, delay: Double, fadeOut: Double = 0.35, fadeIn: Double = 0.12) -> CGFloat {
        guard !burstStarts.isEmpty else { return 1 }
        guard let i = CursorRecording.index(in: burstStarts, atOrBefore: t) else {
            // Before any movement: visible from the start, then idle-fades.
            return CursorTrack.fade(elapsed: t - (rawTimes.first ?? 0), delay: delay, duration: fadeOut)
        }
        let burstStart = burstStarts[i], burstEnd = burstEnds[i]
        let appear = i == 0 ? 1 : CGFloat(min(1, max(0, (t - burstStart) / fadeIn)))
        guard t > burstEnd else { return appear }
        return min(appear, CursorTrack.fade(elapsed: t - burstEnd, delay: delay, duration: fadeOut))
    }

    private static func fade(elapsed: Double, delay: Double, duration: Double) -> CGFloat {
        guard elapsed > delay else { return 1 }
        return CGFloat(max(0, 1 - (elapsed - delay) / duration))
    }
}

/// Where the drawn pointer must be the recorded one: while a button is down,
/// and easing onto it over `leadIn` seconds before each press. The click
/// ripple, the press and the app's reaction then all happen at the real
/// pointer instead of where a trailing spring had got to. Pure; built with
/// the track.
nonisolated struct CursorClickSnap: Sendable {
    /// A substep this close to a hold boundary counts as inside it.
    static let timeTolerance: Double = 1e-9
    /// Press times, sorted.
    private(set) var pressTimes: [Double] = []
    /// Disjoint, sorted press-to-release intervals. Each ends on the track's
    /// first sample at or after the release; that sample is pinned too, so
    /// the smoothed samples after it start exactly on the real pointer.
    private(set) var holdStarts: [Double] = []
    private(set) var holdEnds: [Double] = []
    private(set) var leadIn: Double = 0

    init() {}

    init(clicks: [CursorRecording.Click], leadIn: Double, gridStart: Double, gridInterval: Double) {
        self.leadIn = leadIn.isFinite ? max(0, leadIn) : 0
        let valid = clicks.filter { $0.time.isFinite }.sorted { $0.time < $1.time }
        pressTimes = valid.map(\.time)
        for click in valid {
            // A press without a recorded release is honored at its instant.
            let up = click.upTime.flatMap { $0.isFinite ? $0 : nil } ?? click.time
            let release = max(click.time, up)
            var end = release
            if gridInterval > 0, gridInterval.isFinite, gridStart.isFinite {
                let steps = ((release - gridStart) / gridInterval - Self.timeTolerance).rounded(.up)
                if steps.isFinite { end = max(release, gridStart + max(0, steps) * gridInterval) }
            }
            if let lastEnd = holdEnds.last, click.time <= lastEnd {
                holdEnds[holdEnds.count - 1] = max(lastEnd, end)
            } else {
                holdStarts.append(click.time)
                holdEnds.append(end)
            }
        }
    }

    var isEmpty: Bool { pressTimes.isEmpty }

    /// How far the drawn pointer is pulled onto the real one at `t`: 1 while
    /// a button is down, rising from 0 over the `leadIn` before a press, and
    /// 0 elsewhere.
    func weight(at t: Double) -> Double {
        guard !pressTimes.isEmpty, t.isFinite else { return 0 }
        if let i = CursorRecording.index(in: holdStarts, atOrBefore: t), t <= holdEnds[i] + Self.timeTolerance {
            return 1
        }
        let next = CursorRecording.index(in: pressTimes, atOrBefore: t).map { $0 + 1 } ?? 0
        guard next < pressTimes.count, leadIn > 0 else { return 0 }
        let ahead = pressTimes[next] - t
        guard ahead < leadIn else { return 0 }
        return CameraPathBuilder.smootherstep(1 - ahead / leadIn)
    }
}

nonisolated enum CursorMotion {
    /// Movement below this (normalized) is jitter, not intent.
    static let movementEpsilon: Float = 0.0008
    /// A gap without movement longer than this starts a new burst.
    static let burstGap: Double = 0.25
    static let outputRate: Double = 120

    /// Angular frequency of the critically damped follower for a smoothing
    /// amount in 0…1. 0 disables smoothing; 1 is a slow, floaty glide.
    static func angularFrequency(forSmoothing amount: Double) -> Double {
        let a = min(1, max(0, amount))
        return 34 - 27 * a
    }

    /// How long before a press the smoothed pointer starts easing onto the
    /// real one. A looser spring trails further behind, so it needs longer to
    /// catch up without darting ahead faster than the hand moved: 0.24 s at
    /// the default smoothing, 0.71 s at the floatiest. (Measured over
    /// minimum-jerk moves that click on arrival: 3/ω peaked at 1.6x the
    /// hand's speed, 5/ω stays under 1.45x.)
    static func clickLeadIn(angularFrequency omega: Double) -> Double {
        max(0.12, 5 / max(omega, 1))
    }

    /// Window of real pointer motion whose average speed carries the smoothed
    /// pointer on after a button is released.
    static let releaseVelocityWindow: Double = 0.05

    static func buildTrack(from recording: CursorRecording, smoothing: Double) -> CursorTrack {
        // Without a cancellation source this always completes.
        buildTrack(from: recording, smoothing: smoothing, isCancelled: { false })!
    }

    /// Returns nil when `isCancelled` reports cancellation (long takes).
    ///
    /// Clicks are honored exactly: the drawn pointer eases onto the recorded
    /// one before each press (`CursorClickSnap`), and while a button is held
    /// the spring is pinned to it, so drags follow the real path and the
    /// glide resumes from where the button came up instead of jumping back
    /// to a spring that kept trailing behind.
    static func buildTrack(from recording: CursorRecording, smoothing: Double,
                           isCancelled: () -> Bool) -> CursorTrack? {
        if recording.stretches.count > 1 {
            return joinedTrack(from: recording, smoothing: smoothing, isCancelled: isCancelled)
        }
        let (starts, ends) = bursts(times: recording.times, xs: recording.xs, ys: recording.ys)
        guard smoothing > 0.001, recording.times.count > 1,
              let first = recording.times.first, let last = recording.times.last, last > first else {
            return CursorTrack(start: 0, interval: 1 / outputRate, xs: [], ys: [],
                               rawTimes: recording.times, rawXs: recording.xs, rawYs: recording.ys,
                               burstStarts: starts, burstEnds: ends)
        }
        let omega = angularFrequency(forSmoothing: smoothing)
        let interval = 1 / outputRate
        let snap = CursorClickSnap(clicks: recording.clicks, leadIn: clickLeadIn(angularFrequency: omega),
                                   gridStart: first, gridInterval: interval)
        // A short settle tail lets the glide finish after the final sample.
        let end = max(last, snap.holdEnds.last ?? last) + 4 / omega
        let count = Int(((end - first) / interval).rounded(.up)) + 1
        var xs = [Float](repeating: 0, count: count)
        var ys = [Float](repeating: 0, count: count)
        let substeps = 4
        let dt = interval / Double(substeps)
        var px = Double(recording.xs[0]), py = Double(recording.ys[0])
        var vx = 0.0, vy = 0.0
        var cursor = 0
        var hold = 0
        var pinned = false
        let times = recording.times, rawX = recording.xs, rawY = recording.ys
        for n in 0..<count {
            if n & 0x3FFF == 0, isCancelled() { return nil }
            let tEnd = first + Double(n) * interval
            if n > 0 {
                for s in 1...substeps {
                    let t = tEnd - interval + Double(s) * dt
                    while cursor + 1 < times.count, times[cursor + 1] <= t { cursor += 1 }
                    let target: (Double, Double)
                    if cursor + 1 < times.count {
                        let span = times[cursor + 1] - times[cursor]
                        let w = span > 0 ? (t - times[cursor]) / span : 0
                        target = (Double(rawX[cursor]) + (Double(rawX[cursor + 1]) - Double(rawX[cursor])) * w,
                                  Double(rawY[cursor]) + (Double(rawY[cursor + 1]) - Double(rawY[cursor])) * w)
                    } else {
                        target = (Double(rawX[cursor]), Double(rawY[cursor]))
                    }
                    while hold < snap.holdEnds.count, snap.holdEnds[hold] < t - CursorClickSnap.timeTolerance { hold += 1 }
                    if hold < snap.holdStarts.count, snap.holdStarts[hold] <= t {
                        // Button down: exactly where the app saw the pointer.
                        (px, py) = target
                        pinned = true
                        continue
                    }
                    if pinned {
                        // Released: carry on from the real pointer at its
                        // recent speed, so the glide neither lags nor jumps.
                        pinned = false
                        let window = releaseVelocityWindow
                        if let earlier = CursorTrack.interpolate(times: times, xs: rawX, ys: rawY, at: t - dt - window) {
                            vx = (px - Double(earlier.x)) / window
                            vy = (py - Double(earlier.y)) / window
                        }
                    }
                    (px, vx) = criticallyDamped(position: px, velocity: vx, target: target.0, omega: omega, dt: dt)
                    (py, vy) = criticallyDamped(position: py, velocity: vy, target: target.1, omega: omega, dt: dt)
                }
            }
            xs[n] = Float(px); ys[n] = Float(py)
        }
        return CursorTrack(start: first, interval: interval, xs: xs, ys: ys,
                           rawTimes: recording.times, rawXs: recording.xs, rawYs: recording.ys,
                           burstStarts: starts, burstEnds: ends, clickSnap: snap)
    }

    /// Exact step of a critically damped spring toward a fixed target.
    static func criticallyDamped(position x: Double, velocity v: Double, target: Double,
                                 omega: Double, dt: Double) -> (Double, Double) {
        let offset = x - target
        let decay = exp(-omega * dt)
        let temp = (v + omega * offset) * dt
        let newPosition = target + (offset + temp) * decay
        let newVelocity = (v - omega * temp) * decay
        return (newPosition, newVelocity)
    }

    /// Splits raw motion into bursts of intentional movement.
    static func bursts(times: [Double], xs: [Float], ys: [Float]) -> ([Double], [Double]) {
        var starts: [Double] = [], ends: [Double] = []
        guard times.count > 1 else { return (starts, ends) }
        var lastMoveTime: Double?
        for i in 1..<times.count {
            let dx = abs(xs[i] - xs[i - 1]), dy = abs(ys[i] - ys[i - 1])
            guard max(dx, dy) > movementEpsilon else { continue }
            let t = times[i]
            if let previous = lastMoveTime, t - previous <= burstGap {
                ends[ends.count - 1] = t
            } else {
                starts.append(times[i - 1])
                ends.append(t)
            }
            lastMoveTime = t
        }
        return (starts, ends)
    }

    /// Opacity while typing: the pointer hides from a key press until it
    /// next moves (common screen-recorder behavior that keeps text visible).
    static func typingOpacity(at t: Double, keyTimes: [Double], track: CursorTrack, fade: Double = 0.15) -> CGFloat {
        guard let k = CursorRecording.index(in: keyTimes, atOrBefore: t) else { return 1 }
        let keyTime = keyTimes[k]
        // Movement after the key press brings the pointer back.
        if let b = CursorRecording.index(in: track.burstStarts, atOrBefore: t), track.burstStarts[b] > keyTime {
            return CGFloat(min(1, (t - track.burstStarts[b]) / fade))
        }
        if let b = CursorRecording.index(in: track.burstStarts, atOrBefore: t), track.burstEnds[b] > keyTime {
            return 1
        }
        return CGFloat(max(0, 1 - (t - keyTime) / fade))
    }
}

/// Pointer tilt from horizontal speed ("sway").
nonisolated enum CursorSway {
    /// Largest tilt, in radians (about 14°).
    static let maxAngle: Double = 0.24

    /// Tilt at `t`: positive (counter-clockwise) when moving left. Uses the
    /// smoothed path, so the tilt eases in and out with the motion.
    static func angle(at t: Double, track: CursorTrack, amount: Double, aspect: Double) -> Double {
        guard amount > 0.001, let a = track.position(at: t - 0.04), let b = track.position(at: t) else { return 0 }
        // Normalized units per second, horizontal only, in content aspect.
        let velocity = Double(b.x - a.x) / 0.04 * aspect
        let tilt = -tanh(velocity * 0.9) * maxAngle * amount
        return tilt.isFinite ? tilt : 0
    }
}

/// Click pulse timing shared by preview and export.
nonisolated enum CursorClickEffect {
    static let duration: Double = 0.5

    /// Progress 0…1 of the most recent click's pulse at `t`, and that click.
    static func activeClick(at t: Double, clicks: [CursorRecording.Click], duration: Double = duration)
        -> (click: CursorRecording.Click, progress: Double)? {
        guard !clicks.isEmpty else { return nil }
        var lo = 0, hi = clicks.count - 1
        guard clicks[0].time <= t else { return nil }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if clicks[mid].time <= t { lo = mid } else { hi = mid - 1 }
        }
        let click = clicks[lo]
        let progress = (t - click.time) / duration
        guard progress >= 0, progress < 1 else { return nil }
        return (click, progress)
    }

    /// Cursor scale dip while a button is held ("press" feel).
    static func pressScale(at t: Double, clicks: [CursorRecording.Click]) -> CGFloat {
        guard let (click, _) = activeClick(at: t, clicks: clicks) else { return 1 }
        let held = (click.upTime ?? click.time + 0.12) - click.time
        let local = t - click.time
        let press = 0.07, release = 0.18
        if local < press { return 1 - 0.18 * CGFloat(local / press) }
        if local < max(press, held) { return 0.82 }
        let r = (local - max(press, held)) / release
        guard r < 1 else { return 1 }
        // Slight overshoot on release.
        let eased = 1 - pow(1 - r, 3)
        return 0.82 + 0.18 * CGFloat(eased) + 0.06 * CGFloat(sin(r * .pi))
    }
}
