import Foundation

/// Decides where a project's inserts play. Everything that walks the edited
/// timeline (preview, exports, duration, captions, size estimate) reads the
/// pieces this returns, so they all agree about where things land.
enum VideoInsertPlan {
    /// Moments closer together than this are the same one. A playhead time
    /// goes through the composition's clock and comes back a rounding error
    /// off, and a kept sliver shorter than this would flash between two
    /// inserts. Far below one frame at 120 fps.
    nonisolated static let sameMoment = 0.001
    /// How far before the end of a kept range the last frame it shows is
    /// looked up. The frame that starts at the end itself was cut or trimmed
    /// away and must never be seen.
    nonisolated static let justBefore = 0.0001
    /// Absorbs the composition clock's rounding when comparing trim edges.
    private nonisolated static let edge = 0.000001

    /// Whether `insert` belongs to an edit trimmed to `trimStart…trimEnd`:
    /// anything outside isn't played, like the footage around it.
    nonisolated static func plays(atTime time: Double, trimStart: Double, trimEnd: Double) -> Bool {
        time.isFinite && time >= trimStart - sameMoment && time <= trimEnd + sameMoment
    }

    /// Inserts sitting exactly on a trim edge. They travel with it, so an
    /// intro stays one when the start of the recording is trimmed away.
    static func inserts(at moment: Double, in project: VideoProject) -> [UUID] {
        project.inserts.filter { abs($0.atTime - moment) <= sameMoment }.map(\.id)
    }

    /// Takes inserts along to where a trim edge went.
    static func move(_ ids: [UUID], to moment: Double, in project: VideoProject) {
        for insert in project.inserts where ids.contains(insert.id) { insert.atTime = moment }
    }

    /// Makes an insert play first or last of all.
    static func move(_ id: UUID, toStart: Bool, in project: VideoProject) {
        guard let index = project.inserts.firstIndex(where: { $0.id == id }) else { return }
        let insert = project.inserts.remove(at: index)
        insert.atTime = toStart ? project.trimStart : project.trimEnd
        // Those at one moment play in their order in the list.
        project.inserts.insert(insert, at: toStart ? 0 : project.inserts.count)
    }

    /// The insert that plays right before or after another one at the same
    /// moment, by its place in the list.
    static func neighbour(of id: UUID, earlier: Bool, in project: VideoProject) -> Int? {
        guard let index = project.inserts.firstIndex(where: { $0.id == id }) else { return nil }
        let moment = project.inserts[index].atTime
        func isThere(_ insert: VideoInsertSegment) -> Bool { abs(insert.atTime - moment) <= sameMoment }
        return earlier ? project.inserts[..<index].lastIndex(where: isThere) : project.inserts[(index + 1)...].firstIndex(where: isThere)
    }

    /// Seconds into an insert until it has dissolved in: the picture to show
    /// when someone goes to it.
    static func firstWholePicture(of insert: VideoInsertSegment) -> Double { min(insert.transition, insert.duration / 2) }

    /// Seconds into an insert when it starts to dissolve out: the picture to
    /// show while its end is moved. An outro and an insert that another one
    /// follows stay to their end.
    static func lastWholePicture(of insert: VideoInsertSegment, in project: VideoProject) -> Double {
        let stays = insert.atTime >= project.trimEnd - sameMoment || neighbour(of: insert.id, earlier: false, in: project) != nil
        return stays ? insert.duration : insert.duration - firstWholePicture(of: insert)
    }

    /// `pieces` with the inserts placed between them.
    /// - Parameter pieces: The recording's own timeline, over the trim (an
    ///   export) or the whole source (the preview, which can also show the
    ///   footage around the trim).
    static func adding(_ inserts: [VideoInsertSegment], to pieces: [VideoSpeeds.Piece],
                       trimStart: Double, trimEnd: Double) -> [VideoSpeeds.Piece] {
        let groups = moments(inserts, trimStart: trimStart, trimEnd: trimEnd)
        guard !groups.isEmpty else { return pieces }
        var result = pieces
        for group in groups {
            let index: Int
            switch group.place {
            case .start:
                split(&result, at: trimStart, within: edge)
                // Before a freeze of the first frame.
                index = result.firstIndex { !isInsert($0) && $0.srcStart >= trimStart - edge } ?? result.count
            case .end:
                split(&result, at: trimEnd, within: edge)
                index = result.firstIndex { !isInsert($0) && $0.srcStart >= trimEnd - edge } ?? result.count
            case .between:
                split(&result, at: group.time, within: sameMoment)
                // After a freeze of the same moment, before one of a later
                // moment (the far side of a cut).
                index = result.firstIndex {
                    guard !isInsert($0) else { return false }
                    return $0.kind == .freeze ? $0.srcStart > group.time + sameMoment
                                              : $0.srcStart >= group.time - sameMoment
                } ?? result.count
            }
            result.insert(contentsOf: group.inserts.map {
                VideoSpeeds.Piece(kind: .insert, srcStart: group.time, srcEnd: group.time,
                                  compositionDuration: $0.duration, insertID: $0.id)
            }, at: index)
        }
        return holdingFrames(result, trimStart: trimStart, trimEnd: trimEnd)
    }

    // MARK: Moments

