import Foundation

/// A stretch of the recording where the webcam takes another layout than its
/// bubble. Outside these stretches the camera follows the project's look.
final class VideoCameraLayoutSegment: Codable {

    nonisolated enum Layout: String, Codable, CaseIterable, Sendable {
        /// The camera fills the frame; the recording is hidden behind it.
        case fullScreen
        /// The recording and the camera share the frame (stacked in a tall one).
        case sideBySide
        /// Only the recording.
        case hidden
    }

    /// Where the camera is in a side by side layout. One choice serves every
    /// aspect ratio: a tall frame stacks the two instead.
    nonisolated enum Side: String, Codable, CaseIterable, Sendable {
        /// Left of the recording, or above it.
        case leading
        /// Right of the recording, or below it.
        case trailing
    }

    static let minDuration: Double = 0.3
    static let defaultDuration: Double = 4
    static let defaultTransition: Double = 0.45
    static let maxTransition: Double = 2
    /// The camera's share of the space in a side by side layout.
    static let defaultSplit: Double = 0.36
    static let splitRange: ClosedRange<Double> = 0.2...0.6

    var id: UUID
    var startTime: Double
    var endTime: Double
    var layout: Layout
    /// Seconds the camera takes to move into the layout, and out of it.
    var transition: Double
    var side: Side
    var split: Double

    init(id: UUID = UUID(), startTime: Double, endTime: Double, layout: Layout = .fullScreen,
         transition: Double = defaultTransition, side: Side = .trailing, split: Double = defaultSplit) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.layout = layout
        self.transition = transition
        self.side = side
        self.split = split
    }

    private enum CodingKeys: String, CodingKey {
        case id, startTime, endTime, layout, transition
        case side
        case split
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decode(.id, or: UUID())
        startTime = c.decode(.startTime, or: 0)
        endTime = c.decode(.endTime, or: 0)
        layout = c.decode(.layout, or: .fullScreen)
        transition = VideoProjectLimits.clamp(c.decode(.transition, or: Self.defaultTransition), 0...Self.maxTransition,
                                              Self.defaultTransition)
        side = c.decode(.side, or: .trailing)
        split = VideoProjectLimits.clamp(c.decode(.split, or: Self.defaultSplit), Self.splitRange, Self.defaultSplit)
    }
}
