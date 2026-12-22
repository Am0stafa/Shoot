import Foundation

extension VideoOutputClock {
    /// The way back from `captions(_:in:)`: captions whose times count in the
    /// finished video, such as those of an exported subtitle file or of a
    /// voice-over, tied to the moments of the recording that are seen then.
    ///
    /// An insert covers the captions. One that would only be seen under an
    /// insert, or after the end, can't be kept and is counted in `hidden`.
    static func recorded(_ captions: [VideoCaptionSegment],
                         in pieces: [VideoSpeeds.Piece]) -> (captions: [VideoCaptionSegment], hidden: Int) {
        let clock = CaptionClock(entries: VideoSoundPlacement.timeMap(of: pieces))
        var kept: [VideoCaptionSegment] = []
        var hidden = 0
        // Where the last one ended in the video, and whether it brought its words.
        var last = (end: 0.0, hasWords: false)
        for caption in captions.sorted(by: { $0.startTime < $1.startTime }) {
            let start = clock.moment(at: caption.startTime, .start), end = clock.moment(at: caption.endTime, .end)
            // Under an insert both are the same moment, give or take a rounding error.
            guard start < end, end.seconds(since: start) > VideoInsertPlan.sameMoment,
                  caption.startTime < clock.length - VideoInsertPlan.sameMoment else {
                hidden += 1
                continue
            }
            // Counted in the video, words are where they are heard; over a
            // freeze an even split has to be made here, where its length is known.
            let staysInRecording = start.held == 0 && end.held == 0
            let words = !caption.words.isEmpty || staysInRecording ? caption.words
                : CaptionWords.even(CaptionWords.ranges(in: caption.text), from: caption.start, to: caption.end)
            let tied = words.map { word -> VideoCaptionWord in
                let start = clock.moment(at: word.start.source, .start)
                return VideoCaptionWord(range: word.range, start: start, end: max(start, clock.moment(at: word.end.source, .end)))
            }
            // The file has two of a caption that an insert interrupts.
            if let first = kept.last, first.text == caption.text, first.end.isAt(start), first.end <= start,
               !last.hasWords, caption.words.isEmpty, clock.hasOnlyInserts(from: last.end, to: caption.startTime) {
                var whole = first
                whole.end = end
                whole.set(caption.text, words: [])
                kept[kept.count - 1] = whole
            } else {
                var recorded = VideoCaptionSegment(startTime: start.source, endTime: end.source, text: caption.text, words: tied)
                recorded.start = start
                recorded.end = end
                kept.append(recorded)
            }
            last = (caption.endTime, !caption.words.isEmpty)
        }
        return (kept, hidden)
    }
}

private extension CaptionClock {
    nonisolated var length: Double { entries.last?.compEnd ?? 0 }

    /// Whether some inserts, and nothing else, play between two times.
    nonisolated func hasOnlyInserts(from start: Double, to end: Double) -> Bool {
        let between = entries.filter { min($0.compEnd, end) - max($0.compStart, start) > VideoInsertPlan.sameMoment }
        return !between.isEmpty && between.allSatisfy { $0.insertID != nil }
    }
}
