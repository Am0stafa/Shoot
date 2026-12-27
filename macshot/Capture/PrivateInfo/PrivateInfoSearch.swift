import CoreImage
import Foundation

/// Looks through a recording for text that nobody else should read, and works
/// out where it has to be covered, from its first frame to its last one.
///
/// It goes through the recording once. What is new on screen is read as soon as
/// it rests (`ReadMap`). What was found is followed from there: forwards along
/// with the rest of the recording, and back to where it came into sight.
///
/// Nothing that was read leaves the memory, not even with the result. And what
/// couldn't be read is part of the result: that nothing was found means
/// something only when everything was read.
nonisolated enum PrivateInfoSearch {
    typealias Kind = SensitiveTextDetector.Kind

    struct Request: Sendable {
        let frames: MovieFrames
        var kinds: Set<Kind>
        /// Where each take of a joined recording starts, but for the first one.
        /// Nothing is followed from one take into the next.
        var takeStarts: [Double] = []
        /// How large text is: pixels of the video per point of the screen.
        var pixelsPerPoint: CGFloat = 1
        /// Bytes for the last frames, which are looked at again when something was found.
        var memory = 200 << 20
    }

    /// A part of a frame that has to be read.
    struct Picture: @unchecked Sendable {
        let image: CGImage
        /// What it shows, in pixels of the frame from its top-left corner.
        let area: CGRect
        /// When that was on screen.
        let time: Double
    }

    /// Reads the text of one picture, and calls back once. There is never more
    /// than one at a time.
    typealias Reader = @Sendable (Picture, AutoRedactor.ReadingOptions, @escaping (Result<OCRReading, Error>) -> Void) -> Void

    static let readText: Reader = { picture, options, completion in AutoRedactor.recognizeText(picture.image, options, completion) }

    struct Progress: Equatable, Sendable {
        /// From 0 to 1.
        var share = 0.0
        /// How many places were found up to there.
        var found = 0
        /// The text recognition takes its time. The first time that can be a
        /// minute.
        var isWaiting = false
    }

    struct Outcome: Sendable {
        var findings: [PrivateFinding] = []
        /// When something was on screen that nobody has read, or only roughly.
        var unread: [ClosedRange<Double>] = []
        /// The text recognition has failed, or only its fast model answered,
        /// which misses small text.
        var isReaderFailing = false

        /// Only then "nothing found" is true.
        var isComplete: Bool { unread.isEmpty && !isReaderFailing }
    }

    /// - Parameter progress: On the queue this runs on, which it keeps busy.
    static func run(_ request: Request, readText: @escaping Reader = readText, cancellation: MediaExportCancellation,
                    progress: @escaping (Progress) -> Void) throws -> Outcome {
        let run = Run(request, readText: readText, cancellation: cancellation, progress: progress)
        try request.frames.read(from: 0, to: request.frames.duration, cancellation: cancellation) { pixels, time in
            try run.look(at: pixels, at: time)
            return true
        }
        return try run.finish()
    }
}

