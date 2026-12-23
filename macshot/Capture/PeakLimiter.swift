import Accelerate
import Foundation

/// Keeps a mix below full scale. Moments that would be too loud are turned
/// down a few milliseconds before they arrive and come back up after, instead
/// of having their tops cut off. Everything else comes out exactly as it went
/// in, `latency` frames later.
///
/// Exports run it over their mix (`AudioMixdown`), the clean-up over a voice it
/// has made louder (`MicrophoneCleanup`). The preview plays without it (see
/// `VideoEditorPlayback.replaceItem`): a mix that is too loud crackles there.
nonisolated final class PeakLimiter: @unchecked Sendable {
    /// Loudest sample that comes out, 0.3 dB below full scale.
    static let ceiling: Float = 0.966

    /// Frames the output runs behind the input: the time it has to turn
    /// down before a peak.
    let latency: Int
    private let channels: Int
    /// A peak keeps the level down for this many frames after it was seen, so
    /// a low tone isn't turned up and down within each of its waves.
    private let window: Int
    /// How much of the way back it goes per frame afterwards.
    private let recovery: Double

    /// The last `latency` frames of input, and how far each of the last
    /// `latency` frames was turned down. Both are rings starting at `place`.
    private let delayed: UnsafeMutablePointer<Float>
    private let reductions: UnsafeMutablePointer<Double>
    private var place = 0
    private var reduction = 0.0
    private var sum = 0.0
    private var reducedFrames = 0

    /// Peaks of the window that may still be its loudest, loudest first, as
    /// the reduction each needs.
    private let peakFrames: UnsafeMutablePointer<Int>
    private let peakReductions: UnsafeMutablePointer<Double>
    private var firstPeak = 0
    private var peakCount = 0
    private var frame = 0

    init(channels: Int, sampleRate: Double) {
        self.channels = max(1, min(2, channels))
        latency = max(1, Int(sampleRate * 0.005))
        window = latency + max(1, Int(sampleRate * 0.015))
        recovery = 1 - exp(-1 / (sampleRate * 0.12))
        delayed = .allocate(capacity: latency * self.channels)
        reductions = .allocate(capacity: latency)
        peakFrames = .allocate(capacity: window + 1)
        peakReductions = .allocate(capacity: window + 1)
        reset()
    }

    deinit {
        delayed.deallocate()
        reductions.deallocate()
        peakFrames.deallocate()
        peakReductions.deallocate()
    }

    /// Forgets everything heard so far.
    func reset() {
        delayed.update(repeating: 0, count: latency * channels)
        reductions.update(repeating: 0, count: latency)
        peakFrames.update(repeating: 0, count: window + 1)
        peakReductions.update(repeating: 0, count: window + 1)
        place = 0
        reduction = 0
        sum = 0
        reducedFrames = 0
        firstPeak = 0
        peakCount = 0
        frame = 0
    }

    /// Limits `frames` frames in place. `right` is nil for one channel;
    /// `stride` is the distance between a channel's samples.
    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int, frames: Int) {
        guard frames > 0 else { return }
        let right = channels == 2 ? right : nil
        var loudest: Float = 0
        vDSP_maxmgv(left, stride, &loudest, vDSP_Length(frames))
        if let right {
            var other: Float = 0
            vDSP_maxmgv(right, stride, &other, vDSP_Length(frames))
            loudest = max(loudest, other)
        }
        if loudest <= Self.ceiling, peakCount == 0, reduction == 0, reducedFrames == 0 {
            for index in 0..<frames { delay(left, right, at: index * stride) }
            frame += frames
            return
        }
        for index in 0..<frames {
            let at = index * stride
            turnDown(for: max(abs(left[at]), right.map { abs($0[at]) } ?? 0))
            let gain = Float(1 - sum / Double(latency))
            delay(left, right, at: at)
            left[at] *= gain
            if let right { right[at] *= gain }
        }
    }

    /// Swaps a frame for the one that came `latency` frames before it.
    @inline(__always)
    private func delay(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, at index: Int) {
        let slot = place * channels
        swap(&left[index], &delayed[slot])
        if let right { swap(&right[index], &delayed[slot + 1]) }
        place = place + 1 == latency ? 0 : place + 1
    }

    /// Takes in the level of the next frame. The reduction it needs is held
    /// over the window and then averaged over the `latency` frames up to it:
    /// a smooth way down that is there exactly when the peak comes out.
    @inline(__always)
    private func turnDown(for level: Float) {
        let capacity = window + 1
        if peakCount > 0, peakFrames[firstPeak] <= frame - window {
            firstPeak = (firstPeak + 1) % capacity
            peakCount -= 1
        }
        if level > Self.ceiling {
            let needed = 1 - Double(Self.ceiling) / Double(level)
            while peakCount > 0, peakReductions[(firstPeak + peakCount - 1) % capacity] <= needed { peakCount -= 1 }
            let slot = (firstPeak + peakCount) % capacity
            peakFrames[slot] = frame
            peakReductions[slot] = needed
            peakCount += 1
        }
        let wanted = peakCount > 0 ? peakReductions[firstPeak] : 0
        if wanted >= reduction || reduction - wanted < 0.00001 {
            reduction = wanted
        } else {
            reduction += (wanted - reduction) * recovery
        }
        let oldest = reductions[place]
        if oldest > 0 { reducedFrames -= 1 }
        if reduction > 0 { reducedFrames += 1 }
        // Exactly zero again once nothing is turned down.
        sum = reducedFrames == 0 ? 0 : sum + reduction - oldest
        reductions[place] = reduction
        frame += 1
    }
}
