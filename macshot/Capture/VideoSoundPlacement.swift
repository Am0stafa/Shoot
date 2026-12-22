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

    /// The part of a file its tracks sound in. They share it, so a file with
    /// several of them, such as another recording, keeps them together.
    nonisolated static func soundingRange(of tracks: [AVAssetTrack]) -> CMTimeRange {
        tracks.dropFirst().reduce(tracks.first?.timeRange ?? .zero) { CMTimeRangeGetUnion($0, otherRange: $1.timeRange) }
    }

    /// The kept moments of a timeline as the compositor sees them, without
    /// building a composition.
    static func timeMap(of pieces: [VideoSpeeds.Piece]) -> [TimeMapEntry] {
        var cursor = 0.0
        return pieces.map { piece in
            defer { cursor += piece.compositionDuration }
            // Without source time of its own, a piece holds the recording.
            return TimeMapEntry(compStart: cursor, compEnd: cursor + piece.compositionDuration, sourceStart: piece.srcStart,
                                factor: piece.sourceDuration > 0 ? piece.factor : 0)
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

    /// The part of the preview's composition, which holds the whole recording,
    /// that is the edit: as long as an export, and starting where one does.
    static func editRange(of project: VideoProject, timeMap: [TimeMapEntry]) -> ClosedRange<Double> {
        let start = nextKeptMoment(from: project.trimStart, in: timeMap)?.composition ?? timeMap.last?.compEnd ?? 0
        let pieces = VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
        return start...start + VideoSpeeds.totalCompositionDuration(pieces)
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
            let file = soundingRange(of: sound.tracks)
            var plays: Double?
            for source in sound.tracks {
                guard let (track, stop) = insert(source, of: sound, file: file, at: start, until: end, in: result.composition) else { continue }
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
    private static func insert(_ source: AVAssetTrack, of sound: Sound, file: CMTimeRange, at start: Double, until end: CMTime,
                               in composition: AVMutableComposition) -> (AVMutableCompositionTrack, Double)? {
        // The file's own sample clock: an export writes a lone track with it,
        // and players skip or drop samples when it isn't one (see
        // `VideoCompositionBuilder.build`).
        let rate = source.naturalTimeScale
        let timescale = (8_000...192_000).contains(rate) ? rate : CMTimeScale(AudioMixdown.sampleRate)
        func ticks(_ time: CMTime, _ rounding: CMTimeRoundingMethod) -> CMTime {
            CMTimeConvertScale(time, timescale: timescale, method: rounding)
        }
        let begin = ticks(CMTime(seconds: start, preferredTimescale: 1_000_000_000), .roundHalfAwayFromZero)
        // Never past the picture: an export is exactly as long as its edit.
        let stop = CMTimeMinimum(CMTimeAdd(begin, CMTime(seconds: sound.duration, preferredTimescale: timescale)),
                                 ticks(end, .roundTowardNegativeInfinity))
        // What one round plays: from the sound's start in the file to the
        // file's end, and this track's part of it.
        let head = ticks(CMTimeAdd(file.start, CMTime(seconds: max(0, sound.mediaStart), preferredTimescale: timescale)), .roundHalfAwayFromZero)
        let round = CMTimeSubtract(ticks(file.end, .roundTowardNegativeInfinity), head)
        let media = CMTimeRange(start: CMTimeMaximum(head, ticks(source.timeRange.start, .roundAwayFromZero)),
                                end: ticks(source.timeRange.end, .roundTowardNegativeInfinity))
        guard round.isNumeric, media.duration.isNumeric, media.duration.value > 0, CMTimeCompare(begin, stop) < 0,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }
        track.naturalTimeScale = timescale
        var cursor = begin
        for index in 0..<(sound.loops && round.seconds >= shortestLoop ? mostRepeats : 1) {
            let from = CMTimeAdd(CMTimeAdd(begin, CMTimeMultiply(round, multiplier: Int32(index))), CMTimeSubtract(media.start, head))
            guard CMTimeCompare(from, stop) < 0 else { break }
            let piece = CMTimeRange(start: media.start, duration: CMTimeMinimum(media.duration, CMTimeSubtract(stop, from)))
            do {
                try track.insertTimeRange(piece, of: source, at: from)
            } catch {
                composition.removeTrack(track)
                return nil
            }
            cursor = CMTimeAdd(from, piece.duration)
        }
        guard CMTimeCompare(cursor, begin) > 0 else {
            composition.removeTrack(track)
            return nil
        }
        return (track, cursor.seconds)
    }
}