    private enum Place { case start, between, end }
    private struct Moment {
        var place: Place
        var time: Double
        var inserts: [VideoInsertSegment]
    }

    /// Inserts by the moment they play at, in playing order: intros, then by
    /// time, then outros. Those at the same moment keep the order they were
    /// added in, even when their times differ by a rounding error.
    private static func moments(_ inserts: [VideoInsertSegment], trimStart: Double, trimEnd: Double) -> [Moment] {
        var start = Moment(place: .start, time: trimStart, inserts: [])
        var end = Moment(place: .end, time: trimEnd, inserts: [])
        var others: [(offset: Int, insert: VideoInsertSegment)] = []
        for (offset, insert) in inserts.enumerated()
            where insert.isComplete && insert.duration.isFinite && insert.duration > 0
                && plays(atTime: insert.atTime, trimStart: trimStart, trimEnd: trimEnd) {
            if insert.atTime <= trimStart + sameMoment { start.inserts.append(insert) }
            else if insert.atTime >= trimEnd - sameMoment { end.inserts.append(insert) }
            else { others.append((offset, insert)) }
        }
        others.sort { $0.insert.atTime == $1.insert.atTime ? $0.offset < $1.offset : $0.insert.atTime < $1.insert.atTime }
        var between: [(time: Double, inserts: [(offset: Int, insert: VideoInsertSegment)])] = []
        for entry in others {
            if let last = between.last, entry.insert.atTime - last.time <= sameMoment {
                between[between.count - 1].inserts.append(entry)
            } else {
                between.append((entry.insert.atTime, [entry]))
            }
        }
        let middle = between.map { group in
            Moment(place: .between, time: group.time,
                   inserts: group.inserts.sorted { $0.offset < $1.offset }.map(\.insert))
        }
        return ([start] + middle + [end]).filter { !$0.inserts.isEmpty }
    }

    private static func isInsert(_ piece: VideoSpeeds.Piece) -> Bool { piece.kind == .insert }

    /// Splits the piece playing at `time`, unless `time` is within
    /// `tolerance` of an edge it already has.
    private static func split(_ pieces: inout [VideoSpeeds.Piece], at time: Double, within tolerance: Double) {
        guard let index = pieces.firstIndex(where: {
            !$0.holdsSource && $0.srcStart + tolerance < time && time < $0.srcEnd - tolerance
        }) else { return }
        let piece = pieces[index]
        func part(_ start: Double, _ end: Double) -> VideoSpeeds.Piece {
            VideoSpeeds.Piece(kind: piece.kind, srcStart: start, srcEnd: end,
                              compositionDuration: piece.kind == .normal ? end - start : (end - start) / piece.factor)
        }
        pieces.replaceSubrange(index...index, with: [part(piece.srcStart, time), part(time, piece.srcEnd)])
    }

    // MARK: Held frames

    /// Gives every insert the frame the recording waits on meanwhile: what
    /// a dissolve shows underneath, and what is left when a file is missing.
    /// Between two moments that follow each other that is the frame about to
    /// play. Where footage was cut out, the insert starts on the last frame
    /// before the cut and ends on the first one after it, so neither dissolve
    /// jumps and nothing that was cut shows through. An intro waits on the
    /// first frame of the edit, an outro on its last.
    private static func holdingFrames(_ pieces: [VideoSpeeds.Piece], trimStart: Double, trimEnd: Double) -> [VideoSpeeds.Piece] {
        var result: [VideoSpeeds.Piece] = []
        var index = 0
        while index < pieces.count {
            guard isInsert(pieces[index]) else { result.append(pieces[index]); index += 1; continue }
            var end = index
            while end < pieces.count, isInsert(pieces[end]) { end += 1 }
            let before = index > 0 && isInside(pieces[index - 1], trimStart, trimEnd) ? pieces[index - 1] : nil
            let after = end < pieces.count && isInside(pieces[end], trimStart, trimEnd) ? pieces[end] : nil
            let last = before.map { $0.holdsSource ? $0.srcStart : max($0.srcStart, $0.srcEnd - justBefore) }
            let next = after?.srcStart
            let continuous = before.flatMap { b in after.map { abs($0.srcStart - b.srcEnd) <= edge } } ?? false
            for position in index..<end {
                var piece = pieces[position]
                guard let last, let next, !continuous else {
                    piece.heldTime = next ?? last
                    result.append(piece)
                    continue
                }
                piece.heldTime = last
                guard position == end - 1 else { result.append(piece); continue }
                // Only the insert the recording resumes from switches over.
                let half = piece.compositionDuration / 2
                for held in [last, next] {
                    result.append(VideoSpeeds.Piece(kind: .insert, srcStart: piece.srcStart, srcEnd: piece.srcEnd,
                                                    compositionDuration: half, insertID: piece.insertID, heldTime: held))
                }
            }
            index = end
        }
        return result
    }

    /// Whether a piece of the recording is part of the trimmed edit; the
    /// preview also builds the footage around it.
    private static func isInside(_ piece: VideoSpeeds.Piece, _ trimStart: Double, _ trimEnd: Double) -> Bool {
        piece.holdsSource ? piece.srcStart >= trimStart - edge && piece.srcStart < trimEnd - edge
            : piece.srcEnd > trimStart + edge && piece.srcStart < trimEnd - edge
    }
}
