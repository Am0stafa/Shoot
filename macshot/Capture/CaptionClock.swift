import Foundation

/// Goes between the finished video's time and the moments captions are tied to,
/// in both directions. The picture, the word that is lit, the exported subtitle
/// file and an imported one all ask here, so they agree.
///
/// The preview's clock covers the whole recording and an export's only the
/// trimmed edit; both work.
nonisolated struct CaptionClock: Sendable {
    typealias Entry = EffectsCompositionInstruction.TimeMapEntry

    /// A cut, an insert or a freeze makes two moments of the recording follow
    /// each other in the video. What starts right there belongs to the later
    /// one, what ends there to the earlier one.
    enum Edge { case start, end }

    let entries: [Entry]

    init(entries: [Entry]) { self.entries = entries }

    /// The recording as it is, without an edit.
    static let recording = CaptionClock(entries: [Entry(compStart: 0, compEnd: 1e9, sourceStart: 0, factor: 1)])

    /// Subtitle files hold milliseconds, and compositions count in fractions of
    /// their own.
    private static let slack = VideoInsertPlan.sameMoment

    // MARK: From the video to the recording

    /// The moment of the recording at `time` of the video. An insert covers the
    /// captions, so what starts under one belongs to the moment after it, and
    /// what ends under one to the moment before.
    func moment(at time: Double, _ edge: Edge) -> CaptionMoment {
        let own = entries.indices.filter { entries[$0].insertID == nil }
        guard let first = own.first, let last = own.last else { return CaptionMoment(source: 0) }
        switch edge {
        case .start:
            let index = own.first { time < entries[$0].compEnd - Self.slack } ?? last
            let entry = entries[index]
            return moment(in: index, after: min(max(0, time - entry.compStart), entry.compEnd - entry.compStart))
        case .end:
            let index = own.last { time > entries[$0].compStart + Self.slack } ?? first
            let entry = entries[index]
            return moment(in: index, after: min(max(0, time - entry.compStart), entry.compEnd - entry.compStart))
        }
    }

    private func moment(in index: Int, after elapsed: Double) -> CaptionMoment {
        let entry = entries[index]
        if entry.factor == 0 { return CaptionMoment(source: entry.sourceStart, held: held(before: index) + elapsed) }
        // At its very start the frame may have been held just before: whatever
        // is tied to this moment waits until the recording moves on.
        guard elapsed > Self.slack else { return CaptionMoment(source: entry.sourceStart, held: held(before: index)) }
        let duration = entry.compEnd - entry.compStart
        return CaptionMoment(source: entry.sourceStart + (duration - elapsed < Self.slack ? duration : elapsed) * entry.factor)
    }

    /// How long the frame that an entry starts on has been held before it.
    private func held(before index: Int) -> Double {
        entries[..<index].reduce(0) { held, entry in
            entry.factor == 0 && entry.insertID == nil && isSame(entry.sourceStart, entries[index].sourceStart)
                ? held + entry.compEnd - entry.compStart : held
        }
    }

    /// How long the picture has been held at `time` of the video, if it shows
    /// the recording at `source` then.
    func held(at time: Double, source: Double) -> Double {
        entries.reduce(0) { held, entry in
            entry.factor == 0 && entry.insertID == nil && entry.compStart <= time && isSame(entry.sourceStart, source)
                ? held + min(time, entry.compEnd) - entry.compStart : held
        }
    }

    private func isSame(_ a: Double, _ b: Double) -> Bool { abs(a - b) < Self.slack }

    // MARK: From the recording to the video

    /// When the video reaches `moment`: for a start the first time the
    /// recording is seen from there on, for an end the last time it is seen
    /// before.
    func time(of moment: CaptionMoment, _ edge: Edge) -> Double {
        switch edge {
        case .start:
            for index in entries.indices where entries[index].insertID == nil {
                let entry = entries[index]
                if entry.factor == 0 {
                    guard isSame(entry.sourceStart, moment.source), moment.held > 0 else {
                        if entry.sourceStart >= moment.source { return entry.compStart }
                        continue
                    }
                    let left = moment.held - held(before: index)
                    if left < entry.compEnd - entry.compStart { return entry.compStart + max(0, left) }
                } else {
                    if moment.source <= entry.sourceStart { return entry.compStart }
                    let time = entry.compStart + (moment.source - entry.sourceStart) / entry.factor
                    if time < entry.compEnd { return time }
                }
            }
            return entries.last?.compEnd ?? moment.source
        case .end:
            for index in entries.indices.reversed() where entries[index].insertID == nil {
                let entry = entries[index]
                if entry.factor == 0 {
                    guard isSame(entry.sourceStart, moment.source), moment.held > 0 else {
                        if entry.sourceStart < moment.source { return entry.compEnd }
                        continue
                    }
                    let left = moment.held - held(before: index)
                    if left > 0 { return min(entry.compEnd, entry.compStart + left) }
                } else if moment.source > entry.sourceStart {
                    return min(entry.compEnd, entry.compStart + (moment.source - entry.sourceStart) / entry.factor)
                }
            }
            return entries.first?.compStart ?? moment.source
        }
    }
}

