import AVFoundation

enum VideoCompositionBuilder {
    /// A video-kind overlay's own asset plus the model timing needed to place
    /// it: source `startTime` (pre-trim, same clock as `pieces`), the
    /// output-clock `duration` it plays, and `mediaStart` trimming its head.
    struct OverlayInput {
        let id: UUID
        let asset: AVAsset
        let startTime: Double
        let duration: Double
        let mediaStart: Double
        /// When it began, on the composition's clock, for one that is already
        /// under way when the composition begins: before 0.
        var earlierStart: Double? = nil
    }

    /// Where a video overlay landed: its own composition track and the
    /// composition-clock instant it begins at.
    struct OverlayPlacement: Sendable {
        let trackID: CMPersistentTrackID
        let compStart: Double
    }

    /// One composition track that sounds, and what it carries: the mix
    /// gives each its volume by that (`VideoAudioMix`).
    struct SoundTrack {
        enum Source: Hashable, Sendable {
            /// The recording's own sound: its position among the `count`
            /// tracks a player plays. A take with both writes the microphone
            /// first, then system audio.
            case recording(index: Int, count: Int)
            /// A `VideoAudioClip` or `VideoInsertSegment` of the edit.
            case clip(UUID), insert(UUID)
            /// Sounds made by the editor itself, such as click sounds.
            case effects
        }
        let track: AVMutableCompositionTrack
        let source: Source
    }

    struct Result {
        let composition: AVMutableComposition
        let videoTrack: AVMutableCompositionTrack
        /// Every track that sounds: the recording's own, then added sounds.
        /// Preview and every export play exactly these, through `audioMix`.
        var sounds: [SoundTrack]
        var audioTracks: [AVMutableCompositionTrack] { sounds.map(\.track) }
        /// Volumes, fades and ducking of `audioTracks` on the composition's
        /// clock; nil plays each at unity.
        var audioMix: AVAudioMix? = nil
        let timeMap: [EffectsCompositionInstruction.TimeMapEntry]
        let frameDuration: CMTime
        /// Separately recorded camera, aligned to the source clock.
        var cameraTrack: AVMutableCompositionTrack? = nil
        /// Video overlays that got their own composition track, keyed by
        /// segment id. An overlay missing here was skipped (cut out, past the
        /// trim, or its media couldn't be read) — never fails the whole build.
        var overlayPlacements: [UUID: OverlayPlacement] = [:]
        /// When the overlays began that are already under way when this
        /// timeline does: before 0, on its clock.
        var overlaysUnderWay: [UUID: Double] = [:]
        /// Where each insert plays, and the track a clip's frames come from
        /// (none when its file couldn't be read).
        var insertPlacements: [UUID: InsertPlacement] = [:]
        var duration: Double { composition.duration.seconds }
    }

    enum BuildError: LocalizedError {
        case invalidTimeline, missingVideo, unsupportedFreeze
        var errorDescription: String? {
            switch self {
            case .invalidTimeline: return "The edited recording contains an invalid time range."
            case .missingVideo: return "The source recording has no usable video track."
            case .unsupportedFreeze: return "The selected freeze frame could not be located in the source recording."
            }
        }
    }

