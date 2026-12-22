import Foundation

/// Converts between the timeline, which shows the recording, and the edit's
/// clock, on which added sounds run. With a cut under it a sound ends later on
/// the timeline than its length says, with sped-up video too, and drawing it
/// that way keeps the promise a timeline makes: what is under the playhead is
/// what is heard.
@MainActor
struct VideoSoundClock {
    let timeMap: [VideoSoundPlacement.TimeMapEntry]
    /// The part of the edit's clock between the trim handles. Like the
    /// preview's composition, the clock covers the whole recording.
    let edit: ClosedRange<Double>
    private let mapping: VideoTimelineMapping
    private let trimStart: Double
    private let recordingEnd: Double

    init(project: VideoProject) {
        timeMap = VideoSoundPlacement.timeMap(of: VideoRenderPlanner.pieces(project: project, from: 0, to: project.sourceDuration))
        mapping = VideoTimelineMapping(entries: timeMap)
        edit = mapping.editRange(trimStart: project.trimStart, trimEnd: project.trimEnd)
        trimStart = project.trimStart
        recordingEnd = project.sourceDuration
    }

    // MARK: Where a sound is heard

    /// When a sound starts; nil when it isn't heard.
    private func start(of clip: VideoAudioClip) -> Double? {
        VideoSoundPlacement.start(ofSoundAt: clip.startTime, lasting: clip.duration, trimStart: trimStart, timeMap: timeMap)
    }

    /// When a sound put at a moment of the recording starts.
    private func start(at sourceTime: Double) -> Double {
        VideoSoundPlacement.nextKeptMoment(from: max(sourceTime, trimStart), in: timeMap)?.composition ?? edit.upperBound
    }

    /// When a sound plays within the edit; nil when it isn't heard.
    func plays(_ clip: VideoAudioClip) -> ClosedRange<Double>? {
        guard let start = start(of: clip), start < edit.upperBound else { return nil }
        return start...min(start + clip.duration, edit.upperBound)
    }

    /// The moment of the recording at which a sound ends, as if the edit went
    /// on to the end of the recording.
    func end(of clip: VideoAudioClip) -> Double {
        guard let start = start(of: clip) else { return min(recordingEnd, clip.startTime + clip.duration) }
        let end = start + clip.duration
        // At a seam it ends before the cut, not after it.
        guard let entry = timeMap.first(where: { end <= $0.compEnd + 0.000_001 }) else { return recordingEnd }
        return max(clip.startTime, min(recordingEnd, entry.sourceStart + max(0, min(end, entry.compEnd) - entry.compStart) * entry.factor))
    }

    /// Seconds of the edit from a moment of the recording to the end.
    func secondsLeft(from sourceTime: Double) -> Double {
        max(0, edit.upperBound - start(at: sourceTime))
    }

    /// Where something that starts at a moment of the recording, or at the
    /// next one the edit keeps, lands on the edit's clock. Nil when the edit
    /// is over by then.
    func place(from sourceTime: Double) -> VoiceoverSession.Place? {
        VideoSoundPlacement.nextKeptMoment(from: max(sourceTime, trimStart), in: timeMap).flatMap { moment in
            moment.composition < edit.upperBound ? .init(source: moment.source, preview: moment.composition, end: edit.upperBound) : nil
        }
    }

    /// A part of the recording during which a sound is heard.
    struct Stretch: Equatable {
        var source: ClosedRange<Double>
        /// Seconds since the sound began, where the stretch starts.
        var offset: Double
        /// Seconds of the sound that pass per second of the recording.
        var pace: Double
    }

    func stretches(of clip: VideoAudioClip) -> [Stretch] {
        guard let plays = plays(clip) else { return [] }
        return timeMap.filter { $0.factor > 0 }.compactMap { entry in
            let from = max(entry.compStart, plays.lowerBound), to = min(entry.compEnd, plays.upperBound)
            guard to > from else { return nil }
            func source(_ time: Double) -> Double { entry.sourceStart + (time - entry.compStart) * entry.factor }
            return Stretch(source: source(from)...source(to), offset: from - plays.lowerBound, pace: 1 / entry.factor)
        }
    }

    // MARK: Dragging its edges

    /// Moves a sound's end to a moment of the recording.
    func moveEnd(of clip: VideoAudioClip, to sourceTime: Double) {
        let end = mapping.compositionTime(at: sourceTime)
        clip.duration = min(clip.maxDuration, max(VideoAudioClip.minDuration, end - (start(of: clip) ?? start(at: clip.startTime))))
    }

    /// Moves a sound's start and leaves its end where it is, skipping more of
    /// the file or less. A looping sound can start as early as one likes; it
    /// begins at the same place in its file.
    func moveStart(of clip: VideoAudioClip, to sourceTime: Double) {
        let from = start(at: clip.startTime), wanted = start(at: sourceTime) - from
        let moved = min(clip.loops ? wanted : max(wanted, -clip.mediaStart), clip.duration - VideoAudioClip.minDuration)
        clip.startTime = moved == wanted ? max(0, sourceTime) : mapping.sourceTime(at: from + moved)
        if !clip.loops { clip.mediaStart = max(0, clip.mediaStart + moved) }
        clip.duration -= moved
    }
}
