import CoreGraphics
import Foundation

/// The text in a picture, for a PDF of it.
///
/// Vision shrinks a large picture before it reads it, and small text is lost on the way. So a wide or
/// long capture is read in overlapping pieces, like automatic redaction does it, and what was read in
/// two of them is put together again.
nonisolated extension PDFImage {

    /// What was recognized, and whether that is all there is.
    struct Text: Sendable, Equatable {
        var words: [Word] = []
        var isComplete = true
    }

    /// Text that is still being recognized.
    struct Reading: Sendable {
        let text: Task<Text, Never>
        /// How long a file waits for it, in seconds: text to select is an extra.
        var patience: TimeInterval = 5
    }

    /// Reads the text in `picture`, except what touches one of `covers`. What only the fast model can
    /// read is left out as well: its mistakes would stay in the file.
    static func read(_ picture: ImageEncoder.PreparedImage, outside covers: [CGRect],
                     with readText: @escaping AutoRedactor.TextReader = AutoRedactor.recognizeText) -> Reading {
        let size = picture.size
        let scale = ImageEncoder.dpi(pixelWidth: size.width, pixelHeight: size.height, pointSize: picture.image.pointSize) / 72
        let page = CGSize(width: Double(size.width) / scale, height: Double(size.height) / scale)
        let count = AutoRedactor.Region.pieces(width: size.width, height: size.height, scale: scale).count
        let text = Task.detached(priority: .userInitiated) { () -> Text in
            guard let pixels = try? await MediaExportIO.perform({ try picture.pixelsForEncoding() }) else { return Text(isComplete: false) }
            var pieces: [Piece] = []
            for part in AutoRedactor.Region(image: pixels, rect: CGRect(origin: .zero, size: page)).pieces {
                // Where the accurate model doesn't answer once, it won't for the others either.
                guard !Task.isCancelled, let lines = await lines(in: part.image, with: readText) else { break }
                pieces.append(Piece(rect: part.rect, lines: lines))
            }
            return Text(words: words(in: pieces, of: page, outside: covers), isComplete: pieces.count == count)
        }
        return Reading(text: text, patience: 5 + 3 * Double(count - 1))
    }

    private static func lines(in image: CGImage, with readText: AutoRedactor.TextReader) async -> [OCRTextObservation]? {
        await withCheckedContinuation { continuation in
            readText(image, .init(emptyIsPlausible: false, waitsForAccurateModel: false)) { result in
                guard case .success(let reading) = result, reading.isAccurate else { return continuation.resume(returning: nil) }
                continuation.resume(returning: reading.lines)
            }
        }
    }

    /// What was recognized by the time the file is written.
    @MainActor static func text(of reading: Reading?) async -> Text {
        guard let reading else { return Text() }
        var text = Text(isComplete: false)
        if await !RecordingEngine.waitAtMost(reading.patience, for: { text = await reading.text.value }) { reading.text.cancel() }
        return text
    }

    // MARK: - Lines

    static func words(of lines: [OCRTextObservation], outside covers: [CGRect]) -> [Word] {
        lines.flatMap { line -> [Word] in
            let parts = line.text.split(whereSeparator: \.isWhitespace)
            var words = parts.compactMap { part in
                line.boundingBox(for: part.startIndex..<part.endIndex).map { box in
                    // As high as the line, or a reader would find its words on several lines.
                    Word(text: String(part), place: CGRect(x: box.minX, y: line.boundingBox.minY,
                                                           width: box.width, height: line.boundingBox.height))
                }
            }
            if words.count < parts.count { words = [Word(text: parts.joined(separator: " "), place: line.boundingBox)] }
            return visible(words, outside: covers)
        }
    }

    private static func visible(_ line: [Word], outside covers: [CGRect]) -> [Word] {
        var words = line.filter { word in !covers.contains { $0.intersects(word.place) } }
        if !words.isEmpty { words[words.count - 1].endsLine = true }
        return words
    }

    // MARK: - Lines of several pieces

    /// A part of a picture that was read on its own.
    struct Piece {
        /// In points, from the bottom left corner of the picture.
        let rect: CGRect
        let lines: [OCRTextObservation]
    }

    /// A word, or a character of a long one: a whole line is one word in Chinese. The pieces overlap so
    /// far that each of these is whole in one of them.
    private struct Token {
        let text: String
        let box: CGRect
        /// It belongs to the word of the one before it.
        let continues: Bool
        let piece: Int, line: Int
        /// How far it is from where its piece was cut out of the picture.
        let margin: CGFloat
    }
    private static let longestToken: CGFloat = 200

    /// The words of all pieces, each of them once, in lines that go on from one piece to the next.
    static func words(in pieces: [Piece], of page: CGSize, outside covers: [CGRect]) -> [Word] {
        if pieces.count == 1, pieces[0].rect.size == page { return words(of: pieces[0].lines, outside: covers) }
        let tokens = whole(pieces.enumerated().flatMap { index, piece in
            piece.lines.enumerated().flatMap { self.tokens(of: $1, line: $0, in: piece, index, of: page) }
        })
        var lines: [[Token]] = []
        for token in tokens {
            if let last = lines.last?.last, last.piece == token.piece, last.line == token.line {
                lines[lines.count - 1].append(token)
            } else {
                lines.append([token])
            }
        }
        let toPage = CGAffineTransform(scaleX: 1 / page.width, y: 1 / page.height)
        return joined(lines).flatMap { line -> [Word] in
            let height = line.map(\.box).reduce(CGRect.null) { $0.union($1) }
            var words: [Word] = []
            for token in line {
                let place = CGRect(x: token.box.minX, y: height.minY, width: token.box.width, height: height.height).applying(toPage)
                if token.continues, let last = words.popLast() {
                    words.append(Word(text: last.text + token.text, place: last.place.union(place)))
                } else {
                    words.append(Word(text: token.text, place: place))
                }
            }
            return visible(words, outside: covers)
        }
    }

    private static func tokens(of line: OCRTextObservation, line number: Int, in piece: Piece, _ index: Int, of page: CGSize) -> [Token] {
        func token(_ text: Substring, at box: CGRect, continues: Bool = false) -> Token {
            // As high as the line, like a word of a picture that is read as a whole.
            let box = CGRect(x: piece.rect.minX + box.minX * piece.rect.width,
                             y: piece.rect.minY + line.boundingBox.minY * piece.rect.height,
                             width: box.width * piece.rect.width, height: line.boundingBox.height * piece.rect.height)
            let margin = min(piece.rect.minX < 1 ? .infinity : box.minX - piece.rect.minX,
                             piece.rect.maxX > page.width - 1 ? .infinity : piece.rect.maxX - box.maxX,
                             piece.rect.minY < 1 ? .infinity : box.minY - piece.rect.minY,
                             piece.rect.maxY > page.height - 1 ? .infinity : piece.rect.maxY - box.maxY)
            return Token(text: String(text), box: box, continues: continues, piece: index, line: number, margin: margin)
        }
        var tokens: [Token] = []
        for part in line.text.split(whereSeparator: \.isWhitespace) {
            guard let box = line.boundingBox(for: part.startIndex..<part.endIndex) else { return [token(line.text[...], at: line.boundingBox)] }
            let letters = box.width * piece.rect.width > longestToken ? part.indices.compactMap { place -> Token? in
                let letter = place..<part.index(after: place)
                return line.boundingBox(for: letter).map { token(part[letter], at: $0, continues: place != part.startIndex) }
            } : []
            tokens += letters.count == part.count ? letters : [token(part, at: box)]
        }
        return tokens
    }

    /// Of what was read in two pieces, only what lies farther from the edge of its own. What touches that
    /// edge may be cut off, and is whole in another one.
    private static func whole(_ tokens: [Token]) -> [Token] {
        var isKept = [Bool](repeating: false, count: tokens.count)
        var keptByRow: [Int: [Int]] = [:]
        for index in tokens.indices.sorted(by: { (tokens[$1].margin, $0) < (tokens[$0].margin, $1) }) {
            let token = tokens[index], box = token.box
            guard box.width > 0, box.height > 0, token.margin > 4 else { continue }
            let rows = Int(box.minY / 64)...Int(box.maxY / 64)
            let isThere = rows.contains { row in
                (keptByRow[row] ?? []).contains { other in
                    let common = tokens[other].box.intersection(box)
                    return tokens[other].piece != token.piece && common.width * common.height
                        > min(tokens[other].box.width * tokens[other].box.height, box.width * box.height) / 2
                }
            }
            guard !isThere else { continue }
            isKept[index] = true
            for row in rows { keptByRow[row, default: []].append(index) }
        }
        return tokens.indices.filter { isKept[$0] }.map { tokens[$0] }
    }

    /// Lines that go on in the piece beside theirs become one.
    private static func joined(_ parts: [[Token]]) -> [[Token]] {
        struct Line { var parts: [[Token]], box: CGRect }
        var lines: [Line] = []
        for part in parts {
            let box = part.map(\.box).reduce(CGRect.null) { $0.union($1) }
            let match = lines.lastIndex { line in
                let height = min(line.box.height, box.height)
                let gap = max(box.minX - line.box.maxX, line.box.minX - box.maxX)
                return !line.parts.contains { $0[0].piece == part[0].piece }
                    && min(line.box.maxY, box.maxY) - max(line.box.minY, box.minY) > height / 2
                    && gap > -height && gap < 2 * height
            }
            if let match {
                lines[match].parts.append(part)
                lines[match].box = lines[match].box.union(box)
            } else {
                lines.append(Line(parts: [part], box: box))
            }
        }
        return lines.map { line in
            let fromTheLeft = line.parts.sorted { $0[0].box.midX < $1[0].box.midX }
            return Array((isRightToLeft(line.parts) ? fromTheLeft.reversed() : fromTheLeft).joined())
        }
    }

    private static func isRightToLeft(_ parts: [[Token]]) -> Bool {
        if let part = parts.first(where: { $0.count > 1 }) { return part[0].box.midX > part[part.count - 1].box.midX }
        return parts.first?.first?.text.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) } ?? false
    }
}
