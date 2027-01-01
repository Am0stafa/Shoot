import Cocoa
import Vision

/// Covers what should not be seen. Vision reads the text or finds the faces and
/// people, `SensitiveTextDetector` says which text is sensitive, and every
/// match gets a censor.
enum AutoRedactor {

    enum Subject: Sendable {
        case sensitiveText, allText, faces, people
    }

    struct Request {
        var subject: Subject
        var image: NSImage
        /// Where `image` lies on the canvas, in points.
        var imageBounds: NSRect
        /// The part of the canvas to search.
        var area: NSRect
        var cover: CensorMode
        var color: NSColor
    }

    enum Outcome {
        case found([Annotation])
        case nothing
        /// Covers for what was found. Some of the text was only read by the fast
        /// model, so there can be more: this must not pass for a full search.
        case incomplete([Annotation])
        /// The area could not be searched. That is not the same as `nothing`:
        /// it must not pass for clean.
        case failed
    }

    /// How to read a piece of the image; see `VisionOCR.readText`.
    nonisolated struct ReadingOptions: Sendable {
        var emptyIsPlausible: Bool
        var waitsForAccurateModel: Bool
    }

    typealias TextReader = @Sendable (_ image: CGImage, _ options: ReadingOptions,
                                      _ completion: @escaping (Result<OCRReading, Error>) -> Void) -> Void

    /// Searches the request's area and calls `completion` once, on the main
    /// actor and never before this returns. Cancelling the task saves the rest
    /// of the search; the caller has to ignore what still arrives.
    @discardableResult
    static func run(_ request: Request, readText: @escaping TextReader = recognizeText,
                    completion: @escaping (Outcome) -> Void) -> Task<Void, Never> {
        let area = request.area.intersection(request.imageBounds)
        guard !area.isEmpty else { return Task { completion(.nothing) } }
        guard let pixels = request.image.backingCGImage,
              let region = Region(image: pixels, rect: request.imageBounds).cropped(to: area) else {
            return Task { completion(.failed) }
        }
        let subject = request.subject
        let detector = SensitiveTextDetector(kinds: RedactionPreferences.enabledKinds)
        let deliver: @MainActor (Findings?) async -> Void = { findings in
            guard let findings else { return completion(.failed) }
            let censors = await censors(over: findings.places, for: request)
            guard findings.isComplete else { return completion(.incomplete(censors)) }
            completion(censors.isEmpty ? .nothing : .found(censors))
        }
        // The search is the task itself. In a task of its own it would hear of a
        // cancellation only once the main actor has time to pass it on.
        return Task.detached(priority: .userInitiated) {
            await deliver(await findings(of: subject, in: region, detector: detector, readText: readText))
        }
    }

    // MARK: - Searching

