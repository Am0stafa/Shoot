import CoreImage

// MARK: - Captions

extension VideoSceneRenderer {
    /// Draws the caption that is on screen at `time` of the video, which shows
    /// the recording at `source` then.
    /// - Parameter clock: The edit; nil when the recording plays as it is.
    static func drawCaption(at time: Double, source: Double, clock: CaptionClock?, on image: CIImage,
                            scene: VideoSceneSnapshot) -> CIImage {
        guard scene.captionStyle.show, !scene.captions.isEmpty,
              let (caption, opacity, _) = (clock ?? .recording).active(at: clock == nil ? source : time, source: source,
                                                                       in: scene.captions) else { return image }
        return drawCaption(caption.text, opacity: opacity, on: image, scene: scene)
    }
}
