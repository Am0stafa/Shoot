import CoreGraphics
import Foundation

/// Keeps the way the window of a filled canvas goes, and works it out again
/// only when something it depends on changed. The document owns it, so the
/// preview and every export read the same one.
@MainActor
final class VideoFollowPaths {
    private struct Key: Equatable {
        var window: VideoFillWindow
        var position: CGPoint
        var track: UUID
        var runs: [VideoFollowPathBuilder.Run]
        var deadZone: Double
        var zooms: [CameraPathBuilder.Zoom]
        var connectsZooms: Bool
        var loop: ClosedRange<Double>?
    }

    private var latest: (key: Key, path: VideoFollowPath)?

    /// Where the window is, or nil when the recording doesn't fill the canvas.
    /// - Parameters:
    ///   - zooms: As they are drawn on `layout`.
    ///   - track: The pointer to follow; nil when the recording has none.
    func path(for project: VideoProject, layout: VideoSceneLayout, zooms: [CameraPathBuilder.Zoom],
              track: CursorTrack?, duration: Double) -> VideoFollowPath? {
        guard let window = layout.fill else { return nil }
        let look = project.look
        guard look.frame.followsPointer, let track, !track.isEmpty else {
            return VideoFollowPath(window: window, at: look.frame.windowPosition)
        }
        let loop = look.cursor.loopToStart && project.trimEnd > project.trimStart ? project.trimStart...project.trimEnd : nil
        let key = Key(window: window, position: look.frame.windowPosition, track: track.stamp,
                      runs: Self.runs(of: project, duration: duration, takes: track.stretches.map(\.start)),
                      deadZone: look.zoom.followDeadZone, zooms: zooms, connectsZooms: look.zoom.connectZooms, loop: loop)
        if let latest, latest.key == key { return latest.path }
        let path = VideoFollowPathBuilder.build(.init(
            window: window, position: key.position, track: track, runs: key.runs, deadZone: key.deadZone, zooms: zooms,
            connectsZooms: key.connectsZooms, loop: loop))
        latest = (key, path)
        return path
    }

    /// The parts of the recording that play without a jump. What was trimmed
    /// away has its own: the playhead can be there too.
    /// - Parameter takes: Where the takes of a joined recording start.
    static func runs(of project: VideoProject, duration: Double, takes: [Double] = []) -> [VideoFollowPathBuilder.Run] {
        let end = max(project.trimEnd, duration)
        var runs: [VideoFollowPathBuilder.Run] = []
        for (from, to) in [(0, project.trimStart), (project.trimStart, project.trimEnd), (project.trimEnd, end)] {
            let kept = VideoCuts.keptRanges(trimStart: from, trimEnd: to, cuts: project.cuts)
            for (index, range) in kept.enumerated() {
                var start: VideoFollowPathBuilder.Run.Start = index == 0 ? .fresh : .cut
                if index == 0, from == project.trimEnd, range.0 == from { start = .goesOn }
                let borders = takes.filter { $0 > range.0 + CursorRecording.cutTolerance && $0 < range.1 - CursorRecording.cutTolerance }
                // A cut that ends where another take starts leads into it.
                if start == .cut, takes.contains(where: { $0 > kept[index - 1].1 - CursorRecording.cutTolerance
                                                          && $0 <= range.0 + CursorRecording.cutTolerance }) { start = .fresh }
                let points = [range.0] + borders + [range.1]
                for (number, part) in zip(points, points.dropFirst()).enumerated() {
                    let pieces = VideoSpeeds.pieces(keptRanges: [part], speeds: project.speeds)
                        .map { VideoFollowPathBuilder.Run.Piece(start: $0.srcStart, end: $0.srcEnd, rate: $0.factor) }
                    runs.append(.init(start: number == 0 ? start : .fresh, pieces: pieces))
                }
            }
        }
        return runs
    }
}