    /// Pixels to search, and where on the canvas they are.
    nonisolated struct Region: @unchecked Sendable {
        let image: CGImage
        let rect: CGRect

        private var scaleX: CGFloat { CGFloat(image.width) / rect.width }
        private var scaleY: CGFloat { CGFloat(image.height) / rect.height }

        /// The pixels `area` touches, as the image has them: Vision reads small
        /// text better in the original than in a resampled copy.
        func cropped(to area: CGRect) -> Region? {
            guard rect.width > 0, rect.height > 0 else { return nil }
            // CGImage counts rows from the top.
            return part(CGRect(x: (area.minX - rect.minX) * scaleX, y: (rect.maxY - area.maxY) * scaleY,
                               width: area.width * scaleX, height: area.height * scaleY).integral)
        }

        private func part(_ pixels: CGRect) -> Region? {
            let crop = pixels.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard crop.width >= 1, crop.height >= 1, let cropped = image.cropping(to: crop) else { return nil }
            return Region(image: cropped,
                          rect: CGRect(x: rect.minX + crop.minX / scaleX, y: rect.maxY - crop.maxY / scaleY,
                                       width: crop.width / scaleX, height: crop.height / scaleY))
        }

        /// Vision's boxes are fractions of the image, from its bottom-left corner.
        func onCanvas(_ box: CGRect) -> CGRect {
            CGRect(x: rect.minX + box.minX * rect.width, y: rect.minY + box.minY * rect.height,
                   width: box.width * rect.width, height: box.height * rect.height)
        }

        /// The pieces to read a large region in. Vision shrinks an image before
        /// it reads it, and small text is lost on the way: with 11-point text on
        /// a Retina display it reads every line of a 2560-pixel-wide capture and
        /// not one of a 3456-pixel-wide one. Neighbours overlap far enough for a
        /// secret and the name in front of it to be whole in one of them.
        var pieces: [Region] {
            Self.pieces(width: image.width, height: image.height, scale: scaleX).compactMap(part)
        }

        /// The pixels of each piece, for a region this large with `scale` pixels per point.
        static func pieces(width: Int, height: Int, scale: CGFloat) -> [CGRect] {
            func starts(over length: Int, piece: Int, overlap: Double) -> [Int] {
                guard length > piece else { return [0] }
                let steps = (Double(length - piece) / (Double(piece) * (1 - overlap))).rounded(.up)
                return (0...Int(steps)).map { Int(Double(length - piece) * Double($0) / steps) }
            }
            let side = Int(pieceLength * max(1, scale))
            return starts(over: height, piece: side, overlap: 0.2).flatMap { y in
                starts(over: width, piece: side, overlap: 0.45).map { x in CGRect(x: x, y: y, width: side, height: side) }
            }
        }
        /// In points.
        private static let pieceLength: CGFloat = 1024
    }

    nonisolated static let recognizeText: TextReader = { image, options, completion in
        VisionOCR.readText(in: image, includeCharacterBoxes: true, emptyIsPlausible: options.emptyIsPlausible,
                           waitsForAccurateModel: options.waitsForAccurateModel, completionHandler: completion)
    }

    private nonisolated struct Findings {
        var places: [CGRect]
        var isComplete = true
    }

    /// The places to cover, or nil when part of the region could not be searched.
    private nonisolated static func findings(of subject: Subject, in region: Region, detector: SensitiveTextDetector,
                                             readText: TextReader) async -> Findings? {
        func text(_ places: (Page) -> [CGRect]) async -> Findings? {
            guard let pages = await read(region, with: readText) else { return nil }
            return Findings(places: merged(pages.flatMap(places)), isComplete: pages.allSatisfy(\.reading.isAccurate))
        }
        switch subject {
        case .faces:
            return await detected(by: VNDetectFaceRectanglesRequest(), in: region).map { Findings(places: $0) }
        case .people:
            return await detected(by: VNDetectHumanRectanglesRequest(), in: region).map { Findings(places: $0) }
        case .allText:
            return await text { page in page.reading.lines.map { padded(page.region.onCanvas($0.boundingBox)) } }
        case .sensitiveText:
            return await text { sensitivePlaces(in: $0, detector: detector) }
        }
    }

    private nonisolated struct Page {
        let region: Region
        let reading: OCRReading
    }

    /// One reading after the other: the OCR service works on one at a time.
    private nonisolated static func read(_ region: Region, with readText: TextReader) async -> [Page]? {
        var pages: [Page] = []
        func add(_ part: Region, emptyIsPlausible: Bool = false) async -> Bool {
            guard !Task.isCancelled else { return false }
            // With one piece read roughly the search is incomplete whatever comes
            // now, and the user has waited long enough for the accurate model.
            let options = ReadingOptions(emptyIsPlausible: emptyIsPlausible,
                                         waitsForAccurateModel: pages.allSatisfy(\.reading.isAccurate))
            let result = await withCheckedContinuation { continuation in
                readText(part.image, options) { continuation.resume(returning: $0) }
            }
            guard case .success(let reading) = result else { return false }
            pages.append(Page(region: part, reading: reading))
            return true
        }
        // A piece without text is nothing unusual, but it is also what a broken
        // service answers. So each of them gets a second opinion.
        let pieces = region.pieces
        for piece in pieces {
            guard await add(piece) else { return nil }
        }
        guard pieces.count > 1 else { return pages }
        // For lines that are too long for a piece, in large type. Of a large
        // image Vision reads nothing else, and often nothing at all.
        return await add(region, emptyIsPlausible: true) ? pages : nil
    }

