import Foundation

/// A soft click or key sound: a few tones that die away within milliseconds
/// and a breath of noise. Made here, so that no sound file has to be bundled.
nonisolated enum SoundEffect: CaseIterable, Sendable {
    /// A mouse button going down, and coming back up.
    case press, release
    case key

    /// Each comes in a few versions that differ as two strokes of a hand do.
    /// The same one over and over sounds like a machine.
    static let versions = 6

    /// They hold nothing a higher rate would add, and their files are half the
    /// size.
    static let sampleRate = 24_000

    /// The samples of a version, at `sampleRate`: 16 bits, as in a file.
    func samples(version: Int) -> [Int16] { Self.made[self]![version % Self.versions] }

    /// The most samples any of them has.
    static let longest = made.values.joined().map(\.count).max() ?? 0

    private static let made: [SoundEffect: [[Int16]]] = Dictionary(uniqueKeysWithValues: allCases.map { effect in
        (effect, (0..<versions).map { effect.make(version: $0) })
    })

    /// What rings when it is struck: tones in Hz, the seconds in which each
    /// falls to a third, and how loud it starts.
    private var recipe: (tones: [(frequency: Double, decay: Double, level: Double)], noise: (decay: Double, level: Double),
                         length: Double, peak: Double) {
        switch self {
        case .press:
            return ([(420, 0.006, 0.45), (1_650, 0.003, 0.6), (3_400, 0.0016, 0.4)], (0.0012, 0.35), 0.045, 0.22)
        case .release:
            return ([(520, 0.004, 0.35), (2_050, 0.0025, 0.6), (4_100, 0.0013, 0.35)], (0.001, 0.3), 0.035, 0.12)
        case .key:
            return ([(230, 0.011, 0.6), (640, 0.007, 0.45), (1_900, 0.0025, 0.3)], (0.0025, 0.3), 0.07, 0.13)
        }
    }

    private func make(version: Int) -> [Int16] {
        var random = Random(state: UInt64(version + 1) &* 0x9E37_79B9_7F4A_7C15)
        let recipe = recipe, rate = Double(Self.sampleRate), count = Int(recipe.length * rate)
        // A stroke is a little higher or lower, louder or softer than the last.
        let pitch = 1 + 0.12 * (random.next() - 0.5), strength = 1 - 0.25 * random.next()
        var hiss = 0.0
        let samples = (0..<count).map { index -> Double in
            let time = Double(index) / rate
            var value = 0.0
            for tone in recipe.tones {
                value += tone.level * exp(-time / tone.decay) * sin(2 * .pi * tone.frequency * pitch * time)
            }
            // Without its highest part, which is what makes noise harsh.
            hiss += 0.45 * (2 * random.next() - 1 - hiss)
            value += recipe.noise.level * exp(-time / recipe.noise.decay) * hiss
            // Swells within half a millisecond and ends in silence.
            let ending = Double(count - 1 - index) / (0.005 * rate)
            return value * min(1, time / 0.0005) * min(1, ending)
        }
        let loudest = samples.map(abs).max() ?? 1
        let scale = recipe.peak * strength / loudest * Double(Int16.max)
        return samples.map { Int16(($0 * scale).rounded()) }
    }

    /// The same numbers every time (SplitMix64): a preview and its export
    /// must not differ.
    private struct Random {
        var state: UInt64
        /// From 0 up to 1.
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((mixed ^ (mixed >> 31)) >> 11) / Double(1 << 53)
        }
    }
}

/// A sound effect at its place in an edit.
nonisolated struct SoundEffectEvent: Equatable, Sendable {
    /// The sample of the edit it starts at, at `SoundEffect.sampleRate`.
    var frame: Int
    var effect: SoundEffect
    var version: Int

    /// Closer together, in sped-up video, they would only rattle.
    private static let shortestGap = SoundEffect.sampleRate * 3 / 100

    /// Where the clicks and key presses of a recording are heard in an edit.
    /// What is cut out makes no sound, a held frame neither, and the sounds
    /// themselves play at their own speed whatever the video does.
    /// - Parameters:
    ///   - clicks: Sorted by time.
    ///   - keys: When keys were pressed, sorted.
    static func events(clicks: [CursorRecording.Click], keys: [Double],
                       through timeMap: [EffectsCompositionInstruction.TimeMapEntry]) -> [SoundEffectEvent] {
        var recorded = clicks.map { (time: $0.time, effect: SoundEffect.press) }
        recorded += clicks.compactMap { click in click.upTime.map { (time: $0, effect: .release) } }
        recorded += keys.map { (time: $0, effect: .key) }
        recorded.sort { $0.time < $1.time }
        var events: [SoundEffectEvent] = []
        var index = 0
        for entry in timeMap where entry.factor > 0 {
            let end = entry.sourceStart + (entry.compEnd - entry.compStart) * entry.factor
            while index < recorded.count, recorded[index].time < entry.sourceStart { index += 1 }
            while index < recorded.count, recorded[index].time < end {
                let (time, effect) = recorded[index]
                let frame = Int(((entry.compStart + (time - entry.sourceStart) / entry.factor) * Double(SoundEffect.sampleRate)).rounded())
                if frame - (events.last?.frame ?? -shortestGap) >= shortestGap {
                    // The version belongs to the stroke: cutting something else
                    // out doesn't change how it sounds.
                    events.append(SoundEffectEvent(frame: frame, effect: effect, version: index &* 7 / 3 % SoundEffect.versions))
                }
                index += 1
            }
        }
        return events
    }
}