// MARK: - The caption on screen

nonisolated extension CaptionClock {
    /// Seconds a caption takes to appear and to go.
    private static let fade = 0.12

    /// When the video shows a caption, from its first moment to its last. Nil
    /// when the edit leaves all of it out.
    /// - Parameter edit: The part of this clock that is in the finished video.
    func shown(_ caption: VideoCaptionSegment, within edit: ClosedRange<Double>) -> ClosedRange<Double>? {
        let from = max(time(of: caption.start, .start), edit.lowerBound), to = min(time(of: caption.end, .end), edit.upperBound)
        return to - from > Self.slack ? from...to : nil
    }

    /// A moment close to its start at which a caption is all there: right at the
    /// start it has yet to fade in.
    func visibleTime(of caption: VideoCaptionSegment, within edit: ClosedRange<Double>) -> Double? {
        shown(caption, within: edit).map { min($0.lowerBound + Self.fade + 0.01, ($0.lowerBound + $0.upperBound) / 2) }
    }

    /// The caption to draw at `time` of the video, how visible it is, and the
    /// moment to light its words by.
    /// - Parameters:
    ///   - source: The recording's time the picture shows then.
    ///   - captions: Sorted by where they start.
    func active(at time: Double, source: Double, in captions: [VideoCaptionSegment])
        -> (caption: VideoCaptionSegment, opacity: CGFloat, moment: CaptionMoment)? {
        let moment = CaptionMoment(source: source, held: held(at: time, source: source))
        guard let index = captions.lastIndex(where: { $0.start <= moment && moment < $0.end }) else { return nil }
        let caption = captions[index]
        // Captions that follow each other change at once: fading, they would blink.
        let follows = index > 0 && isFollowed(captions[index - 1], by: caption)
        let goesOn = index + 1 < captions.count && isFollowed(caption, by: captions[index + 1])
        return (caption, opacity(of: caption, at: time, source: source, appears: !follows, goes: !goesOn), moment)
    }

    private func isFollowed(_ caption: VideoCaptionSegment, by next: VideoCaptionSegment) -> Bool {
        time(of: next.start, .start) - time(of: caption.end, .end) < 0.05
    }

    private func opacity(of caption: VideoCaptionSegment, at time: Double, source: Double, appears: Bool, goes: Bool) -> CGFloat {
        guard caption.startHeld != nil else {
            // Older projects fade by the recording's clock, freezes or not.
            return CaptionTimeline.active(at: source, in: [caption])?.1 ?? 0
        }
        // One that goes past an edge of the edit is simply there at that edge,
        // in the preview, which has the footage around it, and in the file.
        let own = entries.filter { $0.insertID == nil }
        var opacity = 1.0
        if appears, let first = own.first, caption.startTime >= first.sourceStart {
            opacity = min(opacity, (time - self.time(of: caption.start, .start)) / Self.fade)
        }
        if goes, let last = own.last, caption.endTime <= last.sourceStart + (last.compEnd - last.compStart) * last.factor + Self.slack {
            opacity = min(opacity, (self.time(of: caption.end, .end) - time) / Self.fade)
        }
        return CGFloat(max(0, opacity))
    }
}
