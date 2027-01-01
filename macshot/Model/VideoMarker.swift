import Foundation

/// A named moment on the source clock: a chapter, or a place to come back to.
/// Marking a moment while recording leaves one here when Studio opens the take.
nonisolated struct VideoMarker: Codable, Equatable, Identifiable, Sendable {
    static let maxTitleLength = 200

    var id = UUID()
    var time: Double
    var title: String

    init(id: UUID = UUID(), time: Double, title: String = "") {
        self.id = id
        self.time = time
        self.title = title
    }

    private enum CodingKeys: String, CodingKey { case id, time, title }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decode(.id, or: UUID())
        time = c.decode(.time, or: -1)
        title = String(c.decode(.title, or: "").prefix(Self.maxTitleLength))
    }
}
