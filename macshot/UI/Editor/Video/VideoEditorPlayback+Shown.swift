import AVFoundation

/// Which frame of the recording the preview shows. The playhead alone can't
/// tell: measured with takes whose frames don't start on the preview's grid,
/// four of ten pauses left the frame before the playhead's on screen.
extension VideoEditorPlayback {
    /// The moment of the recording that is in the picture, or is about to be
    /// after a seek; nil when there is none.
    ///
    /// After a seek or an edit that is the playhead's. After playing it is the
    /// last frame's that was drawn. With the playhead in a part that is cut
    /// out, it is on the side of the cut that the player shows.
    var shownSourceTime: Double? {
        guard let item = player.currentItem,
              let instruction = item.videoComposition?.instructions.first as? EffectsCompositionInstruction else { return nil }
        let drawn: CMTime
        if let coming = pendingSeek ?? seekTarget {
            drawn = coming
        } else {
            let now = item.currentTime()
            drawn = (item.customVideoCompositor as? EffectsVideoCompositor)?.drawn.last(upTo: now) ?? now
        }
        guard let composition = item.asset as? AVComposition else { return drawn.seconds }
        // As the player looks it up, to the tick: at a cut a rounding error is
        // the difference between two places far apart.
        let pieces = composition.track(withTrackID: instruction.videoTrackID)?.segments.filter { !$0.isEmpty } ?? []
        guard let piece = pieces.last(where: { CMTimeCompare($0.timeMapping.target.start, drawn) <= 0 }) else { return nil }
        let source = piece.timeMapping.source, target = piece.timeMapping.target
        guard target.containsTime(drawn) else { return max(source.start.seconds, source.end.seconds - 0.000_1) }
        return CMTimeMapTimeFromRangeToRange(drawn, fromRange: target, toRange: source).seconds
    }

    /// When to follow a cover from: the frame in which the user sees it where it
    /// has to be. That is the one in the picture while the item plays there, and
    /// its first one when the playhead is somewhere else.
    /// - Parameter takeStarts: Where the takes of a joined recording start.
    func startOfFollowing(_ cover: VideoCensorSegment, takeStarts: [Double]) -> Double {
        let time = currentSourceTime
        guard currentInsert == nil, time >= cover.startTime, time < cover.endTime else { return cover.startTime }
        guard let shown = shownSourceTime else { return time }
        // At a cut from one take to another the picture can be of the take
        // before, where nothing of what the item covers is.
        return takeStarts.contains { min(shown, time) < $0 && $0 <= max(shown, time) } ? time : shown
    }
}
