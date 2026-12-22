import CoreGraphics

extension VideoSceneLayout {
    /// The same scene on a canvas of another shape: as large as it fits,
    /// centered, never stretched. The project's background covers the rest, unless
    /// the recording runs off the scene's edge: it goes on there.
    nonisolated func fitted(into size: CGSize) -> VideoSceneLayout {
        guard canvasSize.width > 0, canvasSize.height > 0, size.width > 0, size.height > 0 else { return self }
        let factor = min(size.width / canvasSize.width, size.height / canvasSize.height)
        let scaled = scaled(by: factor)
        let left = size.width - scaled.canvasSize.width, top = size.height - scaled.canvasSize.height
        // The same shape up to rounding: a line of background a pixel wide
        // along one side would only look like a mistake.
        guard left > 2 || top > 2 else {
            let x = size.width / canvasSize.width, y = size.height / canvasSize.height
            return VideoSceneLayout(contentSize: contentSize, crop: crop, canvasSize: size,
                                    videoRect: CGRect(x: videoRect.minX * x, y: videoRect.minY * y,
                                                      width: videoRect.width * x, height: videoRect.height * y),
                                    cornerRadius: scaled.cornerRadius, drawsBackground: drawsBackground, fillsEdges: fillsEdges, sides: sides,
                                    fill: fill)
        }
        return VideoSceneLayout(contentSize: contentSize, crop: crop, canvasSize: size,
                                videoRect: scaled.videoRect.offsetBy(dx: left / 2, dy: top / 2),
                                cornerRadius: scaled.cornerRadius, drawsBackground: true, fillsEdges: fillsEdges, sides: sides,
                                fill: fill)
    }
}
