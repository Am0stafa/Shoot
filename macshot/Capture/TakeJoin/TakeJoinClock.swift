import CoreMedia
import Foundation

/// Where a take's picture lies in the joined one. Takes of another size are
/// fitted inside it, centered on whole pixels, with black around them.
nonisolated struct TakeFit: Equatable, Sendable {
    /// In pixels of the joined picture, from its top-left corner.
    let frame: CGRect
    /// The size of the joined picture.
    let canvas: CGSize
    /// Joined pixels per pixel of the take.
    let scale: CGFloat

    init(_ size: CGSize, in canvas: CGSize) {
        self.canvas = canvas
        guard size.width > 0, size.height > 0, size != canvas else {
            frame = CGRect(origin: .zero, size: canvas)
            scale = 1
            return
        }
        scale = min(canvas.width / size.width, canvas.height / size.height)
        let width = min(canvas.width, (size.width * scale).rounded()), height = min(canvas.height, (size.height * scale).rounded())
        frame = CGRect(x: ((canvas.width - width) / 2).rounded(.down), y: ((canvas.height - height) / 2).rounded(.down),
                       width: width, height: height)
    }

    /// A point of the take's picture, both normalized with a top-left origin.
    func point(x: Double, y: Double) -> (x: Double, y: Double) {
        ((Double(frame.minX) + x * Double(frame.width)) / Double(canvas.width),
         (Double(frame.minY) + y * Double(frame.height)) / Double(canvas.height))
    }
}

/// When each of several takes plays in the joined one. The picture sets the
/// clock: a take starts the moment the picture before it ends, and all that
/// belongs to it moves by that much. What a take doesn't have leaves a gap.
nonisolated struct TakeJoinClock: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        let start: CMTime
        let duration: CMTime

        /// Where a moment of the take is in the joined one, both in seconds.
        /// Nil for a moment after its picture ended.
        func joined(_ time: Double) -> Double? {
            time.isFinite && time >= 0 && time <= duration.seconds ? start.seconds + time : nil
        }
    }

    let parts: [Part]

    /// - Parameter durations: The lengths of the pictures, in order.
    init(_ durations: [CMTime]) {
        var start = CMTime.zero
        parts = durations.map { duration in
            let part = Part(start: start, duration: duration)
            start = CMTimeAdd(start, duration)
            return part
        }
    }

    var duration: CMTime { parts.last.map { CMTimeAdd($0.start, $0.duration) } ?? .zero }
}

// MARK: - Pointer data

