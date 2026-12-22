import AVFoundation

/// Where added sounds land on the edited timeline, and their tracks in its
/// composition.
///
/// A sound starts when the edit reaches its place in the recording and then
/// plays in real time: cuts, speed changes and freezes under it neither chop
/// nor stretch it. When its place is cut out or trimmed away it starts at the
/// next moment the edit keeps, unless it would have been over by then. It
/// ends with the edit at the latest.
enum VideoSoundPlacement {
    typealias TimeMapEntry = EffectsCompositionInstruction.TimeMapEntry

    /// A sound to place: a `VideoAudioClip` and the tracks its file plays.
    struct Sound {
        let id: UUID
        let tracks: [AVAssetTrack]
        let startTime: Double
        let duration: Double
        let mediaStart: Double
        let loops: Bool

        init(clip: VideoAudioClip, tracks: [AVAssetTrack]) {
            id = clip.id
            self.tracks = tracks
            startTime = clip.startTime
            duration = clip.duration
            mediaStart = clip.mediaStart
            loops = clip.loops
        }
    }

    /// The kept moments of a timeline as the compositor sees them, without
    /// building a composition.
    static func timeMap(of pieces: [VideoSpeeds.Piece]) -> [TimeMapEntry] {
        var cursor = 0.0
        return pieces.map { piece in
            defer { cursor += piece.compositionDuration }
            return TimeMapEntry(compStart: cursor, compEnd: cursor + piece.compositionDuration, sourceStart: piece.srcStart,
                                factor: piece.kind == .freeze ? 0 : piece.factor)
        }
    }

    /// The first moment at or after `sourceTime` that a timeline keeps, on
    /// both clocks. A held frame counts from the start of its hold.
    static func nextKeptMoment(from sourceTime: Double, in timeMap: [TimeMapEntry]) -> (source: Double, composition: Double)? {
        for entry in timeMap {
            if entry.factor == 0 {
                guard sourceTime <= entry.sourceStart + 0.0001 else { continue }
                return (max(sourceTime, entry.sourceStart), entry.compStart)
            }
            let sourceEnd = entry.sourceStart + (entry.compEnd - entry.compStart) * entry.factor
            guard sourceTime < sourceEnd - 0.0001 else { continue }
            guard sourceTime > entry.sourceStart else { return (entry.sourceStart, entry.compStart) }
            return (sourceTime, entry.compStart + (sourceTime - entry.sourceStart) / entry.factor)
        }
        return nil
    }

    /// When a sound starts on the composition's clock; nil when it isn't heard.
    /// - Parameter trimStart: Where the edit starts. The preview's composition
    ///   holds the recording before it as well.
    static func start(ofSoundAt startTime: Double, lasting duration: Double, trimStart: Double,
                      timeMap: [TimeMapEntry]) -> Double? {
        guard duration > 0, let moment = nextKeptMoment(from: max(startTime, trimStart), in: timeMap),
              moment.source <= startTime + 0.0001 || startTime + duration > moment.source else { return nil }
        return moment.composition
    }

    /// The part of a composition between the trim handles: what plays and
    /// what an export contains.
    static func editRange(trim: ClosedRange<Double>, timeMap: [TimeMapEntry]) -> ClosedRange<Double> {
        let mapping = VideoTimelineMapping(entries: timeMap)
        let start = mapping.compositionTime(at: trim.lowerBound)
        return start...max(start, mapping.compositionTime(at: trim.upperBound))
    }

    /// Shorter loops would only buzz, and thousands of them slow the player.
    private static let shortestLoop = 0.05
    private static let mostRepeats = 20_000

    /// Adds a track per sound to a timeline and returns when each plays, on
    /// the composition's clock and within `edit`. A sound that can't be
    /// placed is left out; it never fails the timeline.
    static func add(_ sounds: [Sound], to result: inout VideoCompositionBuilder.Result, trimStart: Double,
                    edit: ClosedRange<Double>) -> [UUID: ClosedRange<Double>] {
        let end = result.composition.duration
        var placed: [UUID: ClosedRange<Double>] = [:]
        for sound in sounds {
            guard let start = start(ofSoundAt: sound.startTime, lasting: sound.duration, trimStart: trimStart, timeMap: result.timeMap) else { continue }
            var plays: Double?
            for source in sound.tracks {
                guard let (track, stop) = insert(source, of: sound, at: start, until: end, in: result.composition) else { continue }
                result.sounds.append(.init(track: track, source: .clip(sound.id)))
                plays = max(plays ?? 0, stop)
            }
            guard let plays else { continue }
            let from = min(max(start, edit.lowerBound), edit.upperBound)
            placed[sound.id] = from...max(from, min(plays, edit.upperBound))
        }
        return placed
    }

    /// One track of a sound's file, over and over when it loops. Returns the
    /// new track and when it goes silent.
    private static func insert(_ source: AVAssetTrack, of sound: Sound, at start: Double, until end: CMTime,
                               in composition: AVMutableComposition) -> (AVMutableCompositionTrack, Double)? {
        // The file's own sample clock: an export writes a lone track with it,
        // and players skip or drop samples when it isn't one (see
        // `VideoCompositionBuilder.build`).
        let rate = source.naturalTimeScale
        let timescale = (8_000...192_000).contains(rate) ? rate : CMTimeScale(AudioMixdown.sampleRate)
        func ticks(_ time: CMTime, _ rounding: CMTimeRoundingMethod) -> CMTime {
            CMTimeConvertScale(time, timescale: timescale, method: rounding)
        }
        var cursor = ticks(CMTime(seconds: start, preferredTimescale: 1_000_000_000), .roundHalfAwayFromZero)
        // Never past the picture: an export is exactly as long as its edit.
        let stop = CMTimeMinimum(CMTimeAdd(cursor, CMTime(seconds: sound.duration, preferredTimescale: timescale)),
                                 ticks(end, .roundTowardNegativeInfinity))
        let head = CMTimeAdd(source.timeRange.start, CMTime(seconds: max(0, sound.mediaStart), preferredTimescale: timescale))
        let media = CMTimeRange(start: ticks(head, .roundHalfAwayFromZero),
                                end: ticks(source.timeRange.end, .roundTowardNegativeInfinity))
        guard media.duration.isNumeric, media.duration.value > 0, CMTimeCompare(cursor, stop) < 0,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }
        track.naturalTimeScale = timescale
        let loops = sound.loops && media.duration.seconds >= shortestLoop
        var repeats = 0
        repeat {
            let piece = CMTimeRange(start: media.start, duration: CMTimeMinimum(media.duration, CMTimeSubtract(stop, cursor)))
            do {
                try track.insertTimeRange(piece, of: source, at: cursor)
            } catch {
                composition.removeTrack(track)
                return nil
            }
            cursor = CMTimeAdd(cursor, piece.duration)
            repeats += 1
        } while loops && CMTimeCompare(cursor, stop) < 0 && repeats < mostRepeats
        return (track, cursor.seconds)
    }
}
