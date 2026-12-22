import Foundation

/// The edited clock: where moments of the recording land once cuts, speed,
/// freezes and inserts are applied.
enum VideoOutputClock {
    /// A caption that an insert interrupts just after it appears, or resumes
    /// just before it ends, would only flash there.
    private static let shortestCaptionPart = 0.3

    /// Output seconds played when the edit reaches `sourceTime`. A freeze or
    /// an insert at that very moment still lies ahead.
    static func time(forSource sourceTime: Double, in pieces: [VideoSpeeds.Piece]) -> Double {
        var elapsed = 0.0
        for piece in pieces {
            if piece.holdsSource {
                if sourceTime > piece.srcStart { elapsed += piece.compositionDuration }
                continue
            }
            if sourceTime >= piece.srcEnd { elapsed += piece.compositionDuration; continue }
            if sourceTime > piece.srcStart { elapsed += (sourceTime - piece.srcStart) / max(piece.factor, 0.0001) }
            break
        }
        return elapsed
    }

    /// `captions` with the times they are on screen in the edit. A freeze
    /// keeps its caption up, for as long as the caption asks for. An insert covers
    /// it, so a caption that spans one becomes two, before and after it. One that
    /// was cut out is dropped.
    static func captions(_ captions: [VideoCaptionSegment], in pieces: [VideoSpeeds.Piece]) -> [VideoCaptionSegment] {
        captions.sorted { $0.start < $1.start }.flatMap { caption -> [VideoCaptionSegment] in
            var parts: [(start: Double, end: Double)] = []
            var elapsed = 0.0
            for (index, piece) in pieces.enumerated() {
                let start = elapsed
                elapsed += piece.compositionDuration
                var part = (start: start, end: elapsed)
                switch piece.kind {
                case .insert:
                    continue
                case .freeze:
                    let held = pieces[..<index].filter { $0.kind == .freeze && $0.srcStart == piece.srcStart }
                        .reduce(0) { $0 + $1.compositionDuration }
                    guard let shown = seconds(of: caption, heldAt: piece.srcStart, after: held,
                                              for: piece.compositionDuration) else { continue }
                    part = (start + shown.lowerBound, start + shown.upperBound)
                case .normal, .speed:
                    let from = max(caption.startTime, piece.srcStart), to = min(caption.endTime, piece.srcEnd)
                    guard to > from else { continue }
                    let factor = max(piece.factor, 0.0001)
                    part = (start + (from - piece.srcStart) / factor, start + (to - piece.srcStart) / factor)
                }
                if let last = parts.last, part.start - last.end < VideoInsertPlan.sameMoment {
                    parts[parts.count - 1].end = part.end
                } else {
                    parts.append(part)
                }
            }
            let readable = parts.filter { $0.end - $0.start >= shortestCaptionPart }
            return (readable.isEmpty ? Array(parts.prefix(1)) : readable).map {
                var part = VideoCaptionSegment(startTime: $0.start, endTime: $0.end, text: caption.text)
                part.id = caption.id
                return part
            }
        }
    }

    /// The seconds of a freeze during which a caption is on screen.
    /// - Parameter held: How long earlier freezes at the same moment last.
    private static func seconds(of caption: VideoCaptionSegment, heldAt source: Double, after held: Double,
                                for duration: Double) -> ClosedRange<Double>? {
        let frame = CaptionMoment(source: source)
        var from = 0.0, to = duration
        if caption.start.held > 0, caption.start.isAt(frame) {
            from = max(0, caption.start.held - held)
        } else if caption.startTime > source {
            return nil
        }
        if caption.endHeld > 0, caption.end.isAt(frame) {
            to = min(duration, caption.endHeld - held)
        } else if caption.endTime <= source {
            return nil
        }
        return from < to ? from...to : nil
    }
}
