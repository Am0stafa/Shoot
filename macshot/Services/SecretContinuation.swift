import CoreGraphics
import Foundation

/// Finds the rest of a secret that doesn't end with its line: the body of a
/// private key, and a token that wraps in a terminal, an editor or a settings
/// page. Vision reports each line on its own, and the ones after the first say
/// nothing about what they belong to.
nonisolated enum SecretContinuation {
    typealias Line = SensitiveTextDetector.Line
    typealias Match = SensitiveTextDetector.Match

    /// Anything shorter fits on its line: a password, for example.
    private static let shortestWrapped = 20

    static func matches(after found: [Match], in lines: [Line], detector: SensitiveTextDetector) -> [Match] {
        var result: [Match] = []
        if detector.kinds.contains(.privateKey) { result += keyBodies(in: lines) }
        for match in found { result += rest(of: match, in: lines) }
        return result
    }

    // MARK: - Private keys

    /// Everything between a key's BEGIN and END lines, however badly Vision
    /// read it. With only one of the two in sight, as far from it as the lines
    /// look like part of a key.
    private static func keyBodies(in lines: [Line]) -> [Match] {
        guard let header, let footer else { return [] }
        func contains(_ regex: NSRegularExpression, _ index: Int) -> Bool {
            let text = lines[index].text
            return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
        }
        func isBetween(_ index: Int, _ top: CGRect, _ bottom: CGRect) -> Bool {
            let line = lines[index].bounds
            return line.midY < top.midY && line.midY > bottom.midY && (sameColumn(line, top) || sameColumn(line, bottom))
        }
        let usable = lines.indices.filter { isUsable(lines[$0].bounds) }
        let heads = usable.filter { contains(header, $0) && !contains(footer, $0) }
        let feet = usable.filter { contains(footer, $0) && !contains(header, $0) }

        var body = Set(feet)
        var openFeet = Set(feet)
        for head in heads {
            let top = lines[head].bounds
            let nearest = feet.filter { lines[$0].bounds.midY < top.midY && sameColumn(lines[$0].bounds, top) }
                .max { lines[$0].bounds.midY < lines[$1].bounds.midY }
            if let foot = nearest, !heads.contains(where: { isBetween($0, top, lines[foot].bounds) }) {
                openFeet.remove(foot)
                body.formUnion(usable.filter { isBetween($0, top, lines[foot].bounds) })
            } else {
                extend(&body, from: head, down: true, in: lines)
            }
        }
        for foot in openFeet { extend(&body, from: foot, down: false, in: lines) }
        return body.sorted().map {
            Match(lineIndex: $0, kind: .privateKey, range: lines[$0].text.startIndex..<lines[$0].text.endIndex)
        }
    }

    private static let header = try? NSRegularExpression(pattern: SensitiveTextDetector.keyHeader)
    private static let footer = try? NSRegularExpression(pattern: SensitiveTextDetector.keyFooter)

    private static func extend(_ body: inout Set<Int>, from start: Int, down: Bool, in lines: [Line]) {
        var current = start
        // A blank line separates the headers of some keys from their body.
        while let next = neighbor(of: current, down: down, in: lines, within: 2.5), isKeyBody(lines[next].text),
              body.insert(next).inserted {
            current = next
        }
    }

    /// Base64, or one of the headers inside a key block. An editor's line
    /// numbers, the \n of a key inside JSON and a misread character don't count.
    private static func isKeyBody(_ text: String) -> Bool {
        let content = text.replacingOccurrences(of: #"\\[nr]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^[\s|>│+\-]*(?:\d{1,5}[\s|:│]+)?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\"',;\\"))
        if ["Proc-Type:", "DEK-Info:", "Comment:", "Version:", "Hash:"].contains(where: content.hasPrefix) { return true }
        let pieces = content.split(whereSeparator: \.isWhitespace)
        let strangers = content.filter { !isBase64($0) && !$0.isWhitespace }.count
        guard !pieces.isEmpty, strangers <= content.count / 20 else { return false }
        return pieces.count == 1 || pieces.allSatisfy { $0.count >= 8 || SensitiveTextDetector.looksRandom($0) }
    }

    private static func isBase64(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || "+/=-_".contains(character))
    }

    // MARK: - Wrapped tokens

    /// The lines under a token that runs up to the end of its own line.
    private static func rest(of match: Match, in lines: [Line]) -> [Match] {
        switch match.kind {
        case .serviceToken, .jwt, .bearer, .hexKey, .randomString, .secretAssignment: break
        default: return []
        }
        guard lines.indices.contains(match.lineIndex), isUsable(lines[match.lineIndex].bounds) else { return [] }
        let first = lines[match.lineIndex]
        // The value alone, without the name in front of it. One that ends in =
        // is complete: that is Base64's padding.
        let value = first.text[match.range].split { $0.isWhitespace || ":=>\"'“”".contains($0) }.last ?? ""
        guard value.count >= shortestWrapped, value.allSatisfy(isToken), value.endIndex == match.range.upperBound,
              first.text[match.range.upperBound...].allSatisfy({ $0.isWhitespace || $0 == "\\" }) else { return [] }

        var result: [Match] = []
        var current = match.lineIndex
        while let next = neighbor(of: current, down: true, in: lines, within: 1.2),
              // A wrapped line fills its column, so what follows isn't wider.
              lines[next].bounds.maxX <= first.bounds.maxX + first.bounds.height {
            let text = lines[next].text
            let run = text.drop(while: \.isWhitespace).prefix(while: isToken)
            guard continues(run, match.kind, before: text[run.endIndex...].first) else { break }
            result.append(Match(lineIndex: next, kind: match.kind, range: run.startIndex..<run.endIndex))
            guard text[run.endIndex...].allSatisfy({ $0.isWhitespace || $0 == "\\" }) else { break }
            current = next
        }
        return result
    }

    private static func isToken(_ character: Character) -> Bool {
        isBase64(character) || character == "." || character == "~"
    }

    /// Whether the start of a line carries on with the token above it: random
    /// enough, and not the name of another setting (`db_host=prod2`) or the
    /// time of a log line (`2026-12-22T10:00:01`).
    private static func continues(_ run: Substring, _ kind: SensitiveTextDetector.Kind, before next: Character?) -> Bool {
        let body = run.last == "=" ? run.prefix { $0 != "=" } : run
        guard !body.contains("="), run.count - body.count <= 2 else { return false }
        if let next, !next.isWhitespace, !"\"'”’,;)]}\\".contains(next) { return false }
        let shortest = next?.isWhitespace == true ? 8 : 4
        guard run.count >= shortest else { return false }
        if kind == .hexKey { return run.allSatisfy(\.isHexDigit) }
        return run.count >= 32 || SensitiveTextDetector.looksRandom(run)
    }

    // MARK: - Lines

    /// The next line down or up in the same column of text, no more than
    /// `within` line heights away. Of several beside each other, the one that
    /// starts where this one does.
    private static func neighbor(of index: Int, down: Bool, in lines: [Line], within gaps: CGFloat) -> Int? {
        let line = lines[index].bounds
        let candidates = lines.indices.filter { other in
            let next = lines[other].bounds
            guard other != index, isUsable(next), down ? next.midY < line.midY : next.midY > line.midY else {
                return false
            }
            let gap = down ? line.minY - next.maxY : next.minY - line.maxY
            return gap < line.height * gaps && gap > -line.height * 0.5
                && sameColumn(line, next)
                && max(line.height, next.height) < min(line.height, next.height) * 1.8
        }
        guard let nearest = candidates.map({ abs(lines[$0].bounds.midY - line.midY) }).min() else { return nil }
        return candidates.filter { abs(lines[$0].bounds.midY - line.midY) < nearest + line.height * 0.5 }
            .min { abs(lines[$0].bounds.minX - line.minX) < abs(lines[$1].bounds.minX - line.minX) }
    }

    private static func sameColumn(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxX, b.maxX) > max(a.minX, b.minX)
    }

    private static func isUsable(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) && rect.width > 0 && rect.height > 0
    }
}