/// Puts the pointer data of several takes on one clock.
nonisolated enum TakeJoinTelemetry {
    struct Take: Sendable {
        /// Nil when the take has none.
        var recording: CursorRecording?
        let part: TakeJoinClock.Part
        let fit: TakeFit
    }

    enum JoinError: LocalizedError, Equatable {
        case tooManyTakes
        var errorDescription: String? { "Too many recordings to join into one." }
    }

    /// How long before a cut the last thing of a take can be. What comes
    /// later has no frame to be seen on.
    private static let margin = 2 * CursorRecording.cutTolerance

    /// The file beside the joined movie, or nil when no take has pointer data.
    static func file(joining takes: [Take], pixelSize: CGSize, createdAt: Date) throws -> Data? {
        guard let joined = join(takes, pixelSize: pixelSize, createdAt: createdAt) else { return nil }
        var data = try CursorTelemetry.encodeHeader(joined.header)
        // Longer, and no version could read the file.
        guard data.count <= Int(CursorTelemetry.maxHeaderBytes) else { throw JoinError.tooManyTakes }
        for event in joined.events { CursorTelemetry.encode(event, into: &data) }
        return data
    }

    static func join(_ takes: [Take], pixelSize: CGSize, createdAt: Date)
        -> (header: CursorTelemetry.Header, events: [CursorTelemetry.Event])? {
        let recordings = takes.compactMap(\.recording)
        guard let reference = takes.first(where: { $0.recording != nil }), let first = reference.recording else { return nil }

        var parts: [CursorTelemetry.Part] = []
        var shapes = ShapeList()
        var timed: [(time: Double, event: CursorTelemetry.Event)] = []
        for take in takes {
            let start = take.part.start.seconds
            guard let recording = take.recording else {
                // Whether its picture shows the pointer is unknown, and there
                // is nothing to draw either way.
                parts.append(CursorTelemetry.Part(start: start, cursorHiddenInVideo: false, overlaysInTelemetry: false))
                continue
            }
            let end = take.part.duration.seconds
            for stretch in recording.stretches where stretch.start < end - margin {
                parts.append(CursorTelemetry.Part(start: start + stretch.start, cursorHiddenInVideo: stretch.cursorHiddenInVideo,
                                                  overlaysInTelemetry: stretch.overlaysInTelemetry,
                                                  pixelsPerPoint: Double(stretch.pixelsPerPoint * take.fit.scale)))
                timed += events(of: recording.recorded(in: stretch), from: stretch.start, to: min(stretch.end, end) - margin,
                                movedBy: start, fit: take.fit, shapes: &shapes)
            }
        }
        // Equal times keep their order: a press comes before its release.
        let sorted = timed.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }

        // For the whole movie, only what holds for every take in it.
        let everywhere = recordings.count == takes.count
        let modes = recordings.map(\.header.keystrokeMode)
        let mode: CursorTelemetry.KeystrokeMode? = !everywhere || modes.contains(nil) ? nil
            : modes.allSatisfy { $0 == .shortcutsOnly } ? .shortcutsOnly : .allKeystrokes
        let scale = first.pixelsPerPoint * reference.fit.scale
        var header = CursorTelemetry.Header(
            sourcePointSize: CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale), pixelSize: pixelSize,
            frameRate: recordings.map(\.header.frameRate).max() ?? 30, createdAt: createdAt,
            cursorHiddenInVideo: everywhere && recordings.allSatisfy { recording in
                recording.stretches.allSatisfy { $0.cursorHiddenInVideo && recording.hasPointer(in: $0) }
            },
            overlaysInTelemetry: everywhere && recordings.allSatisfy { !$0.showsOverlaysInPicture }, keystrokeMode: mode)
        header.parts = parts
        return (header, [.start(time: 0)] + shapes.definitions.map { .shapeDefinition($0) } + sorted.map(\.element.event))
    }

    /// What one take recorded from `start` to `end`, on the joined clock. The
    /// pointer gets a sample at both ends, so whoever reads the file without
    /// knowing about its takes doesn't see it slide over the cut either.
    private static func events(of part: CursorRecording, from start: Double, to end: Double, movedBy offset: Double,
                               fit: TakeFit, shapes: inout ShapeList) -> [(time: Double, event: CursorTelemetry.Event)] {
        var events: [(time: Double, event: CursorTelemetry.Event)] = []
        func place(_ x: CGFloat, _ y: CGFloat) -> (Float, Float) {
            let point = fit.point(x: Double(x), y: Double(y))
            return (Float(point.x), Float(point.y))
        }
        func move(at time: Double, to position: CGPoint) {
            let (x, y) = place(position.x, position.y)
            events.append((offset + time, .move(time: offset + time, x: x, y: y)))
        }
        guard end >= start else { return [] }
        if let first = part.rawPosition(at: start) { move(at: start, to: first) }
        for (index, time) in part.times.enumerated() where time > start && time < end {
            move(at: time, to: CGPoint(x: CGFloat(part.xs[index]), y: CGFloat(part.ys[index])))
        }
        if end > start, let last = part.rawPosition(at: end) { move(at: end, to: last) }

        for click in part.clicks where click.time <= end {
            let press = max(start, click.time)
            let (x, y) = place(click.position.x, click.position.y)
            events.append((offset + press, .button(time: offset + press, button: click.button, down: true, x: x, y: y)))
            guard let up = click.upTime, let position = part.rawPosition(at: min(up, end)) else { continue }
            let release = min(max(press, up), end)
            let (upX, upY) = place(position.x, position.y)
            events.append((offset + release, .button(time: offset + release, button: click.button, down: false, x: upX, y: upY)))
        }
        for key in part.keys where key.time <= end {
            let time = offset + max(start, key.time)
            events.append((time, .key(time: time, down: true, keyCode: key.keyCode, modifiers: key.modifiers,
                                      characters: key.characters)))
        }
        // The pointer's look at the start is said there, or the last take's
        // would stay until this one changes it.
        var changes = zip(part.shapeTimes, part.shapeIDs).filter { $0.0 > start && $0.0 <= end }
        if let first = part.shapeID(at: start) { changes.insert((start, first), at: 0) }
        for (time, id) in changes {
            guard let shape = part.shapes[id] else { continue }
            events.append((offset + time, .shape(time: offset + time, id: shapes.id(for: shape))))
        }
        return events
    }

    /// Every take numbers its cursor images from one, so they get new
    /// numbers; an image that several takes have is kept once.
    private struct ShapeList {
        private(set) var definitions: [CursorTelemetry.Shape] = []

        mutating func id(for shape: CursorTelemetry.Shape) -> UInt32 {
            if let known = definitions.first(where: {
                $0.hotspot == shape.hotspot && $0.size == shape.size && $0.png == shape.png
            }) { return known.id }
            var shape = shape
            shape.id = UInt32(definitions.count + 1)
            definitions.append(shape)
            return shape.id
        }
    }
}