    private nonisolated static func sensitivePlaces(in page: Page, detector: SensitiveTextDetector) -> [CGRect] {
        let lines = page.reading.lines
        let matches = detector.matches(in: lines.map {
            SensitiveTextDetector.Line(text: $0.text, bounds: page.region.onCanvas($0.boundingBox))
        })
        return SensitiveTextDetector.covering(matches).map { index, range in
            padded(page.region.onCanvas(lines[index].coverBox(for: range)))
        }
    }

    private nonisolated static func padded(_ rect: CGRect) -> CGRect { rect.insetBy(dx: -2, dy: -2) }

    /// What was read in two pieces gets one cover, not two on top of each other.
    nonisolated static func merged(_ places: [CGRect]) -> [CGRect] {
        func areOne(_ a: CGRect, _ b: CGRect) -> Bool {
            let shared = a.intersection(b)
            return a.contains(b) || b.contains(a)
                || shared.width > 0 && shared.height > max(a.height, b.height) * 0.6
        }
        var result: [CGRect] = []
        for place in places {
            var cover = place
            while let index = result.firstIndex(where: { areOne($0, cover) }) {
                cover = cover.union(result.remove(at: index))
            }
            result.append(cover)
        }
        return result
    }

    private nonisolated static func detected(by request: VNImageBasedRequest, in region: Region) async -> [CGRect]? {
        // Vision blocks its thread, which must not be one of Swift's own few.
        nonisolated(unsafe) let request = request
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try VNImageRequestHandler(cgImage: region.image, options: [:]).perform([request])
                    let found = request.results as? [VNDetectedObjectObservation] ?? []
                    continuation.resume(returning: found.map {
                        region.onCanvas($0.boundingBox).insetBy(dx: -4, dy: -4)
                    })
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - Covering

    private static func censors(over places: [CGRect], for request: Request) async -> [Annotation] {
        let group = UUID()
        var censors: [Annotation] = []
        var batchStart = CFAbsoluteTimeGetCurrent()
        for place in places {
            let censor = Annotation(tool: .pixelate, startPoint: place.origin,
                                    endPoint: NSPoint(x: place.maxX, y: place.maxY),
                                    color: request.color, strokeWidth: 0)
            censor.censorMode = request.cover
            censor.groupID = group
            if request.cover != .solid {
                censor.sourceImage = request.image
                censor.sourceImageBounds = request.imageBounds
            }
            censor.bakePixelate()
            censors.append(censor)
            // A page of blurred lines is a lot of work for one turn of the run loop.
            if CFAbsoluteTimeGetCurrent() - batchStart > 0.008 {
                await Task.yield()
                batchStart = CFAbsoluteTimeGetCurrent()
            }
        }
        return censors
    }
}

nonisolated extension OCRTextObservation {
    /// What to cover to hide `range`: its own box, or the whole line's when
    /// Vision can't say where the range starts and ends. A box made only from
    /// the characters that have one would leave the others showing.
    func coverBox(for range: Range<String.Index>) -> CGRect {
        let part = text[range]
        guard let first = part.firstIndex(where: { !$0.isWhitespace }),
              let last = part.lastIndex(where: { !$0.isWhitespace }),
              let start = boundingBox(for: first..<text.index(after: first)),
              let end = boundingBox(for: last..<text.index(after: last)),
              let whole = boundingBox(for: first..<text.index(after: last)) else { return boundingBox }
        return start.union(end).union(whole)
    }
}
