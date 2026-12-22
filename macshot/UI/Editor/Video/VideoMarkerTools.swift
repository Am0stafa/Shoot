import CoreGraphics
import Foundation

extension VideoMarker {
    /// The moments marked while recording the take at `movie`, for a new
    /// project: afterwards they are the project's own, and one that was
    /// deleted there doesn't come back.
    static func recorded(besides movie: URL, lasting duration: Double) -> [VideoMarker] {
        (RecordingMarkers.load(forMovie: movie)?.markers ?? []).filter { $0.time <= duration }.map { VideoMarker(time: $0.time) }
    }
}

/// What markers are good for besides coming back to them.
extension VideoEditorDocument {

    /// The stretches of the edit without a cut or a join between two takes.
    private var unbroken: [(Double, Double)] {
        MarkerZoomPlanner.unbroken(VideoCuts.keptRanges(trimStart: project.trimStart, trimEnd: project.trimEnd, cuts: project.cuts),
                                   joins: recording.map { DullPartFinder.joins(in: $0) } ?? [])
    }

    /// The zoom that shows a moment.
    func zoom(at time: Double) -> VideoZoomSegment? {
        project.zooms.first { $0.startTime <= time && time < $0.endTime }
    }

    /// Zooms to where the pointer was at each of `moments` that no zoom shows
    /// yet, as one undo step.
    /// - Returns: The new zooms, in order. Moments close together share one,
    ///   and one that is cut out or has no room beside other zooms gets none.
    @discardableResult
    func addZooms(at moments: [Double]) -> [UUID] {
        let plans = MarkerZoomPlanner.plans(at: moments, kept: unbroken, zooms: project.zooms.map { ($0.startTime, $0.endTime) })
        guard !plans.isEmpty else { return [] }
        let track = cursorTrack(onReady: {})
        let style = project.look.zoom, level = defaultZoomLevel
        let zooms = plans.map { plan -> VideoZoomSegment in
            // The track knows where a joined take has no pointer.
            let pointer = track.map { $0.position(at: plan.marker) } ?? recording?.rawPosition(at: plan.marker)
            return VideoZoomSegment(startTime: plan.start, endTime: plan.end, zoomLevel: level,
                                    center: pointer.map { CGPoint(x: min(1, max(0, $0.x)), y: min(1, max(0, $0.y))) } ?? CGPoint(x: 0.5, y: 0.5),
                                    fadeIn: style.transition.duration, fadeOut: style.transition.duration * 0.85,
                                    followsCursor: pointer != nil)
        }
        edit([.segments, .render]) { $0.zooms += zooms }
        return zooms.map(\.id)
    }

    /// Markers that play in the edit and that no zoom shows.
    var markersWithoutZoom: [VideoMarker] {
        let unbroken = unbroken
        return project.markers.filter { marker in
            unbroken.contains { $0.0 <= marker.time && marker.time < $0.1 } && zoom(at: marker.time) == nil
        }
    }

    /// - Parameter pieces: The finished video.
    func chapters(in pieces: [VideoSpeeds.Piece]) -> VideoChapters {
        VideoChapters(markers: project.markers, pieces: pieces, trim: project.trimStart...max(project.trimStart, project.trimEnd),
                      opening: L("Intro"), untitled: { String(format: L("Chapter %d"), $0) })
    }
}
