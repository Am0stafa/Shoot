import Foundation

/// Changes to a sound that touch more than one of its values.
extension VideoAudioClip {

    /// Plays to the end of its file; what lies there decides its length.
    private var playsToTheEndOfItsFile: Bool { !loops && duration >= maxDuration - 0.01 }

    /// Skips more or less of the file. The sound keeps its place and plays
    /// for `length`, or as long as the rest of the file lasts.
    func setMediaStart(_ seconds: Double, keeping length: Double) {
        mediaStart = min(max(0, seconds), max(0, mediaDuration - Self.minDuration))
        duration = min(max(Self.minDuration, length), maxDuration)
    }

    /// Starting over when the file ends is for filling a video: a sound that
    /// ended with its file then plays for the `remaining` seconds of the edit.
    /// Without it a sound ends with its file again.
    func setLoops(_ on: Bool, remaining: Double) {
        guard on != loops else { return }
        if on, playsToTheEndOfItsFile { duration = max(duration, remaining) }
        loops = on
        duration = min(duration, maxDuration)
    }

    /// Plays another file in its place, as loud and with the same fades. A
    /// sound that ended with its old file ends with the new one.
    func replaceFile(_ fileName: String, displayName: String, mediaDuration: Double) {
        let whole = playsToTheEndOfItsFile
        self.fileName = fileName
        self.displayName = displayName
        self.mediaDuration = mediaDuration
        setMediaStart(mediaStart < mediaDuration - Self.minDuration ? mediaStart : 0,
                      keeping: whole ? .greatestFiniteMagnitude : duration)
    }
}
