import Foundation

/// Moments the user marked while recording, on the movie's clock (pauses
/// removed). They are kept beside the movie, and a take without any has no
/// file.
nonisolated struct RecordingMarkers: Codable, Equatable, Sendable {
    struct Marker: Codable, Equatable, Sendable {
        /// Seconds into the movie.
        var time: Double

        init(time: Double) { self.time = time }

        private enum CodingKeys: String, CodingKey { case time }

        init(from decoder: Decoder) throws {
            // Nothing can stand in for the time: without it there is no marker.
            time = try decoder.container(keyedBy: CodingKeys.self).decode(Double.self, forKey: .time)
        }
    }

    static let filename = "markers.json"
    static let currentVersion = 1

    var version: Int
    /// Sorted, and every time is finite and not negative.
    var markers: [Marker]

    init(version: Int = currentVersion, markers: [Marker] = []) {
        self.version = version
        self.markers = markers.filter { $0.time.isFinite && $0.time >= 0 }.sorted { $0.time < $1.time }
    }

    private enum CodingKeys: String, CodingKey { case version, markers }

    /// A marker that can't be read costs itself, not the others.
    init(from decoder: Decoder) throws {
        struct Entry: Decodable {
            let marker: Marker?
            init(from decoder: Decoder) throws { marker = try? Marker(from: decoder) }
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(version: container.decode(.version, or: Self.currentVersion),
                  markers: container.decode(.markers, or: [Entry]()).compactMap(\.marker))
    }

    /// The file beside `movie`, in the take's folder.
    static func url(forMovie movie: URL) -> URL {
        movie.deletingLastPathComponent().appendingPathComponent(filename)
    }

    /// Nil when the take has no markers file, or one that can't be read.
    static func load(forMovie movie: URL) -> RecordingMarkers? {
        guard let data = try? Data(contentsOf: url(forMovie: movie)) else { return nil }
        return try? JSONDecoder().decode(RecordingMarkers.self, from: data)
    }
}
