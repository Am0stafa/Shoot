import Foundation

/// The chapters a video's markers make, written the way YouTube reads them in
/// a description: a line each, with the time in the finished video first.
struct VideoChapters: Equatable {
    struct Chapter: Equatable {
        /// Whole seconds into the finished video.
        var start: Int
        var title: String
    }

    /// YouTube shows chapters only when there are at least this many, each at
    /// least this many seconds long.
    static let fewest = 3, shortest = 10

    /// In order, the first at 0:00 and each later than the one before.
    let chapters: [Chapter]
    /// The chapters that are over too soon for YouTube.
    let tooShort: [Chapter]
    var isTooFew: Bool { !chapters.isEmpty && chapters.count < Self.fewest }

    /// - Parameter pieces: The finished video, trim included.
    /// - Parameter opening: Title of a chapter before the first marker.
    /// - Parameter untitled: Title of the nth marker without one, from 1.
    init(markers: [VideoMarker], pieces: [VideoSpeeds.Piece], trim: ClosedRange<Double>,
         opening: String, untitled: (Int) -> String) {
        let duration = VideoSpeeds.totalCompositionDuration(pieces)
        let trim = trim.lowerBound - VideoInsertPlan.sameMoment...trim.upperBound + VideoInsertPlan.sameMoment
        var starts: [(second: Int, title: String)] = []
        for marker in markers.sorted(by: { $0.time < $1.time }) where trim.contains(marker.time) {
            // A marker inside a cut stands where the cut was. One with nothing
            // after it is no chapter.
            let time = VideoOutputClock.time(forSource: marker.time, in: pieces)
            guard time < duration - VideoInsertPlan.sameMoment else { continue }
            // Down, so that a chapter never starts after its moment.
            let second = Int((time + VideoInsertPlan.sameMoment).rounded(.down))
            let title = marker.title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if let last = starts.last, last.second == second {
                // What follows is the later one's, unless only the earlier has a name.
                if !title.isEmpty || last.title.isEmpty { starts[starts.count - 1].title = title }
            } else {
                starts.append((second, title))
            }
        }
        var list = starts.enumerated().map { Chapter(start: $1.second, title: $1.title.isEmpty ? untitled($0 + 1) : $1.title) }
        if let first = list.first, first.start > 0 {
            // A few seconds before the first marker are too short for a chapter
            // of their own: they belong to it.
            if first.start < Self.shortest { list[0].start = 0 } else { list.insert(Chapter(start: 0, title: opening), at: 0) }
        }
        chapters = list
        tooShort = zip(list, list.dropFirst().map(\.start) + [Int(duration.rounded(.up))]).filter { $1 - $0.start < Self.shortest }.map(\.0)
    }

    var text: String {
        // One style for the whole list, or the shorter times look like minutes.
        let showsHours = (chapters.last?.start ?? 0) >= 3600
        return chapters.map { "\(Self.timestamp($0.start, showsHours: showsHours)) \($0.title)" }.joined(separator: "\n")
    }

    static func timestamp(_ seconds: Int, showsHours: Bool) -> String {
        let minutes = seconds / 60 % 60, rest = seconds % 60
        return showsHours ? String(format: "%d:%02d:%02d", seconds / 3600, minutes, rest) : String(format: "%d:%02d", seconds / 60, rest)
    }
}
