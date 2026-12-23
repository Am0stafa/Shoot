import AppKit

/// Settings of a blurred, pixelated or solid box that follows what it hides.
extension VideoInspectorView {

    func buildFollowingRows(id: UUID) {
        guard let controller, let cover = document.project.censors.first(where: { $0.id == id }) else { return }
        add(InspectorSectionHeader(L("Follow")))
        let follower = controller.coverFollower
        if let follower, follower.coverID == id {
            let row = VideoJobProgressView(L("Following…"), progress: follower.progress) { [weak follower] in follower?.cancel() }
            follower.onProgress = { [weak row] value in row?.show(progress: value) }
            add(InspectorCard([row]))
            return
        }

        func follow(_ title: String, _ symbol: String, _ reach: VideoCoverFollower.Reach, primary: Bool = false) -> VideoPillButton {
            let button = actionButton(title, symbol: symbol, primary: primary) { [weak controller] in controller?.followCover(id, reach: reach) }
            // One cover at a time.
            button.isEnabled = follower?.coverID == nil
            return button
        }
        guard let path = cover.path else {
            add(note(L("Put the box over what you want to hide. It then goes along when the page scrolls or the window moves."), symbol: "scope"))
            let whileVisible = follow(L("Follow While Visible"), "eye", .whileVisible)
            whileVisible.toolTip = L("Also sets when the box appears and disappears.")
            add(follow(L("Follow"), "scope", .item, primary: true), whileVisible)
            return
        }
        if let first = cover.unsure.first {
            add(note(String(format: L("Check the box from %1$@ to %2$@. What it hides couldn't be followed there, so the box stays where it was."),
                            controller.coverTime(first.lowerBound), controller.coverTime(first.upperBound)), symbol: "exclamationmark.triangle"))
            add(actionButton(L("Show Me"), symbol: "arrow.right.to.line") { [weak controller] in controller?.showUnsurePlace(ofCover: id) },
                actionButton(L("The Box Is Right"), symbol: "checkmark") { [weak controller] in controller?.confirmCover(id) })
        } else if path.keys.count > 1 {
            add(note(L("The box goes along with what it hides. Where it is wrong, pause there and drag it to the right place."), symbol: "scope"))
        }
        add(follow(L("Follow Again from Here"), "scope", .item),
            actionButton(L("Stop Following"), symbol: "pin") { [weak controller] in controller?.stopFollowing(id) })
    }
}
