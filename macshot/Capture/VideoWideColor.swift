import AVFoundation

extension AVMutableVideoComposition {
    /// Draws a movie with wide colors (Display P3) in its own colors.
    ///
    /// Left to itself, AVFoundation turns every frame into Rec. 709 before
    /// the scene is drawn, and grays come out lighter: 139 became 149, in the
    /// preview and in every export. The writer's conversion at the end of an
    /// export keeps them.
    func keepWideColors(of track: AVAssetTrack) {
        guard let format = (track.formatDescriptions as? [CMFormatDescription])?.first else { return }
        func tag(_ key: CFString) -> String? {
            CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
        }
        guard tag(kCMFormatDescriptionExtension_ColorPrimaries) == AVVideoColorPrimaries_P3_D65,
              tag(kCMFormatDescriptionExtension_TransferFunction) == AVVideoTransferFunction_ITU_R_709_2,
              tag(kCMFormatDescriptionExtension_YCbCrMatrix) == AVVideoYCbCrMatrix_ITU_R_709_2 else { return }
        colorPrimaries = AVVideoColorPrimaries_P3_D65
        colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    }
}
