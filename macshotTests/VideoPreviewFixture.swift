import AVFoundation
import XCTest

extension InsertFixture {
    /// What the editor's preview shows `times` into the edit. Its composition
    /// holds the whole recording, an export's only what the trim keeps.
    static func preview(_ document: VideoEditorDocument, at times: [Double]) throws -> [Shot] {
        let planner = VideoRenderPlanner(document: document), project = document.project
        let timeline = try planner.processed(project: project, from: 0, to: document.duration, includeAudio: false, isPreview: true)
        let begin = VideoTimelineMapping(entries: timeline.timeMap).compositionTime(at: project.trimStart)
        let generator = AVAssetImageGenerator(asset: timeline.composition)
        generator.videoComposition = try planner.videoComposition(project: project, processed: timeline, options: .init())
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try times.map { time in
            // A little into the frame, so that rounding never picks its neighbour.
            let moment = CMTime(seconds: begin + time + 0.001, preferredTimescale: 600_000)
            return try Shot(try generator.copyCGImage(at: moment, actualTime: nil), at: time)
        }
    }
}
