import Foundation

/// A single parsed subtitle cue, before mapping onto the project's clock.
nonisolated struct CaptionCue: Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

/// Parses SRT and WebVTT text into cues, so captions produced by an
/// external tool (MacWhisper and friends) can be imported. Deliberately
/// format-agnostic: both formats boil down to "a timing line containing
/// `-->`, then one or more lines of text, until a blank line or the next
/// timing line". Everything else (SRT index numbers, the `WEBVTT` header,
/// `NOTE`/`STYLE` blocks, VTT cue identifiers, cue settings trailing the
/// timestamps) is ignored, which is also what makes this robust to whatever a
/// given tool actually emits. A cue that makes no sense costs only itself.
nonisolated enum CaptionImport {
    /// A day of talking takes about half of this.
    static let largestFile = 5 * 1024 * 1024

    /// The cues of a file the user picked. Reads it, so not on the main thread.
    static func read(_ url: URL) throws -> [CaptionCue] {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if let size = FileManager.default.currentSize(ofFileAt: url.resolvingSymlinksInPath()), size > largestFile { throw SubtitleFileError.tooLarge }
        let cues = parse(data: try Data(contentsOf: url))
        guard !cues.isEmpty else { throw SubtitleFileError.noCues }
        return cues
    }

    static func parse(_ rawText: String) -> [CaptionCue] {
        var text = rawText
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")

        var cues: [CaptionCue] = []
        var i = 0
        while i < lines.count {
            if isBlock(lines[i]) {
                // A comment can hold a cue that was taken out.
                while i < lines.count, !isBlank(lines[i]) { i += 1 }
                continue
            }
            guard let (start, end) = timing(in: lines[i]) else { i += 1; continue }
            i += 1
            // Only an empty line ends a cue in WebVTT. Some write a space for
            // an empty first line.
            if i < lines.count, !lines[i].isEmpty, isBlank(lines[i]) { i += 1 }
            var textLines: [String] = []
            var runsIntoNext = false
            while i < lines.count, !isBlank(lines[i]) {
                if startsTiming(lines[i]) { runsIntoNext = true; break }  // back-to-back cues, no blank separator
                textLines.append(lines[i])
                i += 1
            }
            // The last line in front of the next cue is that cue's number.
            if runsIntoNext, textLines.count > 1, Int(textLines[textLines.count - 1].trimmingCharacters(in: .whitespaces)) != nil {
                textLines.removeLast()
            }
            let cueText = textLines.map(plain).filter { !$0.isEmpty }.joined(separator: "\n")
            guard !cueText.isEmpty, end > start else { continue }
            cues.append(CaptionCue(start: start, end: end, text: cueText))
        }
        return cues.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    /// Decodes file data. Windows programs write UTF-16, or a code page of
    /// their own without saying which.
    static func parse(data: Data) -> [CaptionCue] { parse(text(of: data)) }

    private static func text(of data: Data) -> String {
        let marks: [([UInt8], String.Encoding)] = [([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)]
        for (mark, encoding) in marks where data.starts(with: mark) {
            if let text = String(data: data.dropFirst(mark.count), encoding: encoding) { return text }
        }
        // No text has a zero in it, but UTF-16 has one in each digit of a time.
        if data.prefix(400).contains(0), data.count % 2 == 0 {
            return String(data: data, encoding: data.first == 0 ? .utf16BigEndian : .utf16LittleEndian) ?? ""
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        var converted: NSString?
        _ = NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false], convertedString: &converted, usedLossyConversion: nil)
        return converted as String? ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: Lines

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

    private static func isBlock(_ line: String) -> Bool {
        ["NOTE", "STYLE", "REGION"].contains { line == $0 || line.hasPrefix($0 + " ") || line.hasPrefix($0 + "\t") }
    }

    /// Whether a line is meant to be a cue's times, also when they are wrong:
    /// "File --> Save" is text.
    private static func startsTiming(_ line: String) -> Bool {
        guard let arrow = line.range(of: "-->") else { return false }
        let token = line[..<arrow.lowerBound].split(whereSeparator: \.isWhitespace)
        return token.count == 1 && token[0].first?.isNumber == true && token[0].contains(":")
    }

    private static func timing(in line: String) -> (Double, Double)? {
        guard line.contains("-->") else { return nil }
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2,
              let startToken = parts[0].split(whereSeparator: \.isWhitespace).first,
              let endToken = parts[1].split(whereSeparator: \.isWhitespace).first,
              let start = timestamp(startToken), let end = timestamp(endToken) else { return nil }
        return (start, end)
    }

    /// Accepts SRT's `HH:MM:SS,mmm`, WebVTT's `HH:MM:SS.mmm`, and WebVTT's
    /// hour-less `MM:SS.mmm` form.
    private static func timestamp(_ token: Substring) -> Double? {
        let parts = token.replacingOccurrences(of: ",", with: ".").components(separatedBy: ":")
        // `Double` also reads "nan", "-1" and "0x1p3".
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ part in !part.isEmpty && part.count < 12 && part.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") } }),
              let seconds = Double(parts[parts.count - 1]), seconds < 60,
              let minutes = Int(parts[parts.count - 2]), parts.count == 2 || minutes < 60 else { return nil }
        guard parts.count == 3 else { return Double(minutes) * 60 + seconds }
        return Int(parts[0]).map { Double($0) * 3600 + Double(minutes) * 60 + seconds }
    }

    // MARK: Text

    /// What both formats, and the programs that stretch them, mark up text with.
    /// Anything else in angle brackets was said or typed: "List<String>".
    private static let tag = #"</?(?:b|i|u|s|c|v|p|rt|ruby|lang|font|span|div|em|strong)(?:[\s.][^<>]*)?>|<\d[\d:.]*>|\{\\[^{}]*\}"#

    /// The words of a line: without `<i>`, `<v Roger>` or `<00:00:01.500>`, and
    /// without the `{\an8}` some programs put in front.
    private static func plain(_ line: String) -> String {
        var text = line
        if text.contains(where: { $0 == "<" || $0 == "{" }) {
            text = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: tag, with: "", options: [.regularExpression, .caseInsensitive])
        }
        if text.contains("&") {
            for (entity, sign) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&lrm;", "\u{200E}"), ("&rlm;", "\u{200F}"),
                                   ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: sign)
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Captions

    /// The cues as captions, still with the file's times. Only one caption is on
    /// screen at a time: one that runs into the next ends where that starts, and
    /// two people talking at once share one.
    static func captions(from cues: [CaptionCue]) -> [VideoCaptionSegment] {
        var captions: [VideoCaptionSegment] = []
        for cue in cues {
            if let last = captions.last, cue.start < last.endTime {
                guard cue.start - last.startTime >= 0.3 else {
                    var both = VideoCaptionSegment(startTime: last.startTime, endTime: max(last.endTime, cue.end),
                                                   text: last.text == cue.text ? cue.text : last.text + "\n" + cue.text)
                    both.id = last.id
                    captions[captions.count - 1] = both
                    continue
                }
                captions[captions.count - 1].endTime = cue.start
            }
            captions.append(VideoCaptionSegment(startTime: cue.start, endTime: cue.end, text: cue.text))
        }
        return captions
    }
}

/// Why a subtitle file could not be used.
enum SubtitleFileError: LocalizedError {
    case tooLarge, noCues

    var errorDescription: String? {
        switch self {
        case .tooLarge: return L("This file is too large to be a subtitle file.")
        case .noCues: return L("No subtitles were found in this file.")
        }
    }
}
