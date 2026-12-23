import Foundation

/// Finds where someone speaks, and turns it into how far music makes way.
/// Pure: levels in, spans and curves out.
nonisolated enum SpeechDetector {
    /// Speech stands this far (as a factor) out of the background noise
    /// around it, and lasts until it sinks back closer to it.
    private static let onset: Float = 3.2      // 10 dB
    private static let release: Float = 2      // 6 dB
    /// Quieter than this is no speech, however silent the room (−46 dB).
    private static let quietest: Float = 0.005
    /// A background louder than this is no noise any more (−34 dB).
    private static let loudestNoise: Float = 0.02
    /// Shorter sounds are clicks, key presses and bumps.
    private static let shortest = 0.12
    /// Pauses between syllables and words.
    private static let pause = 0.35

    /// - Parameter levels: The level of each window, `SoundLevels.voice`.
    /// - Returns: Spans in seconds from the first window, in order.
    static func spans(in levels: [Float], rate: Double = SoundLevels.rate) -> [ClosedRange<Double>] {
        guard !levels.isEmpty else { return [] }
        let floors = noiseFloors(of: levels, rate: rate)
        let perFloor = Int(rate)
        var spans: [ClosedRange<Double>] = []
        var start: Int?
        for index in 0...levels.count {
            let floor = floors[min(index / perFloor, floors.count - 1)]
            let threshold = max(floor * (start == nil ? onset : release), start == nil ? quietest : quietest / 2)
            let isLoud = index < levels.count && levels[index] >= threshold
            if isLoud {
                start = start ?? index
            } else if let began = start {
                start = nil
                if Double(index - began) / rate >= shortest { spans.append(Double(began) / rate...Double(index) / rate) }
            }
        }
        return merged(spans, closing: pause)
    }

    /// The background noise around each second: what the quietest tenth of
    /// the 20 seconds around it stays below. It follows a fan that comes on
    /// halfway through a take.
    private static func noiseFloors(of levels: [Float], rate: Double) -> [Float] {
        // The silence around a microphone that starts late isn't its noise.
        // Silence between words is: some microphones leave nothing there.
        let first = levels.firstIndex { $0 > 0.000_01 } ?? levels.count, last = levels.lastIndex { $0 > 0.000_01 } ?? -1
        let second = Int(rate), reach = Int(10 * rate)
        return stride(from: 0, to: levels.count, by: second).map { start in
            let from = max(first, start - reach), to = min(last + 1, start + second + reach)
            guard from < to else { return 0 }
            let around = levels[from..<to].sorted()
            return around[around.count / 10]
        }
    }

    /// Spans in order, with gaps of up to `gap` closed.
    static func merged(_ spans: [ClosedRange<Double>], closing gap: Double) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, span.lowerBound - last.upperBound <= gap {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// Where spans of the recording are heard in an edited timeline. Cuts
    /// drop or split them, speed changes squeeze them, and nobody speaks
    /// while a frame is held.
    static func spans(_ spans: [ClosedRange<Double>], through timeMap: [EffectsCompositionInstruction.TimeMapEntry]) -> [ClosedRange<Double>] {
        timeMap.filter { $0.factor > 0 }.flatMap { entry -> [ClosedRange<Double>] in
            let sourceEnd = entry.sourceStart + (entry.compEnd - entry.compStart) * entry.factor
            return spans.compactMap { span in
                let start = max(span.lowerBound, entry.sourceStart), end = min(span.upperBound, sourceEnd)
                guard end > start else { return nil }
                return entry.compStart + (start - entry.sourceStart) / entry.factor
                    ... entry.compStart + (end - entry.sourceStart) / entry.factor
            }
        }
    }

    /// Where spans of an inserted clip's file are heard. A clip plays at its own
    /// pace from where it starts in its file, and only what fits its place.
    @MainActor static func spans(_ spans: [ClosedRange<Double>], in clip: VideoInsertSegment,
                                 through timeMap: [EffectsCompositionInstruction.TimeMapEntry]) -> [ClosedRange<Double>] {
        guard let plays = VideoTimelineMapping(entries: timeMap).range(ofInsert: clip.id) else { return [] }
        let offset = plays.lowerBound - clip.mediaStart
        return spans.compactMap { span in
            let start = max(span.lowerBound + offset, plays.lowerBound), end = min(span.upperBound + offset, plays.upperBound)
            return end > start ? start...end : nil
        }
    }

    // MARK: Anything that is heard

    /// Where a sound is heard at all. Music goes on too evenly to stand out
    /// like speech does.
    /// - Parameters:
    ///   - peaks: The loudest sample of each window, `SoundLevels.peaks`.
    ///   - hasNoise: Whether there can be a background that doesn't count, such as
    ///     a microphone's. What a Mac plays has none.
    static func sounding(in peaks: [Float], hasNoise: Bool, rate: Double = SoundLevels.rate) -> [ClosedRange<Double>] {
        var threshold = quietest
        if hasNoise {
            // Noise never stops, so it is all there is in the quietest moments. When
            // these are silent, or loud, the track has none.
            let heard = peaks.filter { $0 > 0.000_01 }.sorted()
            if heard.count * 10 >= peaks.count * 9, let floor = heard.dropFirst(heard.count / 50).first, floor < loudestNoise {
                threshold = max(threshold, floor * onset)
            }
        }
        var spans: [ClosedRange<Double>] = []
        var start: Int?
        for index in 0...peaks.count {
            if index < peaks.count, peaks[index] >= threshold {
                start = start ?? index
            } else if let began = start {
                start = nil
                spans.append(Double(began) / rate...Double(index) / rate)
            }
        }
        return merged(spans, closing: pause)
    }

    // MARK: Ducking

    /// Music is down when the first word comes, and takes its time coming back.
    static let duckBefore = 0.2
    static let duckAfter = 0.6
    /// Music that has just come back doesn't leave again right away.
    private static let duckPause = 1.2

    /// How far ducking sounds make way: 0 not at all, 1 all the way. Nil when
    /// nobody speaks.
    static func duckCurve(for speech: [ClosedRange<Double>]) -> VolumeCurve? {
        let spans = merged(speech, closing: duckPause)
        guard !spans.isEmpty else { return nil }
        return VolumeCurve(spans.flatMap { span in
            [(span.lowerBound - duckBefore, 0), (span.lowerBound, 1), (span.upperBound, 1), (span.upperBound + duckAfter, 0)]
        })
    }
}
