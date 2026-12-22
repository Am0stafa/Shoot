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
    /// keeps its caption up. An insert covers it, so a caption that spans one
    /// becomes two, before and after it. One that was cut out is dropped.
    static func captions(_ captions: [VideoCaptionSegment], in pieces: [VideoSpeeds.Piece]) -> [VideoCaptionSegment] {
        captions.sorted { $0.startTime < $1.startTime }.flatMap { caption -> [VideoCaptionSegment] in
            var parts: [(start: Double, end: Double)] = []
            var elapsed = 0.0
            for piece in pieces {
                let start = elapsed
                elapsed += piece.compositionDuration
                var part = (start: start, end: elapsed)
                switch piece.kind {
                case .insert:
                    continue
                case .freeze:
                    guard caption.startTime <= piece.srcStart, piece.srcStart < caption.endTime else { continue }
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
                VideoCaptionSegment(startTime: $0.start, endTime: $0.end, text: caption.text)
            }
        }
    }
}