    /// Constructs a privately owned composition. Every insert either succeeds
    /// or throws; a partial timeline must never be presented as a valid export.
    /// - Parameters:
    ///   - insertAudio: Whether inserted clips are heard; as the recording when
    ///     nil. Muting the recording leaves them their sound.
    ///   - microphone: Plays in place of the recording's first audio track, on
    ///     the same clock.
    static func build(asset: AVAsset, pieces: [VideoSpeeds.Piece], includeAudio: Bool,
                      sourceFrameDuration: CMTime? = nil, camera: AVAsset? = nil,
                      overlays: [OverlayInput] = [], holdsCameraEnds: Bool = false,
                      inserts: [InsertInput] = [], insertAudio: Bool? = nil,
                      microphone: AVAssetTrack? = nil) throws -> Result {
        guard let sourceVideo = asset.tracks(withMediaType: .video).first else { throw BuildError.missingVideo }
        guard !pieces.isEmpty else { throw BuildError.invalidTimeline }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid) else { throw BuildError.missingVideo }
        // Only what a player plays: never an alternate language or a
        // multi-track file's separate sources on top of its mix.
        var sourceAudio: [AVAssetTrack] = includeAudio
            ? PreparedVideoSource.playedAudioTracks(asset.tracks(withMediaType: .audio), isEnabled: { $0.isEnabled })
            : []
        if let microphone, !sourceAudio.isEmpty { sourceAudio[0] = microphone }
        let frameDuration = sourceFrameDuration ?? VideoFrameCadence.declaredDuration(in: asset.metadata)
            ?? VideoFrameCadence.Inspection(track: sourceVideo).duration()
        let timeScale = editingTimeScale(tracks: [sourceVideo] + sourceAudio, frameDuration: frameDuration)
        video.naturalTimeScale = timeScale
        video.preferredTransform = sourceVideo.preferredTransform
        let audio = try sourceAudio.map { source -> AVMutableCompositionTrack in
            guard let track = composition.addMutableTrack(withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid) else { throw BuildError.invalidTimeline }
            // Audio keeps its own sample clock. The editing timescale is
            // inflated toward 1 GHz for exact video endpoints, and an export
            // copies a composition track's naturalTimeScale straight into the
            // written mdhd. A ~1 GHz audio mdhd makes ffmpeg-family demuxers
            // read the edit list's priming media_time against the sample rate
            // instead of the media timescale, so the skip overshoots the track
            // and every frame is discarded: Discord, YouTube and browsers all
            // play the export silently while AVFoundation still sounds right.
            track.naturalTimeScale = source.naturalTimeScale > 0 ? source.naturalTimeScale : timeScale
            return track
        }
        // Keep every edited endpoint on the same compatible clock. With a
        // fixed 1 GHz clock, subtracting a 1/600-second endpoint can overflow
        // CMTime's timescale and round a valid final range past the source.
        let sourceStart = CMTimeConvertScale(sourceVideo.timeRange.start, timescale: timeScale,
                                            method: .roundTowardPositiveInfinity)
        let sourceEnd = CMTimeConvertScale(sourceVideo.timeRange.end, timescale: timeScale,
                                          method: .roundTowardNegativeInfinity)
        // The camera file starts at the screen recording's first frame, so
        // both share the source clock. Missing camera time stays empty.
        let cameraSource = camera?.tracks(withMediaType: .video).first
        let cameraTrack = cameraSource == nil ? nil
            : composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        cameraTrack?.naturalTimeScale = timeScale
        if let cameraSource { cameraTrack?.preferredTransform = cameraSource.preferredTransform }
        let cameraEnds = holdsCameraEnds ? cameraSource.map { CameraEnds(camera: $0, recording: sourceVideo) } : nil
        var cursor = CMTime.zero
        var map: [EffectsCompositionInstruction.TimeMapEntry] = []
        var insertSlots: [InsertSlot] = []
        for piece in pieces {
            guard piece.srcStart.isFinite, piece.srcEnd.isFinite, piece.compositionDuration.isFinite,
                  piece.srcStart >= 0, piece.srcEnd >= piece.srcStart, piece.compositionDuration > 0,
                  piece.srcEnd <= sourceVideo.timeRange.end.seconds + 0.000000001,
                  piece.compositionDuration < 9_000_000_000 else {
                throw BuildError.invalidTimeline
            }
            var duration = CMTime(seconds: piece.compositionDuration, preferredTimescale: timeScale)
            guard duration.isNumeric, duration.value > 0 else { throw BuildError.invalidTimeline }
            let start = CMTime(seconds: piece.heldTime ?? piece.srcStart, preferredTimescale: timeScale)
            let sourceRange: CMTimeRange
            if piece.holdsSource {
                guard piece.srcStart == piece.srcEnd else { throw BuildError.invalidTimeline }
                sourceRange = try frameRange(at: start, in: sourceVideo, fallbackDuration: frameDuration)
            } else {
                let end = CMTime(seconds: piece.srcEnd, preferredTimescale: timeScale)
                // A seconds-to-ticks conversion may round a rational endpoint
                // outward by a fraction of a nanosecond. Preserve exact track
                // boundaries rather than rejecting a valid full-length trim.
                let exactStart = abs(start.seconds - sourceVideo.timeRange.start.seconds) <= 0.000000001
                    ? sourceStart : start
                let exactEnd = abs(end.seconds - sourceVideo.timeRange.end.seconds) <= 0.000000001
                    ? sourceEnd : end
                sourceRange = CMTimeRange(start: exactStart, end: exactEnd)
                if piece.kind == .normal {
                    guard abs(piece.compositionDuration - piece.sourceDuration) <= 0.000000001 else {
                        throw BuildError.invalidTimeline
                    }
                    duration = sourceRange.duration
                }
            }
            guard sourceRange.duration.isNumeric, sourceRange.duration.value > 0,
                  CMTimeRangeContainsTimeRange(sourceVideo.timeRange, otherRange: sourceRange) else {
                throw BuildError.invalidTimeline
            }
            try video.insertTimeRange(sourceRange, of: sourceVideo, at: cursor)
            if CMTimeCompare(sourceRange.duration, duration) != 0 {
                // Insertion rounds a rational source interval to the track's
                // clock. Scale the interval actually inserted: using the
                // original 1/30 duration here can leave a nanosecond gap at
                // the next segment, which a compositor may request.
                let insertedRange = CMTimeRange(start: cursor, end: video.timeRange.end)
                video.scaleTimeRange(insertedRange, toDuration: duration)
            }
            if let cameraSource, let cameraTrack {
                // A freeze holds the camera's own frame at that instant; the
                // screen frame's interval can span many camera frames.
                let cameraRange = piece.holdsSource
                    ? (try? frameRange(at: start, in: cameraSource, fallbackDuration: CMTime(value: 1, timescale: 30)))
                    : nil
                appendCamera(source: cameraSource, destination: cameraTrack, range: cameraRange ?? sourceRange,
                             at: cursor, scaledDuration: duration, ends: cameraEnds)
            }
            for (source, destination) in zip(sourceAudio, audio) {
                if piece.holdsSource {
                    destination.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: duration))
                } else {
                    try appendAudio(source: source, destination: destination, range: sourceRange,
                                    at: cursor, scaledDuration: duration)
                }
            }
            let end = CMTimeAdd(cursor, duration)
            guard end.isNumeric else { throw BuildError.invalidTimeline }
            map.append(.init(compStart: cursor.seconds, compEnd: end.seconds,
                             sourceStart: piece.srcStart,
                             factor: piece.holdsSource ? 0 : sourceRange.duration.seconds / duration.seconds,
                             insertID: piece.insertID, heldTime: piece.heldTime))
            InsertSlot.add(piece.insertID, CMTimeRange(start: cursor, end: end), to: &insertSlots)
            cursor = end
        }
        // A track holding only empty edits (e.g. a trim that starts after the
        // recorded audio ends) makes AVFoundation fail the whole export with
        // -11800, so drop tracks that carry no audio.
        let sounds = audio.enumerated().compactMap { index, track -> SoundTrack? in
            if track.segments.contains(where: { !$0.isEmpty }) {
                return SoundTrack(track: track, source: .recording(index: index, count: audio.count))
            }
            composition.removeTrack(track)
            return nil
        }
        // Video overlays get their own track each, inserted once at the
        // composition instant their source `startTime` maps to — not through
        // the per-piece cut/speed/freeze loop above. Their audio is never
        // added, so it's muted by construction. A skipped overlay (cut out,
        // past the trim, unreadable media) simply has no entry in
        // `overlayPlacements`; it never fails the whole build.
        var overlayPlacements: [UUID: OverlayPlacement] = [:]
        for overlay in overlays {
            guard overlay.duration > 0,
                  let compStart = overlay.earlierStart ?? compositionTime(forSource: overlay.startTime, timeMap: map, afterInserts: true),
                  let overlaySource = overlay.asset.tracks(withMediaType: .video).first else { continue }
            let head = max(0, overlay.mediaStart)
            let requested = CMTimeRange(start: CMTime(seconds: head, preferredTimescale: overlaySource.naturalTimeScale),
                                        end: CMTime(seconds: head + overlay.duration, preferredTimescale: overlaySource.naturalTimeScale))
            let footage = CMTimeRangeGetIntersection(requested, otherRange: overlaySource.timeRange)
            // Never past the recording's last picture: a composition is as long
            // as its longest track, and exports write all of it. Files went on
            // after the end of the edit, silent, over a picture that stood still.
            let start = CMTime(seconds: max(0, compStart), preferredTimescale: timeScale)
            // What is over before the composition begins, and a tick more: a hair
            // less would begin with the picture before the right one.
            let over = compStart < 0 ? CMTimeAdd(CMTime(seconds: -compStart, preferredTimescale: timeScale), CMTime(value: 1, timescale: timeScale)) : .zero
            let from = CMTimeAdd(CMTimeConvertScale(footage.start, timescale: timeScale, method: .roundTowardPositiveInfinity), over)
            let to = CMTimeConvertScale(footage.end, timescale: timeScale, method: .roundTowardNegativeInfinity)
            let length = CMTimeMinimum(CMTimeSubtract(to, from), CMTimeSubtract(cursor, start))
            guard length.isNumeric, length.value > 0,
                  let oTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            oTrack.naturalTimeScale = timeScale
            oTrack.preferredTransform = overlaySource.preferredTransform
            do {
                try oTrack.insertTimeRange(CMTimeRange(start: from, duration: length), of: overlaySource, at: start)
                overlayPlacements[overlay.id] = OverlayPlacement(trackID: oTrack.trackID, compStart: compStart)
            } catch {
                composition.removeTrack(oTrack)
            }
        }
        let inserted = place(inserts, in: insertSlots, of: composition, timeScale: timeScale,
                             frameDuration: frameDuration, includeAudio: insertAudio ?? includeAudio)
        return Result(composition: composition, videoTrack: video, sounds: sounds + inserted.sounds,
                      timeMap: map, frameDuration: frameDuration, cameraTrack: cameraTrack,
                      overlayPlacements: overlayPlacements,
                      insertPlacements: inserted.placements)
    }

    /// Composition-clock time at which `sourceTime` plays, or `nil` if it
    /// falls inside a cut or past the trimmed timeline. Unlike zoom/censor/
    /// text (evaluated against source time every frame so they track content
    /// through speed ramps and freezes), an overlay's *own* timing starts at
    /// this single composition instant and then runs on the output clock —
    /// this is the one place that instant is computed, from the same
    /// `timeMap` the compositor uses to go the other direction.
    /// - Parameter afterInserts: Skips an insert at that very moment. Music
    ///   starts with an intro, but a picture placed over the recording would
    ///   be hidden under it.
    static func compositionTime(forSource sourceTime: Double,
                                timeMap: [EffectsCompositionInstruction.TimeMapEntry],
                                afterInserts: Bool = false) -> Double? {
        for entry in timeMap where !(afterInserts && entry.insertID != nil) {
            if entry.factor == 0 {
                // Freeze: a single held source instant spanning `compEnd - compStart`.
                if abs(sourceTime - entry.sourceStart) < 0.0001 { return entry.compStart }
                continue
            }
            let sourceEnd = entry.sourceStart + (entry.compEnd - entry.compStart) * entry.factor
            if sourceTime >= entry.sourceStart - 0.0001 && sourceTime < sourceEnd - 0.0001 {
                return entry.compStart + (sourceTime - entry.sourceStart) / entry.factor
            }
        }
        return nil
    }

    /// The camera's first and last frame, for the instant at either end of a
    /// take when only the screen was recorded: the camera delivers its first
    /// frame a moment after the screen does, and its last one a moment before.
    /// A layout that fills the frame would flash the recording there.
    struct CameraEnds {
        /// Longer gaps are a camera that really wasn't running.
        static let longest: Double = 0.25
        /// The part of the camera's track that has pictures.
        let pictures: CMTimeRange
        let first: CMTimeRange?
        let last: CMTimeRange?

        init(camera: AVAssetTrack, recording: AVAssetTrack) {
            let pictures = CameraEnds.pictures(of: camera)
            let covered = CameraEnds.covered(camera: camera, recording: recording).range
            let frame = CMTime(value: 1, timescale: 30)
            self.pictures = pictures
            first = covered.lowerBound < pictures.start.seconds
                ? try? frameRange(at: pictures.start, in: camera, fallbackDuration: frame) : nil
            last = covered.upperBound > pictures.end.seconds
                ? try? frameRange(at: pictures.end, in: camera, fallbackDuration: frame) : nil
        }

        /// The recorder's track starts with the screen's: that the camera came
        /// later is an empty edit in front of its first picture.
        static func pictures(of camera: AVAssetTrack) -> CMTimeRange {
            let filled = camera.segments.filter { !$0.isEmpty }.map(\.timeMapping.target)
            guard let first = filled.first else { return camera.timeRange }
            return filled.dropFirst().reduce(first) { CMTimeRangeGetUnion($0, otherRange: $1) }
        }

        /// Source seconds with a camera picture, and whether some of them are
        /// held frames.
        static func covered(camera: AVAssetTrack, recording: AVAssetTrack) -> (range: ClosedRange<Double>, isHeld: Bool) {
            let pictures = pictures(of: camera)
            let start = pictures.start.seconds, end = pictures.end.seconds
            let from = recording.timeRange.start.seconds, to = recording.timeRange.end.seconds
            guard start.isFinite, end.isFinite, end > start else { return (0...0, false) }
            let holdsFirst = start > from && start - from <= longest, holdsLast = end < to && to - end <= longest
            return ((holdsFirst ? from : start)...(holdsLast ? to : end), holdsFirst || holdsLast)
        }

        /// `missing` is on the source's clock.
        func frame(for missing: CMTimeRange) -> CMTimeRange? {
            if CMTimeCompare(missing.start, pictures.start) < 0 { return first }
            return CMTimeCompare(missing.start, pictures.end) >= 0 ? last : nil
        }
    }

    /// Camera time mirrors the screen: the same source range, scaled the same
    /// way. Parts the camera did not record are left empty (no bubble), except
    /// for the instants `ends` fills.
    private static func appendCamera(source: AVAssetTrack, destination: AVMutableCompositionTrack,
                                     range: CMTimeRange, at cursor: CMTime, scaledDuration: CMTime, ends: CameraEnds?) {
        /// `gap` is on the composition's clock, `missing` on the source's.
        func leaveOut(_ gap: CMTimeRange, missing: CMTimeRange) {
            guard let held = ends?.frame(for: missing),
                  (try? destination.insertTimeRange(held, of: source, at: gap.start)) != nil else {
                destination.insertEmptyTimeRange(gap)
                return
            }
            destination.scaleTimeRange(CMTimeRange(start: gap.start, end: destination.timeRange.end), toDuration: gap.duration)
        }
        let start = destination.timeRange.duration.isNumeric ? CMTimeAdd(destination.timeRange.start, destination.timeRange.duration) : .zero
        if CMTimeCompare(start, cursor) < 0 {
            destination.insertEmptyTimeRange(CMTimeRange(start: start, end: cursor))
        }
        let overlap = CMTimeRangeGetIntersection(range, otherRange: ends?.pictures ?? source.timeRange)
        guard overlap.isValid, overlap.duration.isNumeric, overlap.duration.value > 0,
              range.duration.seconds > 0 else {
            leaveOut(CMTimeRange(start: cursor, duration: scaledDuration), missing: range)
            return
        }
        let ratio = scaledDuration.seconds / range.duration.seconds
        let lead = CMTimeSubtract(overlap.start, range.start)
        let leadOut = CMTime(seconds: lead.seconds * ratio, preferredTimescale: scaledDuration.timescale)
        if leadOut.value > 0 {
            leaveOut(CMTimeRange(start: cursor, duration: leadOut), missing: CMTimeRange(start: range.start, end: overlap.start))
        }
        let at = CMTimeAdd(cursor, leadOut)
        do {
            try destination.insertTimeRange(overlap, of: source, at: at)
        } catch {
            destination.insertEmptyTimeRange(CMTimeRange(start: at, duration: overlap.duration))
        }
        let outDuration = CMTime(seconds: overlap.duration.seconds * ratio, preferredTimescale: scaledDuration.timescale)
        if CMTimeCompare(overlap.duration, outDuration) != 0, outDuration.value > 0 {
            destination.scaleTimeRange(CMTimeRange(start: at, duration: overlap.duration), toDuration: outDuration)
        }
        let end = CMTimeAdd(cursor, scaledDuration)
        let written = CMTimeAdd(destination.timeRange.start, destination.timeRange.duration)
        if CMTimeCompare(written, end) < 0 {
            leaveOut(CMTimeRange(start: written, end: end), missing: CMTimeRange(start: overlap.end, end: range.end))
        }
    }

    private static func editingTimeScale(tracks: [AVAssetTrack], frameDuration: CMTime) -> CMTimeScale {
        func gcd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
            var a = lhs, b = rhs
            while b != 0 { let remainder = a % b; a = b; b = remainder }
            return a
        }
        let limit: Int64 = 1_000_000_000
        // Prefer exact track boundaries, then include sample clocks wherever
        // a common timescale fits. Exotic incompatible clocks are rounded
        // inward at the source bounds by at most one high-resolution tick.
        let scales = tracks.flatMap { [$0.timeRange.start.timescale, $0.timeRange.duration.timescale] }
            + [frameDuration.timescale] + tracks.map(\.naturalTimeScale)
        var common: Int64 = 1
        for scale in scales where scale > 0 {
            let candidate = common / gcd(common, Int64(scale)) * Int64(scale)
            if candidate <= limit { common = candidate }
        }
        return CMTimeScale(common * (limit / common))
    }

    private static func appendAudio(source: AVAssetTrack, destination: AVMutableCompositionTrack,
                                    range: CMTimeRange, at cursor: CMTime, scaledDuration: CMTime) throws {
        var filled = range.start
        func leaveEmpty(until time: CMTime) {
            let gap = CMTimeSubtract(time, filled)
            guard gap.value > 0 else { return }
            destination.insertEmptyTimeRange(CMTimeRange(start: CMTimeAdd(cursor, CMTimeSubtract(filled, range.start)), duration: gap))
            filled = time
        }
        for stretch in PreparedVideoSource.soundStretches(source.segments, of: source.timeRange) {
            let sound = CMTimeRangeGetIntersection(range, otherRange: stretch)
            guard sound.isValid, sound.duration.isNumeric, sound.duration.value > 0 else { continue }
            leaveEmpty(until: sound.start)
            try destination.insertTimeRange(sound, of: source, at: CMTimeAdd(cursor, CMTimeSubtract(sound.start, range.start)))
            filled = sound.end
        }
        leaveEmpty(until: range.end)
        if CMTimeCompare(range.duration, scaledDuration) != 0 {
            destination.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: scaledDuration)
        }
    }

    /// Locate the whole presentation interval of one actual frame, including
    /// VFR and non-keyframes. Stretching a guessed 1/600-second slice could
    /// straddle the next frame or fail to contain a sample at all.
    nonisolated static func frameRange(at time: CMTime, in track: AVAssetTrack,
                                       fallbackDuration: CMTime) throws -> CMTimeRange {
        // A cursor counts on the clock of the file's samples. That isn't the
        // track's when a movie was trimmed without being written again, and
        // still holds pictures from before its start, or when its picture
        // starts late.
        let edits = track.segments.filter { !$0.isEmpty }.map(\.timeMapping)
        let edit = edits.last { CMTimeCompare($0.target.start, time) <= 0 } ?? edits.first
        func map(_ time: CMTime, from: CMTimeRange?, to: CMTimeRange?) -> CMTime {
            guard let from, let to, from != to else { return time }
            guard from.duration != to.duration else { return CMTimeAdd(to.start, CMTimeSubtract(time, from.start)) }
            return CMTimeMapTimeFromRangeToRange(time, fromRange: from, toRange: to)
        }
        // Source seconds originate in UI/model Doubles. Snap a sub-nanosecond
        // conversion error at an exact frame boundary to that frame.
        let nanosecond = CMTime(value: 1, timescale: 1_000_000_000)
        var query = CMTimeAdd(map(time, from: edit?.target, to: edit?.source), nanosecond)
        // At the end the last frame is up, not one that was trimmed away.
        if let source = edit?.source { query = CMTimeMinimum(query, CMTimeSubtract(source.end, nanosecond)) }
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: query) else { throw BuildError.unsupportedFreeze }
        while CMTimeCompare(cursor.presentationTimeStamp, query) > 0 {
            guard cursor.stepInPresentationOrder(byCount: -1) != 0 else { break }
        }
        var end: CMTime
        while true {
            guard let next = cursor.copy() as? AVSampleCursor else { throw BuildError.unsupportedFreeze }
            if next.stepInPresentationOrder(byCount: 1) == 0 {
                let duration = cursor.currentSampleDuration
                end = CMTimeAdd(cursor.presentationTimeStamp,
                    duration.isNumeric && duration.value > 0 ? duration : fallbackDuration)
                break
            }
            end = next.presentationTimeStamp
            if CMTimeCompare(end, query) > 0 { break }
            guard cursor.stepInPresentationOrder(byCount: 1) != 0 else { break }
        }
        let shown = CMTimeRange(start: map(cursor.presentationTimeStamp, from: edit?.source, to: edit?.target),
                                end: map(end, from: edit?.source, to: edit?.target))
        return CMTimeRangeGetIntersection(edit?.target ?? track.timeRange, otherRange: shown)
    }
}
