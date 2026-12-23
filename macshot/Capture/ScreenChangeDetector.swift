import Accelerate
import AVFoundation

/// Finds the moments in a video where something visibly changes on screen, so
/// Remove Pauses keeps them even when nothing else recorded them: typing
/// without keystroke data, a page loading, a build log scrolling, the result
/// of a click appearing, a pointer drawn into the pixels.
///
/// Frames become small luma thumbnails, compared with the screen states seen
/// in the last couple of seconds. A frame showing a state that isn't among
/// them is a change. So is the first return to an earlier state (a menu
/// closing again), but not later returns: a caret blinking or a spinner
/// turning repeats itself and stops counting after one cycle, while slow
/// progress adds up against the stored state until it counts.
nonisolated enum ScreenChangeDetector {
    /// A luma thumbnail, row by row from the top.
    struct Thumbnail: Equatable, Sendable {
        let width: Int
        let height: Int
        let luma: [UInt8]
    }

    /// A thumbnail pixel changed when its luma moved by more than this; video
    /// compression noise stays well below it after averaging.
    static let lumaThreshold = 16
    /// Two thumbnails differ when at least this many pixels changed. One
    /// character of 13-point text on a full laptop screen changes 2 to 4,
    /// so slow typing counts every keystroke or two; a pointer moving a few
    /// points or a small control flipping counts too.
    static let minChangedPixels = 4
    /// Thumbnails are at most this wide (about 5 points of a laptop screen per pixel).
    static let maxThumbnailWidth = 320
    /// A state not seen for this long is forgotten. Frames this far before
    /// each span are read too, so the span's first frames have a history.
    static let memory: Double = 2.0
    static let maxStates = 24

    static func differs(_ a: Thumbnail, _ b: Thumbnail) -> Bool {
        guard a.width == b.width, a.height == b.height, a.luma.count == b.luma.count else { return true }
        var changed = 0
        a.luma.withUnsafeBufferPointer { pa in
            b.luma.withUnsafeBufferPointer { pb in
                for i in 0..<pa.count where abs(Int(pa[i]) - Int(pb[i])) > lumaThreshold {
                    changed += 1
                    if changed >= minChangedPixels { break }
                }
            }
        }
        return changed >= minChangedPixels
    }

    /// The screen's recent states; reports frames that show something new.
    struct Tracker {
        private struct State {
            let thumbnail: Thumbnail
            var lastSeen: Double
            var visits: Int
        }
        /// Oldest first; the last one is on screen.
        private var states: [State] = []

        /// Feeds the next frame; true when it shows a change. The first frame
        /// only sets the baseline.
        mutating func isChange(_ thumbnail: Thumbnail, at time: Double) -> Bool {
            if var current = states.popLast() {
                // Forget states not seen for a while; the one on screen stays.
                states.removeAll { time - $0.lastSeen > ScreenChangeDetector.memory }
                if !ScreenChangeDetector.differs(current.thumbnail, thumbnail) {
                    // Compared with the state as it first appeared, so slow
                    // changes add up instead of creeping past unnoticed.
                    current.lastSeen = time
                    states.append(current)
                    return false
                }
                states.append(current)
            }
            if let index = states.dropLast().lastIndex(where: { !ScreenChangeDetector.differs($0.thumbnail, thumbnail) }) {
                var state = states.remove(at: index)
                state.lastSeen = time
                state.visits += 1
                states.append(state)
                // The first return is something happening (a menu closing);
                // after that the state belongs to a cycle (a caret blinking).
                return state.visits == 2
            }
            let isFirst = states.isEmpty
            states.append(State(thumbnail: thumbnail, lastSeen: time, visits: 1))
            if states.count > ScreenChangeDetector.maxStates { states.removeFirst() }
            return !isFirst
        }
    }

    /// The pixel columns and rows a normalized crop (top-left origin) covers.
    static func pixelRegion(crop: CGRect, width: Int, height: Int) -> (x: Range<Int>, y: Range<Int>) {
        func span(_ from: CGFloat, _ to: CGFloat, _ size: Int) -> Range<Int> {
            guard from.isFinite, to.isFinite else { return 0..<size }
            let lower = min(size, max(0, Int((from * CGFloat(size)).rounded(.down))))
            let upper = min(size, max(lower, Int((to * CGFloat(size)).rounded(.up))))
            return lower..<upper
        }
        return (span(crop.minX, crop.maxX, width), span(crop.minY, crop.maxY, height))
    }

    /// Averages square blocks of an 8-bit luma plane inside `crop` into a
    /// thumbnail at most `maxThumbnailWidth` wide.
    static func thumbnail(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                          crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> Thumbnail? {
        guard width > 0, height > 0, bytesPerRow >= width else { return nil }
        let region = pixelRegion(crop: crop, width: width, height: height)
        guard !region.x.isEmpty, !region.y.isEmpty else { return nil }
        let block = max(1, (region.x.count + maxThumbnailWidth - 1) / maxThumbnailWidth)
        let columns = (region.x.count + block - 1) / block
        let rows = (region.y.count + block - 1) / block
        var luma8 = [UInt8](repeating: 0, count: columns * rows)
        // Whole rows at a time: every frame of an hour may come through here.
        // The sums are whole numbers far below 2^24, which a Float holds exactly.
        let size = region.x.count, whole = size / block
        let line = UnsafeMutablePointer<Float>.allocate(capacity: size), sums = UnsafeMutablePointer<Float>.allocate(capacity: size)
        defer { line.deallocate(); sums.deallocate() }
        let ones = [Float](repeating: 1, count: block)
        var blocks = [Float](repeating: 0, count: columns)
        for row in 0..<rows {
            let top = region.y.lowerBound + row * block, bottom = min(top + block, region.y.upperBound)
            vDSP_vclr(sums, 1, vDSP_Length(size))
            for y in top..<bottom {
                vDSP_vfltu8(luma + y * bytesPerRow + region.x.lowerBound, 1, line, 1, vDSP_Length(size))
                vDSP_vadd(line, 1, sums, 1, sums, 1, vDSP_Length(size))
            }
            vDSP_desamp(sums, vDSP_Stride(block), ones, &blocks, vDSP_Length(whole), vDSP_Length(block))
            // What is left over is a narrower block.
            if whole < columns { vDSP_sve(sums + whole * block, 1, &blocks[whole], vDSP_Length(size - whole * block)) }
            for column in 0..<columns {
                let count = (bottom - top) * (column < whole ? block : size - whole * block)
                luma8[row * columns + column] = UInt8(Int(blocks[column]) / count)
            }
        }
        return Thumbnail(width: columns, height: rows, luma: luma8)
    }

    /// The luma plane of a decoded frame (any bi- or tri-planar YCbCr format).
    static func thumbnail(of pixels: CVPixelBuffer, crop: CGRect) -> Thumbnail? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard CVPixelBufferIsPlanar(pixels), CVPixelBufferGetPlaneCount(pixels) >= 2,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return nil }
        return thumbnail(luma: base.assumingMemoryBound(to: UInt8.self),
                         width: CVPixelBufferGetWidthOfPlane(pixels, 0), height: CVPixelBufferGetHeightOfPlane(pixels, 0),
                         bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pixels, 0), crop: crop)
    }

    // MARK: Reading a video

    enum ScanError: LocalizedError {
        case unreadable
        var errorDescription: String? { CocoaError(.fileReadCorruptFile).localizedDescription }
    }

    /// What to read: source-time spans of one video track. Read on a worker;
    /// the track is not shared with playback while it runs.
    struct Request: @unchecked Sendable {
        nonisolated(unsafe) let asset: AVAsset
        nonisolated(unsafe) let track: AVAssetTrack
        let spans: [(Double, Double)]
        /// Normalized, top-left origin, in the decoded frame: only changes
        /// inside it can be seen in the edited video.
        let crop: CGRect
        let lease: TemporaryMediaLease?
    }

    /// Source times of the frames in `request.spans` (and the `memory`
    /// before each) that show a change. Throws if the video can't be read,
    /// so a caller never mistakes an unreadable video for a still one.
    /// - Parameter progress: How much of the spans was read, 0 to 1, for a
    ///   long recording. Called on the reading thread, at most once a percent.
    static func changeTimes(_ request: Request,
                            cancellation: MediaExportCancellation = MediaExportCancellation(),
                            progress: (@Sendable (Double) -> Void)? = nil) async throws -> [Double] {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Double], Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try scan(request, cancellation: cancellation, progress: progress) })
                }
            }
        }, onCancel: { cancellation.cancel() })
    }

    /// Spans to read, each with its history, joined where they meet.
    static func readSpans(for spans: [(Double, Double)]) -> [(Double, Double)] {
        var result: [(Double, Double)] = []
        for span in spans.filter({ $0.0.isFinite && $0.1.isFinite && $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
            let start = max(0, span.0 - memory)
            if let last = result.last, start <= last.1 {
                result[result.count - 1].1 = max(last.1, span.1)
            } else {
                result.append((start, span.1))
            }
        }
        return result
    }

    private static func scan(_ request: Request, cancellation: MediaExportCancellation,
                             progress: (@Sendable (Double) -> Void)?) throws -> [Double] {
        defer { withExtendedLifetime(request.lease) {} }
        var changes: [Double] = []
        let spans = readSpans(for: request.spans)
        let length = spans.reduce(0) { $0 + $1.1 - $1.0 }
        var read = 0.0, reported = 0.0
        for span in spans {
            try cancellation.check()
            let reader = try AVAssetReader(asset: request.asset)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: span.0, preferredTimescale: 600),
                                           end: CMTime(seconds: span.1, preferredTimescale: 600))
            let output = AVAssetReaderTrackOutput(track: request.track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw ScanError.unreadable }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? ScanError.unreadable }
            defer { reader.cancelReading() }
            var tracker = Tracker()
            while true {
                try cancellation.check()
                let finished: Bool = try autoreleasepool {
                    guard let sample = output.copyNextSampleBuffer() else { return true }
                    let time = sample.presentationTimeStamp.seconds
                    guard time.isFinite, let pixels = sample.imageBuffer else { return false }
                    guard let thumbnail = thumbnail(of: pixels, crop: request.crop) else { throw ScanError.unreadable }
                    if tracker.isChange(thumbnail, at: time) { changes.append(time) }
                    let share = (read + min(max(time, span.0), span.1) - span.0) / length
                    if share >= reported + 0.01 {
                        reported = share
                        progress?(share)
                    }
                    return false
                }
                if finished { break }
            }
            try cancellation.check()
            guard reader.status == .completed else { throw reader.error ?? ScanError.unreadable }
            read += span.1 - span.0
        }
        return changes.sorted()
    }
}
