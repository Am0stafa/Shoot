import AppKit
import XCTest

/// Reads what a test says is on screen, letter by letter: what is cut off or
/// lies under something isn't read.
nonisolated final class ScreenReaderStub: @unchecked Sendable {
    struct Line {
        let text: String
        /// Of the letters, in pixels from the top-left corner.
        let rect: CGRect
        /// Where it can be seen at all, and what lies on it there.
        var window = CGRect.infinite, above: [CGRect] = []
        /// Pixels per point: Vision is short of the letters by more of them on a Retina display.
        var scale: CGFloat = 1

        /// Where some of the letters are. Vision's boxes are a few pixels short.
        func box(_ letters: Range<Int>) -> CGRect {
            let all = Sheet.width(text), left = Sheet.width(String(text.prefix(letters.lowerBound))), right = Sheet.width(String(text.prefix(letters.upperBound)))
            return CGRect(x: rect.minX + rect.width * left / all, y: rect.minY + 3 * scale, width: rect.width * (right - left) / all, height: rect.height - 5 * scale)
        }

        /// The letters that can be made out in a part of the frame.
        func legible(in area: CGRect = .infinite) -> [Int] {
            (0..<text.count).filter { letter in
                let box = box(letter..<letter + 1), seen = box.intersection(window).intersection(area)
                func size(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
                return size(seen) >= 0.75 * size(box) && !above.contains { size($0.intersection(box)) > 0.25 * size(box) }
            }
        }
    }

    private let lock = NSLock()
    private let lines: @Sendable (Double) -> [Line]
    private var pictures: [PrivateInfoSearch.Picture] = [], patience: [Bool] = []
    /// What to answer instead, by the number of the reading.
    var answer: @Sendable (Int, OCRReading) -> Result<OCRReading, Error>? = { .success($1) }

    init(lines: @escaping @Sendable (Double) -> [Line]) { self.lines = lines }

    var reads: [PrivateInfoSearch.Picture] {
        lock.lock()
        defer { lock.unlock() }
        return pictures
    }

    /// Whether each of them was to wait until macOS has compiled the accurate model.
    var waits: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return patience
    }

    func read(_ picture: PrivateInfoSearch.Picture, _ options: AutoRedactor.ReadingOptions, _ completion: @escaping (Result<OCRReading, Error>) -> Void) {
        lock.lock()
        pictures.append(picture)
        patience.append(options.waitsForAccurateModel)
        let number = pictures.count - 1
        lock.unlock()
        let read = lines(picture.time).compactMap { observation(of: $0, in: picture.area) }
        // Nil: it hangs.
        guard let answer = answer(number, OCRReading(lines: read, isAccurate: true)) else { return }
        DispatchQueue.global().async { completion(answer) }
    }

    private func observation(of line: Line, in area: CGRect) -> OCRTextObservation? {
        let letters = line.legible(in: area)
        guard letters.count >= 3 else { return nil }
        // One space for whatever is missing in between.
        var text = "", places: [Int?] = [], last: Int?
        for letter in letters {
            if let last, letter > last + 1 { (text, places) = (text + " ", places + [nil]) }
            text.append(line.text[line.text.index(line.text.startIndex, offsetBy: letter)])
            places.append(letter)
            last = letter
        }
        func box(_ range: Range<Int>) -> CGRect? {
            let there = places[range].compactMap { $0 }
            guard let first = there.first, let last = there.last else { return nil }
            let box = line.box(first..<last + 1)
            return CGRect(x: (box.minX - area.minX) / area.width, y: 1 - (box.maxY - area.minY) / area.height, width: box.width / area.width, height: box.height / area.height)
        }
        let written = text
        return OCRTextObservation(text: written, boundingBox: box(0..<places.count) ?? .zero) { range in
            box(written.distance(from: written.startIndex, to: range.lowerBound)..<written.distance(from: written.startIndex, to: range.upperBound))
        }
    }
}
