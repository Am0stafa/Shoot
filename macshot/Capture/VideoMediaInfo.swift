import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Pictures placed in a video. Phone photos store the sensor's pixels plus an
/// orientation flag: size and pixels must both be read upright, or a portrait
/// photo lands sideways in a landscape box.
nonisolated enum VideoStillImage {
    static let fileExtensions: Set<String> = ["png", "heic", "heif", "jpg", "jpeg", "tiff", "tif", "webp", "gif", "bmp"]

    /// Pixel size as the picture is seen.
    static func uprightSize(_ properties: [CFString: Any]) -> CGSize? {
        guard let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        // Orientations 5…8 turn the picture by 90°.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// Decodes the picture upright, no larger than a video frame can use (a
    /// 48 MP photo would hold 190 MB for the whole edit).
    static func load(_ url: URL, maxPixel: Int = Int(VideoSceneGeometry.maxDimension)) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(16, maxPixel),
        ] as CFDictionary)
    }
}

/// What a file is, read before it is placed in an edit.
nonisolated struct VideoMediaInfo: Equatable, Sendable {
    enum Kind: Sendable { case video, image, audio }

    var kind: Kind
    /// Seconds of footage or sound; 0 for a picture.
    var duration: Double = 0
    /// Upright pixel size; zero for a sound.
    var size: CGSize = .zero
    var hasAlpha = false
    var hasAudio = false
    /// Average bits per second of an H.264 movie's picture; 0 for the rest.
    var videoBitrate: Double = 0

    /// Throws for a file that is neither a picture, a movie nor a sound.
    static func read(_ url: URL) async throws -> VideoMediaInfo {
        if VideoStillImage.fileExtensions.contains(url.pathExtension.lowercased())
            || UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let size = VideoStillImage.uprightSize(properties) else { throw CocoaError(.fileReadCorruptFile) }
            return VideoMediaInfo(kind: .image, size: size, hasAlpha: VideoOverlayEditing.hasAlpha(imageProperties: properties))
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            guard hasAudio else { throw CocoaError(.fileReadCorruptFile) }
            return VideoMediaInfo(kind: .audio, duration: duration, hasAudio: true)
        }
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        guard let geometry = VideoRenderGeometry.layout(sourceSize: naturalSize, preferredTransform: transform) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let formats = (try? await track.load(.formatDescriptions)) ?? []
        let isH264 = !formats.isEmpty && formats.allSatisfy { $0.mediaSubType == .h264 }
        let rate = isH264 ? Double((try? await track.load(.estimatedDataRate)) ?? 0) : 0
        return VideoMediaInfo(kind: .video, duration: duration, size: geometry.uprightSize,
                              hasAlpha: VideoOverlayEditing.hasAlpha(formatDescriptions: formats), hasAudio: hasAudio,
                              videoBitrate: rate.isFinite ? max(0, rate) : 0)
    }
}
