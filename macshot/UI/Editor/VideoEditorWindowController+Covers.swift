import AppKit

/// Boxes that hide something, and letting them follow it.
extension VideoEditorWindowController {

    func makeCoverFollower() -> VideoCoverFollower {
        let follower = VideoCoverFollower(document: editorDocument)
        follower.onChange = { [weak self] in self?.showCoverPanel() }
        follower.onFinish = { [weak self] _, outcome in self?.showFollowed(outcome) }
        return follower
    }

    /// Rebuilds the panel of a cover. Another one is left alone: the user may
    /// be typing there.
    private func showCoverPanel() {
        if case .censor? = editorDocument.selection { inspector.rebuildInPlace() }
    }

    /// A moment of the recording as the transport bar shows it.
    func coverTime(_ time: Double) -> String { VideoTransportBar.format(playback.outputTime(forSource: time)) }

    /// Follows from the frame that shows, or from the item's first one when
    /// the playhead is somewhere else.
    func followCover(_ id: UUID, reach: VideoCoverFollower.Reach) {
        guard let coverFollower, coverFollower.coverID == nil,
              let cover = editorDocument.project.censors.first(where: { $0.id == id }) else { return }
        playback.pause()
        let time = playback.startOfFollowing(cover, takeStarts: editorDocument.takeStarts)
        showStatus(L("Following…"), persist: true)
        coverFollower.follow(id, from: time, reach: reach)
    }

    private func showFollowed(_ outcome: VideoCoverFollower.Outcome) {
        switch outcome {
        case .followed(let found):
            showStatus(Self.message(found, of: editorDocument.duration, isOneOfSeveralTakes: !editorDocument.takeStarts.isEmpty, time: coverTime),
                       isError: !found.unsure.isEmpty)
        case .changedMeanwhile:
            showStatus(L("The box was changed meanwhile. Follow again."), isError: true)
        case .cancelled:
            showStatus("")
        case .failed(let reason):
            showStatus(reason, isError: true)
        }
    }

    /// How far a box follows, and where the user has to look.
    /// - Parameter time: Gives a moment of the recording as the transport bar shows it.
    static func message(_ found: VideoCoverFollower.Followed, of duration: Double, isOneOfSeveralTakes: Bool, time: (Double) -> String) -> String {
        let (start, end) = (found.span.lowerBound, found.span.upperBound)
        if found.unsure.count > 1 { return String(format: L("Couldn't follow it in %d places. Check the box there."), found.unsure.count) }
        if let unsure = found.unsure.first {
            guard unsure.upperBound < end - 0.05 else { return String(format: L("Couldn't follow it from %@ on. Check the box there."), time(unsure.lowerBound)) }
            return String(format: L("Couldn't follow it from %1$@ to %2$@. Check the box there."), time(unsure.lowerBound), time(unsure.upperBound))
        }
        var text = L("The box follows from %1$@ to %2$@.")
        if found.reach == .whileVisible, start > 0.05 || end < duration - 0.05 {
            text = isOneOfSeveralTakes ? L("The box follows from %1$@ to %2$@. Only this take was searched.")
                : L("The box follows from %1$@ to %2$@. It wasn't found before or after that.")
        }
        return String(format: text, time(start), time(end))
    }

    /// Goes to the next stretch of the item in which nobody knows whether the
    /// box is right, from the playhead on.
    func showUnsurePlace(ofCover id: UUID) {
        guard let unsure = editorDocument.project.censors.first(where: { $0.id == id })?.unsure,
              let next = unsure.first(where: { $0.lowerBound > playback.currentSourceTime + 0.01 }) ?? unsure.first else { return }
        playback.pause()
        // Its first frame, not the one before.
        seekAndReveal(min(next.lowerBound + 0.002, next.upperBound))
    }

    func confirmCover(_ id: UUID) {
        editorDocument.edit([.segments, .render]) { project in
            guard let cover = project.censors.first(where: { $0.id == id }) else { return }
            cover.path?.confirm(cover.startTime...max(cover.startTime, cover.endTime))
        }
        showCoverPanel()
    }

    /// The box stays where it is in the frame that shows.
    func stopFollowing(_ id: UUID) {
        let time = playback.shownSourceTime ?? playback.currentSourceTime
        editorDocument.edit([.segments, .render]) { project in
            guard let cover = project.censors.first(where: { $0.id == id }) else { return }
            let spot = cover.spot(at: cover.nearest(to: time))
            cover.path = nil
            cover.rect = VideoCensorSegment.clampedRect(spot)
        }
        showCoverPanel()
    }

    func addCoverMenuItems(id: UUID, to menu: NSMenu, add: (String, String?, @escaping () -> Void) -> Void) {
        guard let cover = editorDocument.project.censors.first(where: { $0.id == id }), coverFollower?.coverID == nil else { return }
        menu.addItem(.separator())
        if cover.path == nil {
            add(L("Follow"), "scope") { [weak self] in self?.followCover(id, reach: .item) }
            add(L("Follow While Visible"), "eye") { [weak self] in self?.followCover(id, reach: .whileVisible) }
        } else {
            add(L("Follow Again from Here"), "scope") { [weak self] in self?.followCover(id, reach: .item) }
            add(L("Stop Following"), "pin") { [weak self] in self?.stopFollowing(id) }
        }
    }
}
