import Foundation

/// A stretch of the recording where the webcam takes another layout than its
/// bubble. Outside these stretches the camera follows the project's look.
final class VideoCameraLayoutSegment: Codable {

    enum Layout: String, Codable, CaseIterable {
        /// The camera fills the frame; the recording is hidden behind it.
        case fullScreen
        /// The recording and the camera share the frame (stacked in a tall one).
        case sideBySide
        /// Only the recording.
        case hidden
    }

    static let minDuration: Double = 0.3
    static let defaultDuration: Double = 4
    static let defaultTransition: Double = 0.45
    static let maxTransition: Double = 2

    var id: UUID
    var startTime: Double
    var endTime: Double
    var layout: Layout
    /// Seconds the camera takes to move into the layout, and out of it.
    var transition: Double

    init(id: UUID = UUID(), startTime: Double, endTime: Double, layout: Layout = .fullScreen,
         transition: Double = defaultTransition) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.layout = layout
        self.transition = transition
    }

    private enum CodingKeys: String, CodingKey { case id, startTime, endTime, layout, transition }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decode(.id, or: UUID())
        startTime = c.decode(.startTime, or: 0)
        endTime = c.decode(.endTime, or: 0)
        layout = c.decode(.layout, or: .fullScreen)
        transition = VideoProjectLimits.clamp(c.decode(.transition, or: Self.defaultTransition), 0...Self.maxTransition,
                                              Self.defaultTransition)
    }
}
