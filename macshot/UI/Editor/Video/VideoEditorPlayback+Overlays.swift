import Foundation

/// An overlay runs on the edit's clock: over a freeze it plays and moves on
/// while the recording under it stands still. What the panel, the stage and the
/// timeline do to it has to go by that clock too. Going by the recording's,
/// every keyframe set during a freeze landed where the freeze begins.
extension VideoEditorPlayback {
    /// Seconds since `overlay` appeared, as far as it plays.
    func localTime(of overlay: VideoOverlaySegment) -> Double {
        let local = currentCompositionTime - compositionTime(forSource: overlay.startTime)
        guard local.isFinite, overlay.duration.isFinite else { return 0 }
        return min(max(0, local), max(0, overlay.duration))
    }

    /// Shows `overlay` as it is `time` seconds after it appeared.
    func seek(to time: Double, of overlay: VideoOverlaySegment) {
        seek(toComposition: compositionTime(forSource: overlay.startTime) + time)
    }
}

extension VideoEditorWindowController {
    func timeline(_ timeline: VideoTimelineView, show overlay: VideoOverlaySegment, at time: Double) {
        playback.seek(to: time, of: overlay)
    }
}
