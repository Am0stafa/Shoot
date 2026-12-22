import Accelerate
import Foundation

/// Evens out how loud someone speaks: turns quiet phrases up and loud ones
/// down, slowly enough not to be heard. Pure: levels in, a volume curve out.
nonisolated enum VoiceLeveler {
    /// The level (RMS) speech is brought to, about −19 dB below full scale:
    /// as loud as a well-made podcast, with room for its peaks.
    static let target = 0.11
    /// Never more than this much up or down (18 dB and 12 dB): what is that
    /// quiet is mostly noise.
    static let range = 0.25...8.0
    /// Without voice isolation the noise between phrases is only turned
    /// down, by 14 dB.
    static let pauseGain = 0.2

    /// Judges a moment by this much around it.
    private static let reach = 1.5
    private static let step = 0.25

    /// - Parameters:
    ///   - levels: `SoundLevels.voice`.
    ///   - speech: Where someone speaks (`SpeechDetector.spans`).
    ///   - quietsPauses: Turns down what is between the phrases.
    static func curve(for levels: [Float], rate: Double = SoundLevels.rate, speech: [ClosedRange<Double>],
                      quietsPauses: Bool) -> VolumeCurve {
        guard !speech.isEmpty, !levels.isEmpty else { return .constant(1) }
        // Only what is said counts, not the pauses in between.
        var spoken = [Float](repeating: 0, count: levels.count)
        for span in speech {
            let from = max(0, Int(span.lowerBound * rate)), to = min(levels.count, Int((span.upperBound * rate).rounded(.up)))
            if from < to { spoken.replaceSubrange(from..<to, with: levels[from..<to]) }
        }
        var points: [(Double, Double)] = []
        for span in speech {
            let count = max(1, Int((span.upperBound - span.lowerBound) / step))
            for index in 0...count {
                let time = span.lowerBound + (span.upperBound - span.lowerBound) * Double(index) / Double(count)
                guard let level = level(of: spoken, around: time, rate: rate) else { continue }
                points.append((time, min(range.upperBound, max(range.lowerBound, target / level))))
            }
        }
        guard !points.isEmpty else { return .constant(1) }
        let gains = VolumeCurve(smoothed(points))
        guard quietsPauses else { return gains }
        let open = opening(for: speech)
        let end = Double(levels.count) / rate
        return VolumeCurve(VolumeCurve.product(of: [gains, open], over: 0...max(end, 0.001)))
    }

    /// How loud what is said around a moment is: the louder half of it, so
    /// that the short gaps between syllables don't count.
    private static func level(of spoken: [Float], around time: Double, rate: Double) -> Double? {
        let from = max(0, Int((time - reach) * rate)), to = min(spoken.count, Int((time + reach) * rate) + 1)
        guard from < to else { return nil }
        let heard = spoken[from..<to].filter { $0 > 0 }.sorted(by: >)
        guard !heard.isEmpty else { return nil }
        let level = Double(vDSP.rootMeanSquare(Array(heard.prefix(max(1, heard.count / 2)))))
        return level > 0 ? level : nil
    }

    /// The mean of what is within `reach` / 2 of each point, so that the
    /// volume glides instead of following every word.
    private static func smoothed(_ points: [(Double, Double)]) -> [(Double, Double)] {
        var first = 0, last = 0, sum = 0.0
        return points.map { point in
            while last < points.count, points[last].0 <= point.0 + reach / 2 { sum += points[last].1; last += 1 }
            while points[first].0 < point.0 - reach / 2 { sum -= points[first].1; first += 1 }
            return (point.0, sum / Double(last - first))
        }
    }

    /// 1 while someone speaks and `pauseGain` in between. It opens a little
    /// before each phrase, whose first sound is often a soft one, and closes
    /// well after it.
    private static func opening(for speech: [ClosedRange<Double>]) -> VolumeCurve {
        VolumeCurve(SpeechDetector.merged(speech, closing: 0.6).flatMap { span in
            [(span.lowerBound - 0.15, pauseGain), (span.lowerBound - 0.08, 1),
             (span.upperBound + 0.15, 1), (span.upperBound + 0.4, pauseGain)]
        })
    }
}
