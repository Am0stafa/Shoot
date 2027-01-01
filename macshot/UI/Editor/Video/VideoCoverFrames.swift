import AVFoundation

/// When the covers of an edit are there. The playhead or a dragged edge is often in
/// the middle of a frame, and a file would show what a cover hides for the rest of
/// that frame: too short to notice when looking through the video. So the whole
/// frame is covered. One that everyone can see for longer is covered only from
/// where the cover starts, and up to where it ends.
@MainActor
final class VideoCoverFrames {
    /// Seconds.
    private static let longestUnnoticed = 0.1

    private let picture: AVAssetTrack?
    private let frameDuration: CMTime
    /// The frame that is up at a moment. A drag asks for many.
    private var frames: [Double: (start: Double, end: Double)] = [:]

    init(picture: AVAssetTrack?, frameDuration: CMTime) {
        self.picture = picture
        self.frameDuration = frameDuration
    }

    /// - Parameter pieces: The edit, which decides how long a frame can be seen.
    func times(from start: Double, to end: Double, in pieces: [VideoSpeeds.Piece]) -> CoverTimes {
        func isUnnoticed(from: Double, to: Double) -> Bool {
            to - from <= Self.longestUnnoticed || Self.seen(from: from, to: to, in: pieces) <= Self.longestUnnoticed
        }
        let first = frame(at: start), last = frame(at: end)
        let from = isUnnoticed(from: first.start, to: start) ? min(first.start, start) : start
        guard last.end > end, isUnnoticed(from: end, to: last.end) else { return CoverTimes(start: from, end: end) }
        return CoverTimes(start: from, end: last.end, coversEnd: false)
    }

    private func frame(at time: Double) -> (start: Double, end: Double) {
        if let known = frames[time] { return known }
        if frames.count > 10_000 { frames.removeAll() }
        let shown = picture.flatMap {
            try? VideoCompositionBuilder.frameRange(at: CMTime(seconds: time, preferredTimescale: 1_000_000_000), in: $0, fallbackDuration: frameDuration)
        }.map { (start: $0.start.seconds, end: $0.end.seconds) } ?? (start: time, end: time)
        frames[time] = shown
        return shown
    }

    /// How long the recording is seen between two of its moments.
    private static func seen(from start: Double, to end: Double, in pieces: [VideoSpeeds.Piece]) -> Double {
        pieces.reduce(0) { sum, piece in
            switch piece.kind {
            case .insert: return sum
            case .freeze: return piece.srcStart >= start && piece.srcStart < end ? sum + piece.compositionDuration : sum
            case .normal, .speed: return sum + max(0, min(end, piece.srcEnd) - max(start, piece.srcStart)) / max(piece.factor, 0.0001)
            }
        }
    }
}

/// What the drawings of an edit hide, without the renderer.
@MainActor
final class VideoDrawingCovers {
    private var known: [UUID: (data: Data, pivot: CGPoint, places: [CGRect])] = [:]

    /// The places a drawing hides as it was drawn, and the point it is turned and
    /// enlarged about.
    func places(of drawing: VideoAnnotationSegment) -> (pivot: CGPoint, places: [CGRect]) {
        if let found = known[drawing.id], found.data == drawing.annotationData { return (found.pivot, found.places) }
        // Only the pivot needs a picture of it, and a small one will do.
        let canvas = drawing.canvasSize, scale = 480 / max(canvas.width, canvas.height, 1)
        let size = CGSize(width: max(2, canvas.width * scale), height: max(2, canvas.height * scale))
        let drawn = VideoAnnotationRasterizer.render(drawing, VideoAnnotationRasterizer.spec(for: drawing, pixelSize: size))
        let pivot = drawn?.pivot ?? CGPoint(x: 0.5, y: 0.5), places = drawn?.hides.map(\.rect) ?? []
        known[drawing.id] = (drawing.annotationData, pivot, places)
        return (pivot, places)
    }

    func forget(allBut drawings: [VideoAnnotationSegment]) {
        let ids = Set(drawings.map(\.id))
        known = known.filter { ids.contains($0.key) }
    }
}

extension VideoEditorDocument {
    /// When what covers something from one moment to another is there.
    func coverTimes(of project: VideoProject) -> (Double, Double) -> CoverTimes {
        var edit: [VideoSpeeds.Piece]?
        return { [coverFrames] start, end in
            let pieces = edit ?? VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd)
            edit = pieces
            return coverFrames.times(from: start, to: end, in: pieces)
        }
    }

    /// Everything that hides a part of the recording, for pictures of it that don't
    /// come out of the renderer.
    func pictureCovers() -> [PictureCover] {
        let covering = coverTimes(of: project)
        drawingCovers.forget(allBut: project.annotations)
        return project.censors.map { PictureCover(times: covering($0.startTime, $0.endTime), place: $0.place) }
            + project.annotations.flatMap { drawing in
                let (pivot, places) = drawingCovers.places(of: drawing)
                return places.map { place in
                    PictureCover(times: covering(drawing.startTime, drawing.endTime)) { drawing.place(of: place, about: pivot, at: $0) }
                }
            }
    }
}
