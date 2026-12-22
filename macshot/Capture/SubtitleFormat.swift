import Foundation

/// The files captions can be saved as. Their times are those of the finished
/// video.
nonisolated enum SubtitleFormat: String, CaseIterable, Sendable {
    /// SubRip, which nearly every player and site reads.
    case srt
    /// WebVTT, for videos on web pages.
    case vtt
    /// Only the words, to read or to post.
    case text

    var fileExtension: String { self == .text ? "txt" : rawValue }

    /// - Parameter captions: With times of the finished video, as
    ///   `VideoOutputClock.captions(_:in:)` gives them.
    func file(of captions: [VideoCaptionSegment]) -> String {
        switch self {
        case .srt: return CaptionTimeline.srt(captions) { $0 }
        case .vtt: return Self.vtt(captions)
        case .text: return Self.plain(captions)
        }
    }

    /// A text as a subtitle: an empty line would end it early.
    static func lines(of text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func vtt(_ captions: [VideoCaptionSegment]) -> String {
        func stamp(_ seconds: Double) -> String {
            let milliseconds = Int((max(0, seconds) * 1000).rounded())
            return String(format: "%02d:%02d:%02d.%03d", milliseconds / 3_600_000, milliseconds / 60_000 % 60, milliseconds / 1000 % 60, milliseconds % 1000)
        }
        let cues = captions.sorted { $0.startTime < $1.startTime }.compactMap { caption -> String? in
            // These would start a tag or an entity, or complete an arrow.
            let text = lines(of: caption.text).joined(separator: "\n").replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            guard caption.endTime > caption.startTime, !text.isEmpty else { return nil }
            return "\(stamp(caption.startTime)) --> \(stamp(caption.endTime))\n\(text)\n"
        }
        return (["WEBVTT\n"] + cues).joined(separator: "\n")
    }

    /// Running text, with a new paragraph where the speaker pauses.
    private static func plain(_ captions: [VideoCaptionSegment]) -> String {
        var text = ""
        var last: VideoCaptionSegment?
        for caption in captions.sorted(by: { $0.startTime < $1.startTime }) {
            defer { last = caption }
            // An insert shows the rest of a caption once more.
            guard caption.id != last?.id, caption.endTime > caption.startTime else { continue }
            for (index, line) in lines(of: caption.text).enumerated() {
                // Two people talking at once keep a line each.
                let isAnswer = index > 0 && line.range(of: #"^[-–—][^-–—]"#, options: .regularExpression) != nil
                let isParagraph = index == 0 && caption.startTime - (last?.endTime ?? 0) >= 2
                if !text.isEmpty {
                    text += isParagraph ? "\n\n" : isAnswer ? "\n" : CaptionWords.needsSpace(between: text, and: line) ? " " : ""
                }
                text += line
            }
        }
        return text.isEmpty ? "" : text + "\n"
    }
}
