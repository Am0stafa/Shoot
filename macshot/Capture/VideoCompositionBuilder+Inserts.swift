import AVFoundation

/// Clips shown between two moments of the recording: their pictures and
/// sound, placed where the timeline holds the recording for them.
extension VideoCompositionBuilder {

    /// The media of one insert.
    struct InsertInput {
        let id: UUID
        /// The clip's file; nil for a still and for a file that is gone.
        let asset: AVAsset?
        /// Seconds skipped at the head of the clip.
        let mediaStart: Double
    }

    /// Where an insert plays on the composition's clock.
    struct InsertPlacement: Sendable, Equatable {
        let compStart: Double
        let compEnd: Double
        /// The track a clip's frames come from. Nil for a still, and for a
        /// clip that couldn't be read: the recording's held frame shows then.
        var trackID: CMPersistentTrackID? = nil
    }

    /// One insert's exact interval; the timeline may hold two different
    /// frames of the recording under it, in two pieces.
    struct InsertSlot {
        let id: UUID
        var range: CMTimeRange

        static func add(_ id: UUID?, _ range: CMTimeRange, to slots: inout [InsertSlot]) {
            guard let id else { return }
            if let last = slots.last, last.id == id, CMTimeCompare(last.range.end, range.start) == 0 {
                slots[slots.count - 1].range = CMTimeRange(start: last.range.start, end: range.end)
            } else {
                slots.append(InsertSlot(id: id, range: range))
            }
        }
    }

    /// Adds the clips' tracks. Nothing here fails the build: an unreadable
    /// clip simply has no track, and the edit keeps its length.
    ///
    /// All clips share two video tracks, however many recordings are joined:
    /// every track keeps a decoder open. One would do if clips never met, but
    /// a clip that dissolves in shows the previous one's last frame under it,
    /// so that frame is held on past its end (`tail`).
    ///
    /// Each clip's sound gets tracks of its own, because the mix sets one
    /// volume per track.
    static func place(_ inserts: [InsertInput], in slots: [InsertSlot], of composition: AVMutableComposition,
                      timeScale: CMTimeScale, frameDuration: CMTime, includeAudio: Bool)
        -> (placements: [UUID: InsertPlacement], sounds: [SoundTrack]) {
        var placements: [UUID: InsertPlacement] = [:]
        var sounds: [SoundTrack] = []
        var pictures: [AVMutableCompositionTrack] = []
        for (index, slot) in slots.enumerated() {
            placements[slot.id] = InsertPlacement(compStart: slot.range.start.seconds, compEnd: slot.range.end.seconds)
            guard let input = inserts.first(where: { $0.id == slot.id }), let asset = input.asset else { continue }
            let head = max(0, input.mediaStart)
            guard let source = asset.tracks(withMediaType: .video).first else { continue }
            let next = index + 1 < slots.count && CMTimeCompare(slots[index + 1].range.start, slot.range.end) == 0
                ? slots[index + 1] : nil
            let end = CMTimeAdd(slot.range.end, next.map { tail(under: $0) } ?? .zero)
            guard let track = pictures.first(where: { CMTimeCompare($0.timeRange.end, slot.range.start) <= 0 })
                    ?? composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            track.naturalTimeScale = timeScale
            guard placePicture(of: source, from: head, on: track, in: CMTimeRange(start: slot.range.start, end: end),
                               playing: slot.range.duration, frameDuration: frameDuration) else {
                if track.segments.allSatisfy(\.isEmpty) { composition.removeTrack(track); pictures.removeAll { $0 === track } }
                continue
            }
            if !pictures.contains(where: { $0 === track }) { pictures.append(track) }
            placements[slot.id]?.trackID = track.trackID
            guard includeAudio else { continue }
            let played = PreparedVideoSource.playedAudioTracks(asset.tracks(withMediaType: .audio), isEnabled: { $0.isEnabled })
            for sound in played {
                if let track = placeSound(of: sound, from: head, in: slot.range, of: composition) {
                    sounds.append(SoundTrack(track: track, source: .insert(slot.id)))
                }
            }
        }
        return (placements, sounds)
    }

    /// How long a clip's last frame has to stay available after its end, for
    /// the insert that follows it at once to dissolve over. From lengths only:
    /// `transition` is drawn, and changing it must not rebuild the timeline.
    private static func tail(under next: InsertSlot) -> CMTime {
        CMTimeMinimum(CMTimeMultiplyByRatio(next.range.duration, multiplier: 1, divisor: 2),
                      CMTime(seconds: VideoInsertSegment.maxTransition, preferredTimescale: next.range.duration.timescale))
    }