private nonisolated extension PrivateInfoSearch {
    struct Frame {
        let plane: LumaPlane
        let pixels: CVPixelBuffer
        let time: Double
    }

    /// It is followed in both directions from the frame it was read in.
    final class Follow {
        var kind: Kind
        /// Everything that was read there, as it is compared. In memory only.
        var texts: Set<String>
        let backwards: TextTrail, forwards: TextTrail
        let readAt: Double
        /// The same text before all of it was there.
        var earlier: [Sighting] = []
        var picture: CGImage?

        init?(_ found: FoundText, at place: CGRect, in frame: Frame) {
            guard let backwards = TextTrail(place, in: frame.plane, at: frame.time, isBackwards: true),
                  let forwards = TextTrail(place, in: frame.plane, at: frame.time, isBackwards: false) else { return nil }
            kind = found.kind
            texts = [found.text]
            readAt = frame.time
            self.backwards = backwards
            self.forwards = forwards
        }

        func add(_ found: FoundText) {
            texts.insert(found.text)
            if found.kind.severity > kind.severity { kind = found.kind }
        }
    }

    /// A text that has gone, without the frames it was followed through. A list that scrolls
    /// leaves hundreds of them.
    struct Past {
        let texts: Set<String>, kind: Kind, picture: CGImage?, readAt: Double
        let sighting: Sighting, take: Double
    }

    final class Run {
        private let request: Request, cancellation: MediaExportCancellation
        private let detector: SensitiveTextDetector
        private let reader: PatientReader
        private let report: (Progress) -> Void
        private var progress = Progress()
        private let images = CIContext(options: [.cacheIntermediates: false])
        private let looks = LookComparison()

        private var map: ReadMap?
        /// What was read, and is still there.
        private let text = ScreenText()
        private var history: PlaneHistory
        private var last: Frame?
        private var takeStart = 0.0, takeStarts: ArraySlice<Double>
        /// What is being followed, and what has gone.
        private var active: [Follow] = [], done: [Past] = []
        private var unread: [ClosedRange<Double>] = []
        /// Some of that may still be on screen.
        private var hasIllegible = false
        /// How far things moved from the frame before to the one at a time, by `key(_:)`.
        private var moves: [Int: [ReadMap.Shift]] = [:]
        /// When and where a picture was moving too much to be read, as a part of the frame.
        private var flashed: [(time: ClosedRange<Double>, area: CGRect)] = []

        init(_ request: Request, readText: @escaping Reader, cancellation: MediaExportCancellation, progress: @escaping (Progress) -> Void) {
            self.request = request
            self.cancellation = cancellation
            history = PlaneHistory(limit: request.memory)
            report = progress
            detector = SensitiveTextDetector(kinds: request.kinds)
            reader = PatientReader(readText, cancellation: cancellation)
            takeStarts = request.takeStarts.filter { $0 > 0 }.sorted()[...]
            reader.onWaiting = { [unowned self] isWaiting in
                self.progress.isWaiting = isWaiting
                self.report(self.progress)
            }
        }

        // MARK: Frame by frame

        func look(at pixels: CVPixelBuffer, at time: Double) throws {
            if let start = takeStarts.first, time > start - 0.001 {
                // What comes now has nothing to do with what was.
                try endTake(at: start - 0.002)
                takeStarts = takeStarts.drop { $0 < time + 0.001 }
                takeStart = time
            } else if let last, last.plane.width != CVPixelBufferGetWidth(pixels) || last.plane.height != CVPixelBufferGetHeight(pixels) {
                // Somebody has joined two videos. Nothing is in its place in a picture of another size.
                try endTake(at: max(last.time, time - 0.002))
                takeStart = time
            }
            guard let (plane, isSame) = history.append(pixels, at: time) else { throw MovieFrames.ReadError.unreadable }
            defer {
                progress.share = min(1, time / max(0.001, request.frames.duration))
                progress.found = active.count + done.count
                report(progress)
            }
            guard !isSame || last == nil else { return }
            let next = Frame(plane: plane, pixels: pixels, time: time)
            guard let last, let map else {
                map = ReadMap(width: plane.width, height: plane.height, scale: request.pixelsPerPoint)
                map?.begin(with: plane, at: time)
                self.last = next
                return
            }
            map.findSlowChanges(in: last.plane, since: last.time, until: time)
            let step = map.compare(last.plane, with: plane), reading = map.reading(until: time, before: step)
            let moved = step.shifts.filter { $0 != .zero }
            if !moved.isEmpty { moves[Self.key(time)] = moved }
            if !reading.missed.isEmpty { unread.append(min(last.time, map.unreadSince(in: reading.missed) ?? last.time)...time) }
            if !reading.flashed.isEmpty {
                let area = reading.flashed.reduce(CGRect.null) { $0.union($1) }, part = CGAffineTransform(scaleX: 1 / CGFloat(plane.width), y: 1 / CGFloat(plane.height))
                flashed.append((min(last.time, map.unreadSince(in: reading.flashed) ?? last.time)...time, area.applying(part)))
            }
            try read(reading.areas, until: time, isHurried: reading.isHurried)
            noteIllegible(until: time)

            let before = active.map(\.forwards.cover), wereInSight = active.map(\.forwards.isInSight), active = active
            DispatchQueue.concurrentPerform(iterations: active.count) { _ = try? active[$0].forwards.look(at: plane, at: time, hints: step.shifts) }
            map.go(step, from: last.plane, to: plane, at: time, notKnowing: before)
            for (index, follow) in active.enumerated() {
                checkWhereItWent(follow, from: before[index], wasInSight: wereInSight[index], in: last.plane, to: plane, shifts: step.shifts, at: time)
            }
            for place in text.go(from: last.plane, at: last.time, to: plane, shifts: step.shifts) { map.forget(place) }
            for follow in active where follow.forwards.isOver { end(follow) }
            self.active.removeAll { $0.forwards.isOver }
            self.last = next
        }

        func finish() throws -> Outcome {
            try endTake(at: request.frames.duration)
            var outcome = Outcome()
            outcome.isReaderFailing = reader.isFailing
            // A window that opens or a page that is zoomed shows what is there before or
            // after. What goes on for longer is a film.
            let glimpses = flashed.filter { isGlimpse($0.time, $0.area) }.map(\.time.lowerBound)
            outcome.unread = Self.merged(unread + Self.merged(flashed.map(\.time)).filter { flash in
                flash.upperBound - flash.lowerBound >= 1 || glimpses.contains(where: flash.contains)
            })
            outcome.findings = PrivateFinding.limited(Self.findings(done))
            return outcome
        }

        /// Something private that came with an animation, or went with one, is in it too, in
        /// other sizes and other places. Its cover knows nothing of them.
        private func isGlimpse(_ time: ClosedRange<Double>, _ area: CGRect) -> Bool {
            done.contains { past in
                let seen = past.sighting.seen, places = past.sighting.places
                return [(seen.lowerBound, places[0].rect), (seen.upperBound, places[places.count - 1].rect)].contains { edge, place in
                    time.lowerBound - 0.1 <= edge && edge <= time.upperBound + 0.1 && area.intersects(place)
                }
            }
        }

        /// The last frame is up until `limit`, and nothing comes after it.
        private func endTake(at limit: Double) throws {
            guard let last, let map else { return }
            map.findSlowChanges(in: last.plane, since: last.time, until: limit)
            try read(map.reading(until: limit, before: nil).areas, until: limit)
            noteIllegible(until: limit)
            for follow in active {
                try follow.forwards.finish(at: limit)
                end(follow)
            }
            active = []
            history.removeAll()
            text.removeAll()
            (self.last, self.map) = (nil, nil)
            moves = [:]
        }

        private func end(_ follow: Follow) {
            let limits = takeStart...max(takeStart, takeStarts.first.map { $0 - 0.002 } ?? request.frames.duration)
            guard let sighting = Sighting(follow.backwards, follow.forwards, in: limits),
                  let whole = Sighting.joined([sighting] + follow.earlier) else { return }
            done += whole.split(after: TextTrail.patience).map {
                Past(texts: follow.texts, kind: follow.kind, picture: follow.picture, readAt: follow.readAt, sighting: $0, take: takeStart)
            }
        }

        /// Something private has to be somewhere where a cover is, or be read again.
        /// The map takes it for read wherever it goes: it can't know that it was
        /// lost on the way, or that there are two of it now. Where nothing has moved since
        /// it went out of sight, that was done then: in every frame it would take hours.
        private func checkWhereItWent(_ follow: Follow, from place: CGRect, wasInSight: Bool, in old: LumaPlane, to new: LumaPlane,
                                      shifts: [ReadMap.Shift], at time: Double) {
            let isLost = follow.forwards.isOver
            for shift in [.zero] + shifts.filter({ $0 != .zero }) where shift != .zero || isLost || wasInSight {
                let there = place.offsetBy(dx: CGFloat(shift.x), dy: CGFloat(shift.y))
                if !isLost {
                    if active.contains(where: { $0.forwards.isInSight && $0.forwards.cover.insetBy(dx: -2, dy: -2).contains(there) }) { continue }
                    guard looks.isSame(old, place.integral.intersection(old.bounds), new, movedBy: shift) else { continue }
                }
                map?.renew(there, at: time)
            }
        }

        // MARK: Reading

        /// Reads parts of the last frame, which was up until `time`, and starts to
        /// follow what is found there.
        private func read(_ areas: [CGRect], until time: Double, isHurried: Bool = false) throws {
            guard let last, let map, !areas.isEmpty || text.hasNews else { return }
            var fresh: [Follow] = []
            func start(_ texts: [FoundText]) {
                for found in texts { if let follow = follow(found, in: last, among: fresh) { fresh.append(follow) } }
            }
            for area in areas {
                let (texts, isRead) = reader.hasGivenUp ? ([], false) : try texts(in: area, of: last)
                if !isRead {
                    unread.append(min(last.time, map.unreadSince(in: [area]) ?? last.time)...time)
                    hasIllegible = true
                }
                map.markRead([area], on: last.plane, until: time, isHurried: isHurried, isLegible: isRead)
                start(texts)
            }
            // A password beside a word that was read long ago.
            let known = text.secrets(by: detector)
            start(Self.merged(known.now))
            for follow in fresh { map.forget(follow.forwards.cover) }
            if !fresh.isEmpty { try goBack(fresh, from: last) }
            active += fresh
            // Or one that was there before the word came.
            try lookBack(for: known.before)
        }

        /// What nobody could read is on screen for as long as it stays, and not only in the
        /// frame in which that was tried.
        private func noteIllegible(until time: Double) {
            guard hasIllegible, let last, let map else { return }
            hasIllegible = map.hasIllegible
            if hasIllegible { unread.append(last.time...max(last.time, time)) }
        }

        /// - Returns: What is private in `area`, and whether all of it could be read.
        private func texts(in area: CGRect, of frame: Frame) throws -> ([FoundText], Bool) {
            guard let image = picture(of: area, in: frame) else { return ([], false) }
            // The pieces are measured in points, from the bottom.
            let scale = max(1, request.pixelsPerPoint)
            func pixels(_ rect: CGRect) -> CGRect {
                CGRect(x: rect.minX * scale, y: -rect.maxY * scale, width: rect.width * scale, height: rect.height * scale)
            }
            let region = AutoRedactor.Region(image: image, rect: CGRect(x: area.minX / scale, y: -area.maxY / scale,
                                                                        width: area.width / scale, height: area.height / scale))
            var parts = region.pieces.map { (region: $0, isSecondLook: false) }
            // For lines in large type, which are too long for a piece.
            if parts.count > 1 { parts.append((region, true)) }
            var found: [FoundText] = [], isRead = true
            for part in parts {
                let reading = try reader.read(Picture(image: part.region.image, area: pixels(part.region.rect), time: frame.time), isSecondLook: part.isSecondLook)
                guard let reading else { isRead = false; continue }
                if !reading.isAccurate { isRead = false }
                let lines = reading.lines.map { ScreenText.Line($0, in: pixels(part.region.rect)) }
                text.add(lines, isSecondLook: part.isSecondLook)
                found += ScreenText.secrets(in: lines, by: detector)
            }
            return (Self.merged(found), isRead)
        }

        private func picture(of area: CGRect, in frame: Frame) -> CGImage? {
            let picture = CIImage(cvPixelBuffer: frame.pixels), part = area.integral.intersection(frame.plane.bounds)
            guard !part.isNull, part.width >= 1, part.height >= 1 else { return nil }
            return images.createCGImage(picture, from: CGRect(x: part.minX, y: CGFloat(frame.plane.height) - part.maxY, width: part.width, height: part.height))
        }

        /// For the list of results: the first words of it, and what is around them.
        private func smallPicture(of box: CGRect, in frame: Frame) -> CGImage? {
            var area = box.insetBy(dx: -box.height * 2, dy: -box.height).intersection(frame.plane.bounds)
            guard !area.isNull, area.height > 0 else { return nil }
            let most = PrivateFinding.pictureSize
            area.size.width = min(area.width, area.height * most.width / most.height)
            guard let picture = picture(of: area, in: frame) else { return nil }
            let scale = most.height / CGFloat(picture.height)
            guard scale < 1 else { return picture }
            let small = CIImage(cgImage: picture).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            return images.createCGImage(small, from: CGRect(x: 0, y: 0, width: max(1, small.extent.width.rounded(.down)), height: most.height))
        }

        // MARK: Following

        /// - Returns: nil when it is being followed already.
        private func follow(_ found: FoundText, in frame: Frame, among fresh: [Follow]) -> Follow? {
            let scale = max(1, request.pixelsPerPoint)
            var place = place(of: found)
            // The least that has to be under a cover, to the last letter.
            let letters = found.box.insetBy(dx: -max(3 * scale, found.box.height * 0.25), dy: -max(3 * scale, found.box.height * 0.2))
            var older: [Follow] = [], returned: [Follow] = []
            for other in active + fresh where other.forwards.isInSight {
                let there = other.forwards.cover, shared = there.intersection(place)
                guard shared.width * shared.height > 0.5 * min(there.width * there.height, place.width * place.height) else { continue }
                // Another text may only be passing here, or its cover has gone astray.
                let isSame = other.texts.contains { $0.contains(found.text) } || other.forwards.isAsItWas
                if isSame, there.contains(letters) {
                    guard other.forwards.hasBeenAway else {
                        other.add(found)
                        return nil
                    }
                    // Nobody has seen how it came back. The next one looks for that from here.
                    returned.append(other)
                    continue
                }
                guard isSame || other.texts.contains(where: { found.text.contains($0) }) else { continue }
                // There is more of it by now: somebody types it, or it comes out from under
                // something.
                place = place.union(there)
                older.append(other)
            }
            guard let follow = follow(found, at: place, in: frame) else { return nil }
            for other in returned {
                follow.texts.formUnion(other.texts)
                active.removeAll { $0 === other }
                try? other.forwards.finish(at: frame.time)
                end(other)
            }
            for other in older {
                // One cover from now on, with everything that the other one knows.
                follow.texts.formUnion(other.texts)
                if other.kind.severity > follow.kind.severity { follow.kind = other.kind }
                follow.earlier += other.earlier
                if let index = active.firstIndex(where: { $0 === other }) {
                    active.remove(at: index)
                    let limits = takeStart...max(takeStart, frame.time)
                    try? other.forwards.finish(at: frame.time)
                    if let sighting = Sighting(other.backwards, other.forwards, in: limits) { follow.earlier.append(sighting) }
                }
            }
            return follow
        }

        /// All of a text that has to be covered. Vision's boxes are short of the letters by
        /// a few pixels.
        private func place(of found: FoundText) -> CGRect {
            found.box.insetBy(dx: -found.box.height * 0.6, dy: -max(4 * max(1, request.pixelsPerPoint), found.box.height * 0.25))
        }

        private func follow(_ found: FoundText, at place: CGRect, in frame: Frame) -> Follow? {
            // With so little to see that its surroundings have to help.
            guard let follow = Follow(found, at: place, in: frame)
                    ?? Follow(found, at: place.insetBy(dx: -2 * place.height, dy: -place.height), in: frame) else {
                unread.append(frame.time...frame.time + 0.1)
                return nil
            }
            follow.picture = smallPicture(of: found.box, in: frame)
            return follow
        }

        /// These have turned out to be private, and were on screen before. Each is followed
        /// from the last frame that had it then, in both directions.
        private func lookBack(for texts: [(text: FoundText, time: Double)]) throws {
            guard let last else { return }
            for (time, texts) in Dictionary(grouping: texts.filter { !isCovered($0.text, at: $0.time) }, by: \.time).sorted(by: { $0.key < $1.key }) {
                var fresh: [Follow]?
                try request.frames.read(from: time, to: last.time + 0.000_1, cancellation: cancellation) { pixels, at in
                    guard let plane = LumaPlane(pixels) else { throw MovieFrames.ReadError.unreadable }
                    if let fresh {
                        let hints = moves[Self.key(at)] ?? []
                        DispatchQueue.concurrentPerform(iterations: fresh.count) { _ = try? fresh[$0].forwards.look(at: plane, at: at, hints: hints) }
                    } else {
                        let frame = Frame(plane: plane, pixels: pixels, time: at)
                        let found = Self.merged(texts.map(\.text)).compactMap { follow($0, at: place(of: $0), in: frame) }
                        fresh = found
                        try goBack(found, from: frame)
                    }
                    return fresh?.contains { !$0.forwards.isOver } == true
                }
                for follow in fresh ?? [] {
                    // It has come upon the same text somewhere else, and another one is at that.
                    if follow.forwards.isInSight, isFollowed(follow) { try follow.forwards.finish(at: last.time) }
                    if follow.forwards.isOver { end(follow) } else { active.append(follow) }
                }
            }
        }

        /// Whether a cover of the same text was there at a time that is over.
        private func isCovered(_ found: FoundText, at time: Double) -> Bool {
            guard let plane = last?.plane else { return false }
            let width = CGFloat(plane.width), height = CGFloat(plane.height)
            func holds(_ places: [Sighting.Place]) -> Bool {
                places.contains { place in
                    place.start <= time + 0.000_1 && place.end > time + 0.000_1 && place.state == .seen
                        && CGRect(x: place.rect.minX * width, y: place.rect.minY * height, width: place.rect.width * width, height: place.rect.height * height).contains(found.box)
                }
            }
            return active.contains { $0.texts.contains(found.text) && (holds($0.backwards.sight.places) || holds($0.forwards.sight.places)) }
                || done.contains { $0.texts.contains(found.text) && holds($0.sighting.places) }
        }

        /// Whether another one is at the same text.
        private func isFollowed(_ follow: Follow) -> Bool {
            let place = follow.forwards.cover
            return active.contains { other in
                let there = other.forwards.cover, shared = there.intersection(place)
                return other.forwards.isInSight && shared.width * shared.height > 0.5 * min(there.width * there.height, place.width * place.height)
                    && other.texts.contains { one in follow.texts.contains { one.contains($0) || $0.contains(one) } }
            }
        }

        private static func key(_ time: Double) -> Int { Int((time * 100_000).rounded()) }

        /// Follows what was found in a frame back to where it came from.
        private func goBack(_ fresh: [Follow], from frame: Frame) throws {
            var open = fresh, after = frame.time
            func look(at plane: LumaPlane, at time: Double) throws -> Bool {
                // Between two frames everything goes the other way now.
                let trails = open, hints = (moves[Self.key(after)] ?? []).map { ReadMap.Shift(x: -$0.x, y: -$0.y) }
                after = time
                DispatchQueue.concurrentPerform(iterations: trails.count) { _ = try? trails[$0].backwards.look(at: plane, at: time, hints: hints) }
                open.removeAll { $0.backwards.isOver }
                return !open.isEmpty
            }
            var reached = frame.time
            for entry in history.entries.reversed() where entry.time < frame.time - 0.000_1 {
                try cancellation.check()
                guard try look(at: entry.plane, at: entry.time) else { return }
                reached = entry.time
            }
            // Most of the time that was enough. If not, the recording has it.
            if reached > takeStart + 0.000_1 {
                try request.frames.readBackwards(from: reached, to: takeStart, cancellation: cancellation, look)
            }
            for follow in open { try follow.backwards.finish(at: takeStart) }
        }

        // MARK: Results

        /// What was read in two pieces is one text.
        private static func merged(_ texts: [FoundText]) -> [FoundText] {
            func areOne(_ a: CGRect, _ b: CGRect) -> Bool {
                let shared = a.intersection(b)
                return a.contains(b) || b.contains(a) || shared.width > 0 && shared.height > max(a.height, b.height) * 0.6
            }
            var result: [FoundText] = []
            for var found in texts {
                while let index = result.firstIndex(where: { areOne($0.box, found.box) }) {
                    let other = result.remove(at: index)
                    found.box = found.box.union(other.box)
                    if other.text.count >= found.text.count { found.text = other.text }
                    if other.kind.severity >= found.kind.severity { found.kind = other.kind }
                }
                result.append(found)
            }
            return result
        }

        private static func merged(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
            var result: [ClosedRange<Double>] = []
            for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = result.last, range.lowerBound <= last.upperBound + 0.5 {
                    result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
                } else {
                    result.append(range)
                }
            }
            return result
        }

        /// One entry for every text, wherever and however often it was in sight.
        private static func findings(_ done: [Past]) -> [PrivateFinding] {
            var groups: [(texts: Set<String>, kind: Kind, picture: CGImage?, readAt: Set<Double>, sightings: [Double: [Sighting]])] = []
            for past in done.sorted(by: { $0.sighting.span.lowerBound < $1.sighting.span.lowerBound }) {
                var group = (texts: past.texts, kind: past.kind, picture: past.picture, readAt: Set([past.readAt]), sightings: [past.take: [past.sighting]])
                while let index = groups.firstIndex(where: { !$0.texts.isDisjoint(with: group.texts) }) {
                    let other = groups.remove(at: index)
                    group = (group.texts.union(other.texts), other.kind.severity >= group.kind.severity ? other.kind : group.kind,
                             other.picture ?? group.picture, group.readAt.union(other.readAt), other.sightings.merging(group.sightings, uniquingKeysWith: +))
                }
                groups.append(group)
            }
            return groups.compactMap { group in
                // Nothing goes from one take into the next.
                let covers = group.sightings.values.flatMap { Sighting.bridged(Sighting.merged($0)) }.compactMap(\.cover).sorted { $0.span.lowerBound < $1.span.lowerBound }
                return covers.isEmpty ? nil : PrivateFinding(kind: group.kind, covers: covers, readAt: group.readAt.sorted(), picture: group.picture)
            }.sorted { ($0.covers[0].span.lowerBound) < ($1.covers[0].span.lowerBound) }
        }
    }

    /// Waits for each answer of the text recognition, but not for one that
    /// nobody needs any more.
    final class PatientReader {
        private let readText: Reader, cancellation: MediaExportCancellation
        /// Told when an answer takes long, and when it is there.
        var onWaiting: (Bool) -> Void = { _ in }
        /// Once it has failed, each further answer could take minutes.
        private(set) var isFailing = false
        private var failures = 0
        var hasGivenUp: Bool { failures >= 3 }

        init(_ readText: @escaping Reader, cancellation: MediaExportCancellation) {
            self.readText = readText
            self.cancellation = cancellation
        }

        /// - Returns: nil when it couldn't be read.
        func read(_ picture: Picture, isSecondLook: Bool) throws -> OCRReading? {
            guard !hasGivenUp else { return nil }
            try cancellation.check()
            let answer = Answer()
            readText(picture, .init(emptyIsPlausible: isSecondLook, waitsForAccurateModel: !isFailing)) { answer.give($0) }
            let start = ProcessInfo.processInfo.systemUptime
            var isLong = false
            defer { if isLong { onWaiting(false) } }
            while !answer.isThere(within: 0.05) {
                try cancellation.check()
                guard !isLong, ProcessInfo.processInfo.systemUptime - start > 6 else { continue }
                isLong = true
                onWaiting(true)
            }
            guard case .success(let reading) = answer.result else {
                failures += 1
                isFailing = true
                return nil
            }
            failures = 0
            if !reading.isAccurate { isFailing = true }
            return reading
        }
    }

    final class Answer: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0), lock = NSLock()
        private var value: Result<OCRReading, Error>?

        var result: Result<OCRReading, Error>? { lock.withLock { value } }

        func give(_ result: Result<OCRReading, Error>) {
            lock.withLock { if value == nil { value = result } }
            semaphore.signal()
        }

        func isThere(within seconds: Double) -> Bool { semaphore.wait(timeout: .now() + seconds) == .success }
    }
}
