import CoreGraphics

/// Where texts and added pictures are, seen as places in the picture.
///
/// They are stored on the recording, but where it fills the canvas they don't
/// move with it: they lie on the picture, which is then a window of the
/// recording. Every edit that changes that window (filling turned on or off, the
/// canvas's shape, the crop, a look) goes through `keep(in:contentSize:)`, so a
/// title that was at the bottom of the picture stays there, inside of it and
/// readable, and is where it was after going back.
struct VideoPicturePlaces: Equatable {
    /// The part of the recording that the picture shows, normalized.
    private let shown: CGRect
    private let fills: Bool

    init(of project: VideoProject, contentSize: CGSize) {
        let window = VideoFillWindow(contentSize: contentSize, crop: project.crop, frame: project.look.frame)
        fills = window != nil
        shown = window?.resting ?? VideoProjectLimits.normalizedRect(project.crop)
    }

    /// Puts everything where it was in the picture that this describes.
    func keep(in project: VideoProject, contentSize: CGSize) {
        guard !project.texts.isEmpty || !project.overlays.isEmpty else { return }
        let now = VideoPicturePlaces(of: project, contentSize: contentSize)
        // On a background, both the recording and what is on it go where the
        // crop takes them.
        guard now != self, now.fills || fills else { return }
        for text in project.texts { text.rect = VideoTextSegment.clampedRect(now.text(text.rect, from: self)) }
        for overlay in project.overlays {
            overlay.rect = now.media(overlay.rect, from: self)
            let x = now.shown.width / shown.width, y = now.shown.height / shown.height
            for index in overlay.keyframes.indices {
                overlay.keyframes[index].value.offset.x *= x
                overlay.keyframes[index].value.offset.y *= y
            }
        }
    }

    /// The same place and share of the picture. What lay outside of it, on the
    /// background, comes inside.
    private func text(_ rect: CGRect, from old: VideoPicturePlaces) -> CGRect {
        let x = Self.share(of: rect.minX, rect.width, in: old.shown.minX, old.shown.width, keepsInside: fills)
        let y = Self.share(of: rect.minY, rect.height, in: old.shown.minY, old.shown.height, keepsInside: fills)
        return CGRect(x: shown.minX + x.start * shown.width, y: shown.minY + y.start * shown.height,
                      width: x.length * shown.width, height: y.length * shown.height)
    }

    private static func share(of start: CGFloat, _ length: CGFloat, in origin: CGFloat, _ size: CGFloat, keepsInside: Bool)
        -> (start: CGFloat, length: CGFloat) {
        let share = (start: (start - origin) / size, length: length / size)
        guard keepsInside else { return share }
        let inside = min(1, share.length)
        return (min(max(0, share.start), 1 - inside), inside)
    }

    /// A picture keeps its shape: it takes as much of the picture as before in
    /// the direction it fills more, and what is left is shared out around it as
    /// before.
    private func media(_ rect: CGRect, from old: VideoPicturePlaces) -> CGRect {
        guard rect.width > 0, rect.height > 0 else { return rect }
        let taken = max(rect.width / old.shown.width, rect.height / old.shown.height)
        let scale = min(taken, fills ? 1 : .infinity) / max(rect.width / shown.width, rect.height / shown.height)
        let size = CGSize(width: rect.width * scale, height: rect.height * scale)
        func start(_ start: CGFloat, _ length: CGFloat, _ origin: CGFloat, _ room: CGFloat,
                   to newLength: CGFloat, _ newOrigin: CGFloat, _ newRoom: CGFloat) -> CGFloat {
            let free = room - length
            let share = abs(free) > 0.000_1 ? min(max((start - origin) / free, 0), 1) : 0.5
            return newOrigin + (newRoom - newLength) * share
        }
        return VideoOverlaySegment.clampedRect(CGRect(
            x: start(rect.minX, rect.width, old.shown.minX, old.shown.width, to: size.width, shown.minX, shown.width),
            y: start(rect.minY, rect.height, old.shown.minY, old.shown.height, to: size.height, shown.minY, shown.height),
            width: size.width, height: size.height))
    }
}

extension VideoEditorDocument {
    /// How large an added picture is, as the panel says it: its height on the
    /// recording. In a picture that the recording fills, how much it takes of it, in
    /// the direction it takes more of.
    func size(ofMedia rect: CGRect) -> CGFloat {
        guard let shown = fillWindow?.resting else { return rect.height }
        return max(rect.width / shown.width, rect.height / shown.height)
    }

    /// An added picture that somebody scales by hand, about its middle: as small as
    /// can still be taken hold of in what the picture shows. A smaller one stays.
    func scaled(_ rect: CGRect, by factor: CGFloat) -> CGRect {
        let shown = fillWindow?.resting.size ?? CGSize(width: 1, height: 1)
        let smallest = VideoOverlaySegment.minSide / max(rect.width / shown.width, rect.height / shown.height, 0.000_1)
        return VideoOverlaySegment.clampedRect(VideoOverlayEditing.scaledRect(rect, by: max(factor, min(1, smallest))))
    }

    /// Where an added picture is until somebody moves it, normalized.
    func usualRect(ofMedia size: CGSize) -> CGRect {
        func usual(_ content: CGSize) -> CGRect { VideoOverlaySegment.defaultRect(mediaSize: size, contentSize: content) }
        let filled = fillWindow?.layout(scale: 1, maxDimension: VideoSceneGeometry.maxDimension)
        return VideoOverlaySegment.clampedRect(filled?.startingRect(usual) ?? usual(contentSize))
    }
}