    /// Puts the footage from `head` on `track` over `range`, of which the
    /// first `length` is the clip's own time. Footage that starts late or
    /// ends early (a movie whose sound runs longer than its picture, a file
    /// replaced by a shorter one) holds its first or last frame, so the
    /// recording never flashes through.
    private static func placePicture(of source: AVAssetTrack, from head: Double, on track: AVMutableCompositionTrack,
                                     in range: CMTimeRange, playing length: CMTime, frameDuration: CMTime) -> Bool {
        // The file's own clock: a trim that lies on a frame stays on it.
        let clock = source.naturalTimeScale > 0 ? source.naturalTimeScale : range.start.timescale
        let start = CMTime(seconds: head, preferredTimescale: clock)
        let footage = CMTimeRangeGetIntersection(CMTimeRange(start: start, duration: length), otherRange: source.timeRange)
        let hasFootage = footage.isValid && footage.duration.isNumeric && footage.duration.value > 0
        func hold(_ time: CMTime, at cursor: CMTime, for duration: CMTime) {
            guard duration.value > 0,
                  let frame = try? frameRange(at: time, in: source, fallbackDuration: frameDuration),
                  frame.duration.isNumeric, frame.duration.value > 0,
                  (try? track.insertTimeRange(frame, of: source, at: cursor)) != nil else { return }
            track.scaleTimeRange(CMTimeRange(start: cursor, end: track.timeRange.end), toDuration: duration)
        }
        do {
            var cursor = range.start
            if hasFootage {
                let lead = CMTimeSubtract(footage.start, start)
                if lead.seconds > VideoInsertPlan.sameMoment {
                    hold(footage.start, at: cursor, for: CMTimeConvertScale(lead, timescale: range.start.timescale, method: .default))
                    cursor = CMTimeAdd(cursor, CMTimeConvertScale(lead, timescale: range.start.timescale, method: .default))
                }
                try track.insertTimeRange(footage, of: source, at: cursor)
                let end = track.timeRange.end
                // A rounding error isn't worth a segment of its own: a gap of
                // a nanosecond can still be the instant a frame is asked for.
                if abs(CMTimeSubtract(range.end, end).seconds) <= VideoInsertPlan.sameMoment {
                    track.scaleTimeRange(CMTimeRange(start: cursor, end: end), toDuration: CMTimeSubtract(range.end, cursor))
                    return true
                }
                cursor = end
            }
            let last = CMTimeSubtract(hasFootage ? footage.end : source.timeRange.end,
                                      CMTime(seconds: VideoInsertPlan.justBefore, preferredTimescale: 1_000_000))
            hold(last, at: cursor, for: CMTimeSubtract(range.end, cursor))
            return track.segments.contains { !$0.isEmpty && CMTimeCompare($0.timeMapping.target.end, range.start) > 0 }
        } catch {
            return false
        }
    }

    /// A clip's sound under its pictures, never past them: a sample more at
    /// the very end of an edit would ask for one more frame.
    private static func placeSound(of source: AVAssetTrack, from head: Double, in range: CMTimeRange,
                                   of composition: AVMutableComposition) -> AVMutableCompositionTrack? {
        // Its own sample clock, like the recording's audio (see `build`).
        let clock = source.naturalTimeScale > 0 ? source.naturalTimeScale : 48_000
        let start = CMTime(seconds: head, preferredTimescale: clock)
        let length = CMTimeConvertScale(range.duration, timescale: clock, method: .roundTowardZero)
        let sounds = PreparedVideoSource.soundStretches(source.segments, of: source.timeRange)
            .map { CMTimeRangeGetIntersection(CMTimeRange(start: start, duration: length), otherRange: $0) }
            .filter { $0.isValid && $0.duration.isNumeric && $0.duration.value > 0 }
        guard !sounds.isEmpty,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }
        track.naturalTimeScale = clock
        do {
            for sound in sounds {
                try track.insertTimeRange(sound, of: source, at: CMTimeAdd(range.start, CMTimeSubtract(sound.start, start)))
            }
        } catch {
            composition.removeTrack(track)
            return nil
        }
        if CMTimeCompare(track.timeRange.end, range.end) > 0 {
            track.removeTimeRange(CMTimeRange(start: range.end, end: track.timeRange.end))
        }
        return track
    }
}

extension VideoCompositionBuilder.Result {
    /// The tracks inserted clips play from, each once.
    var insertTracks: [AVAssetTrack] {
        Set(insertPlacements.values.compactMap(\.trackID)).sorted().compactMap { composition.track(withTrackID: $0) }
    }
}
