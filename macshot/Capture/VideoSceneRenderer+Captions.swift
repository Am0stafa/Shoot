import CoreImage

// MARK: - Captions

nonisolated extension VideoSceneRenderer {
    /// Draws the caption that is on screen at `time` of the video, which shows
    /// the recording at `source` then.
    /// - Parameter clock: The edit; nil when the recording plays as it is.
    static func drawCaption(at time: Double, source: Double, clock: CaptionClock?, on image: CIImage,
                            scene: VideoSceneSnapshot) -> CIImage {
        guard scene.captionStyle.show, !scene.captions.isEmpty,
              let (caption, opacity, moment) = (clock ?? .recording).active(at: clock == nil ? source : time, source: source,
                                                                            in: scene.captions) else { return image }
        let style = scene.captionStyle, canvas = scene.layout.canvasSize
        // Captions of older projects stay as they are, even where they are cut off.
        if style.isPlain, caption.startHeld == nil || CaptionArtwork.fits(caption, style: style, canvas: canvas) {
            return drawCaption(caption.text, opacity: opacity, on: image, scene: scene)
        }
        guard let picture = CaptionArtwork.picture(of: caption, at: moment, style: style, canvas: canvas) else { return image }
        let origin = CaptionArtwork.origin(for: picture.frame.size, style: style, canvas: canvas)
        let placed = picture.image.transformed(by: CGAffineTransform(translationX: origin.x - picture.frame.minX, y: origin.y - picture.frame.minY))
        return withOpacity(placed, opacity).composited(over: image)
    }
}