// MARK: - Webcam placement and marked moments

nonisolated enum TakeJoinPlacement {
    struct Take: Sendable {
        /// Nil when the take has no webcam, or doesn't say where it was. The
        /// webcam then stays where the take before had it.
        var track: CameraPlacementTrack?
        /// Size of its picture in pixels.
        let size: CGSize
        let part: TakeJoinClock.Part
        let fit: TakeFit
    }

    static func join(_ takes: [Take]) -> CameraPlacementTrack? {
        var samples: [CameraPlacementTrack.Sample] = []
        for take in takes {
            guard let track = take.track, !track.isEmpty else { continue }
            let start = take.part.start.seconds
            // A sample at both ends: two takes less than a quarter of a second
            // apart would otherwise look like one drag of the bubble.
            let end = take.part.duration.seconds - 2 * CursorRecording.cutTolerance
            guard end > 0 else { continue }
            var own = track.samples.filter { $0.time > 0 && $0.time < end }
            for (time, index) in [(0, 0), (end, own.count + 1)] {
                guard var held = track.sample(at: time) else { continue }
                held.time = time
                own.insert(held, at: index)
            }
            // The bubble is measured against the shorter side of its picture.
            let shorter = min(take.size.width, take.size.height) * take.fit.scale / min(take.fit.canvas.width, take.fit.canvas.height)
            samples += own.map { sample in
                let center = take.fit.point(x: sample.centerX, y: sample.centerY)
                return CameraPlacementTrack.Sample(time: start + sample.time, centerX: center.x, centerY: center.y,
                                                   size: sample.size * Double(shorter))
            }
        }
        return samples.isEmpty ? nil : CameraPlacementTrack(samples: samples)
    }
}

nonisolated extension RecordingMarkers {
    /// The moments marked in several takes, on the joined clock; nil when
    /// there are none.
    static func join(_ takes: [(markers: RecordingMarkers?, part: TakeJoinClock.Part)]) -> RecordingMarkers? {
        let markers = takes.flatMap { take in
            (take.markers?.markers ?? []).compactMap { marker -> Marker? in
                guard let time = take.part.joined(marker.time) else { return nil }
                var marker = marker
                marker.time = time
                return marker
            }
        }
        return markers.isEmpty ? nil : RecordingMarkers(markers: markers)
    }
}
