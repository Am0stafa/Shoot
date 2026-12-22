import CoreGraphics
import Foundation

/// A session's settings are fixed before asynchronous permission/device work.
/// UI preferences changed while that work is suspended affect the next take.
struct RecordingConfiguration {
    let displayID: CGDirectDisplayID
    /// `capturedRect` as ScreenCaptureKit crops it: display-local, top-left
    /// origin, in points.
    let sourceRect: CGRect
    /// The recorded area in global AppKit coordinates, snapped to whole
    /// pixels with even pixel sides: exactly what lands in the video.
    let capturedRect: CGRect
    let pixelWidth: Int
    let pixelHeight: Int
    let frameRate: Int
    let microphone: Bool
    let systemAudio: Bool
    let microphoneDeviceID: String?
    /// Overlays the editor redraws from recorded data.
    let excludedWindows: [CGWindowID]
    /// Overlays that are part of the picture.
    var keptWindows: [CGWindowID] = []
    /// What the user prefers. The writer can still decide for H.264.
    var videoCodec = VideoCodec.h264
    /// What the user keeps out of recordings.
    var cleanRecording = CleanRecordingOptions()
    let filename: String
    /// Recorded area in global Core Graphics coordinates, for pointer data.
    var pointerRegion: CGRect?
    /// Keep the system pointer out of the pixels; the editor draws it from
    /// recorded pointer data instead.
    var hidesCursor = false
    /// Click and keystroke overlays are excluded from the pixels and
    /// rendered by the editor.
    var overlaysInTelemetry = false
    /// Webcam window excluded because the camera records to its own file.
    var cameraWindowID: CGWindowID?
    /// Keystroke mode the take records with, stated in its pointer data so
    /// the editor knows whether typing could be in it.
    var keystrokeMode: CursorTelemetry.KeystrokeMode = .shortcutsOnly

    init(displayID: CGDirectDisplayID, rect: CGRect, displayBounds: CGRect,
         backingScale: CGFloat, frameRate: Int, microphone: Bool, systemAudio: Bool,
         microphoneDeviceID: String?, excludedWindows: [CGWindowID], filename: String) throws {
        guard (1...120).contains(frameRate),
              let area = Self.snappedArea(for: rect, displayBounds: displayBounds, backingScale: backingScale) else {
            throw ConfigurationError.invalidRegionOrFrameRate
        }
        self.displayID = displayID
        // Crop exactly the snapped area. When sourceRect kept an odd or
        // fractional selection while the output was rounded to even sides,
        // ScreenCaptureKit resampled every frame and blurred all text.
        capturedRect = area.rect
        (pixelWidth, pixelHeight) = (area.pixelWidth, area.pixelHeight)
        sourceRect = RecordingEngine.cropRect(for: area.rect, displayBounds: displayBounds)
        self.frameRate = frameRate
        self.microphone = microphone
        self.systemAudio = systemAudio
        self.microphoneDeviceID = MicrophoneDeviceSelection.persistentDeviceID(microphoneDeviceID)
        self.excludedWindows = excludedWindows
        self.filename = filename
    }

    /// Header of the take's pointer data, recorded for `region` (global Core
    /// Graphics coordinates, the captured area).
    func telemetryHeader(pointerRegion region: CGRect, createdAt: Date = Date()) -> CursorTelemetry.Header {
        CursorTelemetry.Header(sourcePointSize: region.size,
                               pixelSize: CGSize(width: pixelWidth, height: pixelHeight), frameRate: frameRate,
                               createdAt: createdAt, cursorHiddenInVideo: hidesCursor,
                               overlaysInTelemetry: overlaysInTelemetry, keystrokeMode: keystrokeMode)
    }

    /// The area a take of `rect` records, in global AppKit coordinates:
    /// whole pixels with even pixel sides, keeping the top-left corner, on
    /// the display. The border, keystroke and camera overlays of a take use
    /// it too, so they line up with the video exactly. Nil when `rect` can't
    /// be recorded on that display. `backingScale` is the video's pixels per
    /// point, which can be fewer than the display has
    /// (`RecordingVideoFormat.pixelsPerPoint`).
    static func capturedRect(for rect: CGRect, displayBounds: CGRect, backingScale: CGFloat) -> CGRect? {
        snappedArea(for: rect, displayBounds: displayBounds, backingScale: backingScale)?.rect
    }

    /// Snaps `rect` to the video's pixel grid with even pixel sides (the
    /// encoders need even sides). An odd side loses its last pixel; rounding
    /// to the nearest pixel can also add one, so the result is clamped back
    /// onto the display. Snapping a snapped area returns it unchanged.
    private static func snappedArea(for rect: CGRect, displayBounds: CGRect,
                                    backingScale: CGFloat) -> (rect: CGRect, pixelWidth: Int, pixelHeight: Int)? {
        let scalars = [rect.origin.x, rect.origin.y, rect.width, rect.height,
                       displayBounds.origin.x, displayBounds.origin.y, displayBounds.width,
                       displayBounds.height, backingScale]
        guard scalars.allSatisfy({ $0.isFinite }), backingScale > 0,
              rect.width > 0, rect.height > 0, displayBounds.width > 0, displayBounds.height > 0,
              displayBounds.contains(rect) else { return nil }
        let width = rect.width * backingScale
        let height = rect.height * backingScale
        guard width.isFinite, height.isFinite, width >= 2, height >= 2,
              width < CGFloat(Int32.max), height < CGFloat(Int32.max) else { return nil }
        let (pixelWidth, pixelHeight) = VideoEncodingSettings.evenDimensions(width: width, height: height)
        let snappedWidth = CGFloat(pixelWidth) / backingScale
        let snappedHeight = CGFloat(pixelHeight) / backingScale
        // Display origins are whole points, so the global pixel grid is the
        // display's own.
        var left = (rect.minX * backingScale).rounded() / backingScale
        var top = (rect.maxY * backingScale).rounded() / backingScale
        left = min(max(left, displayBounds.minX), displayBounds.maxX - snappedWidth)
        top = max(min(top, displayBounds.maxY), displayBounds.minY + snappedHeight)
        let snapped = CGRect(x: left, y: top - snappedHeight, width: snappedWidth, height: snappedHeight)
        return (snapped, pixelWidth, pixelHeight)
    }

    enum ConfigurationError: LocalizedError {
        case invalidRegionOrFrameRate
        var errorDescription: String? { "The recording area or frame rate is invalid. Select an area on the current display and try again." }
    }
}
