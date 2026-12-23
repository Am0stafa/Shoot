import Foundation

extension VideoTimelineMapping {
    /// How much a loop plays on both sides of a cut or a freeze.
    private nonisolated static let surroundings = 1.0

    /// Composition times to play for a look at one item. Nil for a marker,
    /// which only names a moment.
    @MainActor
    func range(of selection: VideoSelection, in project: VideoProject, sounds: VideoSoundClock) -> ClosedRange<Double>? {
        /// Something that starts at the moment of an insert starts behind it.
        func shown(from start: Double, to end: Double) -> ClosedRange<Double> {
            let from = compositionTime(afterInsertsAt: start)
            return from...max(from, compositionTime(at: end))
        }
        /// A cut can't be seen, and a held picture stands still: what counts
        /// is how the video gets there and goes on.
        func around(_ start: Double, _ end: Double) -> ClosedRange<Double> {
            max(0, start - Self.surroundings)...end + Self.surroundings
        }
        switch selection {
        case .zoom(let id): return project.zooms.first { $0.id == id }.map { shown(from: $0.startTime, to: $0.endTime) }
        case .speed(let id): return project.speeds.first { $0.id == id }.map { shown(from: $0.startTime, to: $0.endTime) }
        case .text(let id): return project.texts.first { $0.id == id }.map { shown(from: $0.startTime, to: $0.endTime) }
        case .censor(let id): return project.censors.first { $0.id == id }.map { shown(from: $0.startTime, to: $0.endTime) }
        case .annotation(let id): return project.annotations.first { $0.id == id }.map { shown(from: $0.startTime, to: $0.endTime) }
        case .caption(let id): return project.captions.first { $0.id == id }.map { shown(from: $0.startTime, to: $0.endTime) }
        case .cameraLayout(let id): return project.cameraLayouts.first { $0.id == id }.map { shown(from: $0.startTime, to: $0.endTime) }
        case .overlay(let id):
            // It plays in its own time, whatever the recording under it does.
            return project.overlays.first { $0.id == id }.map { overlay in
                let from = compositionTime(afterInsertsAt: overlay.startTime)
                return from...from + max(0, overlay.duration)
            }
        case .cut(let id):
            return project.cuts.first { $0.id == id }.map { around(compositionTime(at: $0.startTime), compositionTime(at: $0.endTime)) }
        case .freeze(let id):
            guard let freeze = project.freezes.first(where: { $0.id == id }),
                  let hold = entries.first(where: { $0.factor == 0 && $0.insertID == nil && abs($0.sourceStart - freeze.atTime) < 0.001 }) else { return nil }
            return around(hold.compStart, hold.compEnd)
        case .insert(let id): return range(ofInsert: id)
        case .audio(let id): return project.audioClips.first { $0.id == id }.flatMap(sounds.plays)
        case .marker: return nil
        }
    }
}
