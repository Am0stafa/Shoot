import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

/// Where the person is in a camera picture: one byte per pixel from the top
/// left, 255 on the person.
nonisolated struct CameraMask: Equatable, Sendable {
    var width: Int
    var height: Int
    var bytes: [UInt8]
}

/// One camera picture as `CameraMatte.steady` compares it.
nonisolated struct CameraSight: Equatable, Sendable {
    var mask: CameraMask
    /// How bright the picture is under every pixel of the mask; empty when
    /// that is unknown.
    var brightness: [UInt8] = []
}

/// Finds the person in an upright picture. Called on one queue, one picture
/// at a time.
nonisolated protocol CameraSegmenting: AnyObject, Sendable {
    func mask(of picture: CVPixelBuffer) throws -> CameraMask
    /// Seconds one answer may take before an export gives up on it. Loading
    /// the model is not part of it (`CameraMatte.warmUp`), and a frame has to
    /// fail before the export around it is stopped for standing still
    /// (`MediaExportPump.stallLimit`).
    var patience: Double { get }
}

nonisolated extension CameraSegmenting {
    var patience: Double { 30 }
}

/// Vision's person segmentation, on this Mac. One request serves every
/// picture: the first use loads the model.
nonisolated final class VisionPersonSegmenter: CameraSegmenting, @unchecked Sendable {
    enum Failure: Error { case noMask }

    private let request: VNGeneratePersonSegmentationRequest = {
        let request = VNGeneratePersonSegmentationRequest()
        // Vision scales the picture down by itself. `accurate` looks a little
        // closer and takes several frames' time.
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return request
    }()

    func mask(of picture: CVPixelBuffer) throws -> CameraMask {
        try VNImageRequestHandler(cvPixelBuffer: picture, orientation: .up).perform([request])
        guard let result = request.results?.first?.pixelBuffer else { throw Failure.noMask }
        CVPixelBufferLockBaseAddress(result, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(result, .readOnly) }
        let width = CVPixelBufferGetWidth(result), height = CVPixelBufferGetHeight(result)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(result) else { throw Failure.noMask }
        let stride = CVPixelBufferGetBytesPerRow(result)
        var bytes = [UInt8](repeating: 0, count: width * height)
        bytes.withUnsafeMutableBytes { target in
            for y in 0..<height { memcpy(target.baseAddress! + y * width, base + y * stride, width) }
        }
        return CameraMask(width: width, height: height, bytes: bytes)
    }
}

enum CameraMatteError: LocalizedError {
    case unavailable
    var errorDescription: String? {
        L("The person could not be told apart from the background. Set the camera's background to Original, or try again.")
    }
}

/// Masks for the camera's background effect.
///
/// Exports wait for every frame's own mask. The preview waits a part of a
/// frame at most, then shows the nearest mask it has and says so once the
/// right one is there. A mask depends on its camera frame and the ones just
/// before it in the recording, never on how playback got there, so the
/// preview settles on what an export writes.
nonisolated final class CameraMatte: @unchecked Sendable {
    enum Mode: Sendable {
        /// Seconds a frame may wait for its mask.
        case preview(patience: Double)
        case exact
    }

    /// Seconds an export waits for the model. A Mac that never ran it may have
    /// to compile it first, which takes about a minute for the model that
    /// reads text (`OCRServiceClient`).
    static let warmUpLimit: Double = 180
    /// A mask this far away (source seconds) still describes about the same pose.
    static let reach: Double = 0.5
    /// Earlier frames that steady a mask, and how far back they may be.
    static let steadyingFrames = 5
    static let steadyingReach: Double = 0.17

    private final class Entry {
        let time: Double
        /// `nil` when Vision failed on this picture.
        let sight: CameraSight?
        var used: UInt64 = 0
        /// The steadied mask, and the frames it was made from.
        var steady: (sources: [UInt64], image: CIImage)?
        init(time: Double, sight: CameraSight?) { self.time = time; self.sight = sight }
    }

    private struct Job: @unchecked Sendable {
        let key: UInt64
        let picture: CVPixelBuffer
        let transform: CGAffineTransform
        let time: Double
    }

    let mode: Mode
    private let segmenter: any CameraSegmenting
    private let queue = DispatchQueue(label: "macshot.camera-matte", qos: .userInitiated)
    private let condition = NSCondition()
    private var entries: [UInt64: Entry] = [:]
    private var clock: UInt64 = 0
    private var running: (key: UInt64, since: TimeInterval)?
    private var waiting: [Job] = []
    /// Bumped when the frames in flight are cancelled.
    private var generation = 0
    /// The last frame that was drawn without its own mask.
    private var late: UInt64?
    private var lateHandler: (@Sendable () -> Void)?
    /// Turns the pictures of a turned camera; only `queue` uses it.
    private var context: CIContext?

    /// About two seconds of camera, 35 MB. An export never looks back.
    private var capacity: Int {
        if case .exact = mode { return 30 }
        return 60
    }

    init(mode: Mode, segmenter: any CameraSegmenting = VisionPersonSegmenter()) {
        self.mode = mode
        self.segmenter = segmenter
    }

    /// Called off the main thread when a frame that was drawn without its own
    /// mask could now be drawn with it.
    func onLateMask(_ handler: (@Sendable () -> Void)?) {
        condition.lock()
        lateHandler = handler
        condition.unlock()
    }

    /// A frame that will be drawn soon: its mask can be made meanwhile.
    func prepare(_ picture: CVPixelBuffer, transform: CGAffineTransform, time: Double) {
        let key = Self.key(of: picture)
        condition.lock()
        defer { condition.unlock() }
        guard entries[key] == nil, running?.key != key, !waiting.contains(where: { $0.key == key }) else { return }
        if case .preview = mode, waiting.count >= 3 { return }
        waiting.append(Job(key: key, picture: picture, transform: transform, time: time))
        startNext()
    }

    /// Alpha image of the person at the mask's own size, or `nil` when no
    /// mask is known yet.
    /// - Parameters:
    ///   - transform: Turns the picture upright (Core Image space).
    ///   - time: The recording's time, which tells which frames are neighbours.
    func mask(for picture: CVPixelBuffer, transform: CGAffineTransform, time: Double) throws -> CIImage? {
        let key = Self.key(of: picture)
        condition.lock()
        defer { condition.unlock() }
        if entries[key] == nil {
            let current = generation
            if running?.key != key {
                waiting.removeAll { $0.key == key }
                waiting.insert(Job(key: key, picture: picture, transform: transform, time: time), at: 0)
                if case .preview = mode, waiting.count > 3 { waiting.removeLast() }
                startNext()
            }
            let deadline = Date(timeIntervalSinceNow: patience)
            while entries[key] == nil, generation == current, condition.wait(until: deadline) {}
            if case .exact = mode, entries[key] == nil, generation != current { throw CancellationError() }
        }
        if let entry = entries[key] {
            if entry.sight != nil { return steadied(entry, key: key) }
        } else if case .preview = mode {
            late = key
        }
        if let nearest = nearestEntry(to: time) { return steadied(nearest.entry, key: nearest.key) }
        if case .exact = mode { throw CameraMatteError.unavailable }
        return nil
    }

    /// Lets go of the frames that wait: nobody needs them any more.
    func stopWaiting() {
        condition.lock()
        generation += 1
        waiting.removeAll()
        condition.broadcast()
        condition.unlock()
    }

    // MARK: Before an export

    /// The masks the frames of `composition` wait for, if any.
    static func needed(by composition: AVVideoComposition?) -> CameraMatte? {
        composition?.instructions.lazy.compactMap { ($0 as? EffectsCompositionInstruction)?.scene?.webcam?.matte }.first
    }

    /// Loads the model, by finding nobody in a small black picture. An export
    /// does this before it reads anything: waiting for the model inside the
    /// first frame, it would be stopped for standing still. Cancelling
    /// returns at once; the model goes on loading by itself.
    func warmUp(limit: Double = warmUpLimit) async throws {
        let answer = FirstAnswer()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                answer.deliver(to: continuation)
                queue.async {
                    // What is wrong with it, if anything, shows on the frames.
                    autoreleasepool { _ = Self.blackPicture().flatMap { try? self.segmenter.mask(of: $0) } }
                    answer.give(.success(()))
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit) { answer.give(.failure(CameraMatteError.unavailable)) }
            }
        }, onCancel: { answer.give(.failure(CancellationError())) })
    }

    /// Passes on whichever answer comes first.
    private final class FirstAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var answer: Result<Void, Error>?

        func deliver(to continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            let answer = answer
            if answer == nil { self.continuation = continuation }
            lock.unlock()
            if let answer { continuation.resume(with: answer) }
        }

        func give(_ answer: Result<Void, Error>) {
            lock.lock()
            let waiting = continuation
            continuation = nil
            if self.answer == nil { self.answer = answer }
            lock.unlock()
            waiting?.resume(with: answer)
        }
    }

    private static func blackPicture() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 256, 192, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, 0, CVPixelBufferGetDataSize(buffer)) }
        return buffer
    }

    // MARK: Segmenting

    /// Holding the lock.
    private var patience: Double {
        guard case .preview(let patience) = mode else { return segmenter.patience }
        // The model is still loading: every frame would wait for nothing.
        if let running, ProcessInfo.processInfo.systemUptime - running.since > 0.25 { return 0 }
        return patience
    }

    /// Holding the lock.
    private func startNext() {
        guard running == nil, !waiting.isEmpty else { return }
        let job = waiting.removeFirst()
        running = (job.key, ProcessInfo.processInfo.systemUptime)
        queue.async { self.run(job) }
    }

    private func run(_ job: Job) {
        let sight = autoreleasepool { () -> CameraSight? in
            let picture = upright(job)
            guard let mask = try? segmenter.mask(of: picture) else { return nil }
            return CameraSight(mask: Self.withoutStrays(mask), brightness: Self.brightness(of: picture, width: mask.width, height: mask.height))
        }
        condition.lock()
        clock += 1
        let entry = Entry(time: job.time, sight: sight)
        entry.used = clock
        entries[job.key] = entry
        while entries.count > capacity, let oldest = entries.min(by: { $0.value.used < $1.value.used }) {
            entries.removeValue(forKey: oldest.key)
        }
        running = nil
        startNext()
        let handler = late == job.key ? lateHandler : nil
        if late == job.key { late = nil }
        condition.broadcast()
        condition.unlock()
        handler?()
    }

    /// Cameras deliver upright pictures; a turned one is redrawn small.
    private func upright(_ job: Job) -> CVPixelBuffer {
        guard !job.transform.isIdentity else { return job.picture }
        let image = CIImage(cvPixelBuffer: job.picture).transformed(by: job.transform)
        let scale = min(1, 640 / max(image.extent.width, image.extent.height, 1))
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, max(2, Int((image.extent.width * scale).rounded())), max(2, Int((image.extent.height * scale).rounded())),
                            kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return job.picture }
        let context = context ?? CIContext(options: [.cacheIntermediates: false])
        self.context = context
        context.render(image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))), to: buffer)
        return buffer
    }

    /// Tells camera frames apart by their content: a composition repeats and
    /// skips frames, and doesn't say which one it hands out. The samples lie
    /// on a slanted grid, so an edge between two of them isn't missed.
    static func key(of picture: CVPixelBuffer) -> UInt64 {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ value: UInt32) { hash = (hash ^ UInt64(value)) &* 0x0000_0100_0000_01b3 }
        mix(UInt32(truncatingIfNeeded: width))
        mix(UInt32(truncatingIfNeeded: height))
        guard let base = CVPixelBufferGetBaseAddress(picture) else { return hash }
        let stride = CVPixelBufferGetBytesPerRow(picture)
        let step = max(1, width / 100)
        for (row, y) in Swift.stride(from: 0, to: height, by: step).enumerated() {
            let line = (base + y * stride).assumingMemoryBound(to: UInt32.self)
            var x = (row * 5) % step
            while x < width { mix(line[x]); x += step }
        }
        return hash
    }

    // MARK: Strays

    /// Drops what the model took for a person somewhere in the room, like a
    /// blanket on a sofa: patches apart from the person in front that are
    /// small next to them and faint. A hand held into the picture is as clear
    /// as the rest of the person, and stays.
    static func withoutStrays(_ mask: CameraMask) -> CameraMask {
        // In blocks of 4 × 4: fine enough for a hand, and quick.
        let columns = (mask.width + 3) / 4, rows = (mask.height + 3) / 4
        guard columns > 0, rows > 0, mask.bytes.count == mask.width * mask.height else { return mask }
        var peaks = [UInt8](repeating: 0, count: columns * rows)
        var sums = [Int32](repeating: 0, count: columns * rows)
        mask.bytes.withUnsafeBufferPointer { bytes in
            for y in 0..<mask.height {
                for x in 0..<mask.width {
                    let value = bytes[y * mask.width + x], block = (y >> 2) * columns + (x >> 2)
                    if value > peaks[block] { peaks[block] = value }
                    sums[block] &+= Int32(value)
                }
            }
        }
        func neighbours(_ block: Int, _ visit: (Int) -> Void) {
            let x = block % columns, y = block / columns
            for ny in max(0, y - 1)...min(rows - 1, y + 1) {
                for nx in max(0, x - 1)...min(columns - 1, x + 1) { visit(ny * columns + nx) }
            }
        }
        // Patches of blocks that are more person than not.
        var patches: [(blocks: [Int], mass: Int)] = []
        var isKnown = peaks.map { $0 < strayThreshold }
        for start in peaks.indices where !isKnown[start] {
            isKnown[start] = true
            var blocks = [start], next = 0, mass = 0
            while next < blocks.count {
                mass += Int(sums[blocks[next]])
                neighbours(blocks[next]) { if !isKnown[$0] { isKnown[$0] = true; blocks.append($0) } }
                next += 1
            }
            patches.append((blocks, mass))
        }
        let largest = patches.map(\.mass).max() ?? 0
        var stays = [Bool](repeating: false, count: peaks.count)
        for patch in patches {
            let share = Double(patch.mass) / Double(max(largest, 1)), clarity = patch.mass / (patch.blocks.count * 16)
            guard share >= 0.2 || (share >= 0.006 && clarity >= 175) else { continue }
            for block in patch.blocks { stays[block] = true }
        }
        // Their soft edge belongs to them: two blocks around, for loose hair.
        for _ in 0..<2 {
            var grown = stays
            for block in stays.indices where stays[block] { neighbours(block) { grown[$0] = true } }
            stays = grown
        }
        var result = mask
        for block in stays.indices where !stays[block] && peaks[block] > 0 {
            let left = block % columns * 4, top = block / columns * 4
            for y in top..<min(top + 4, mask.height) {
                for x in left..<min(left + 4, mask.width) { result.bytes[y * mask.width + x] = 0 }
            }
        }
        return result
    }

    private static let strayThreshold: UInt8 = 100

    // MARK: Steadying

    /// Holding the lock.
    private func nearestEntry(to time: Double) -> (key: UInt64, entry: Entry)? {
        entries.filter { $0.value.sight != nil && abs($0.value.time - time) <= Self.reach }
            .min { abs($0.value.time - time) < abs($1.value.time - time) }
            .map { ($0.key, $0.value) }
    }

    /// Holding the lock. The mask of one frame, steadied by the ones just
    /// before it in the recording, wherever playback came from.
    private func steadied(_ entry: Entry, key: UInt64) -> CIImage? {
        clock += 1
        entry.used = clock
        guard let sight = entry.sight else { return nil }
        let earlier = entries.filter {
            $0.key != key && $0.value.sight != nil
                && $0.value.time < entry.time && entry.time - $0.value.time <= Self.steadyingReach
        }.sorted { $0.value.time > $1.value.time }.prefix(Self.steadyingFrames)
        let sources = earlier.map(\.key)
        if let steady = entry.steady, steady.sources == sources { return steady.image }
        let mask = Self.steady(sight, by: earlier.compactMap(\.value.sight))
        let image = CIImage(bitmapData: Data(mask.bytes), bytesPerRow: mask.width,
                            size: CGSize(width: mask.width, height: mask.height), format: .A8, colorSpace: nil)
        entry.steady = (sources, image)
        return image
    }

    /// Averages out the shimmer of a mask's edge. Where the picture stands
    /// still the person does too, and earlier masks count, the older the less;
    /// where something moves only the frame's own mask does, so nothing trails
    /// behind it.
    static func steady(_ sight: CameraSight, by earlier: [CameraSight]) -> CameraMask {
        let mask = sight.mask, count = mask.bytes.count
        let earlier = earlier.filter { $0.mask.width == mask.width && $0.mask.height == mask.height && $0.brightness.count == count }
        guard !earlier.isEmpty, sight.brightness.count == count else { return mask }
        var result = mask
        var sums = mask.bytes.map { Int32($0) * 256 }
        var weights = [Int32](repeating: 256, count: count)
        for (age, other) in earlier.enumerated() {
            steadyingWeights[min(age, steadyingWeights.count - 1)].withUnsafeBufferPointer { table in
                sight.brightness.withUnsafeBufferPointer { now in
                    other.brightness.withUnsafeBufferPointer { before in
                        other.mask.bytes.withUnsafeBufferPointer { values in
                            sums.withUnsafeMutableBufferPointer { sums in
                                weights.withUnsafeMutableBufferPointer { weights in
                                    for i in 0..<count {
                                        let weight = table[Int(abs(Int32(now[i]) - Int32(before[i])))]
                                        sums[i] &+= Int32(values[i]) &* weight
                                        weights[i] &+= weight
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        for i in 0..<count { result.bytes[i] = UInt8(clamping: (sums[i] + weights[i] / 2) / weights[i]) }
        return result
    }

    /// Weight (of 256) by age and by how much the brightness changed: camera
    /// noise is a few levels, an edge that moves is many.
    private static let steadyingWeights: [[Int32]] = [0.95, 0.85, 0.7, 0.55, 0.4].map { strength in
        (0...255).map { change in
            let d = Double(change) / 8
            return Int32((256 * strength * exp(-d * d)).rounded())
        }
    }

    /// Brightness of `picture` at a mask's size, four samples for each pixel.
    static func brightness(of picture: CVPixelBuffer, width: Int, height: Int) -> [UInt8] {
        guard CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_32BGRA, width > 0, height > 0 else { return [] }
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(picture)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let stride = CVPixelBufferGetBytesPerRow(picture)
        // Where the green of the samples is.
        func samples(_ count: Int, of total: Int) -> [Int] { (0..<count * 2).map { min(($0 * 2 + 1) * total / (count * 4), total - 1) } }
        let columns = samples(width, of: CVPixelBufferGetWidth(picture)).map { $0 * 4 + 1 }
        let rows = samples(height, of: CVPixelBufferGetHeight(picture)).map { $0 * stride }
        var result = [UInt8](repeating: 0, count: width * height)
        result.withUnsafeMutableBufferPointer { result in
            columns.withUnsafeBufferPointer { columns in
                for y in 0..<height {
                    let upper = base + rows[y * 2], lower = base + rows[y * 2 + 1]
                    for x in 0..<width {
                        let a = columns[x * 2], b = columns[x * 2 + 1]
                        result[y * width + x] = UInt8((Int(upper[a]) + Int(upper[b]) + Int(lower[a]) + Int(lower[b]) + 2) / 4)
                    }
                }
            }
        }
        return result
    }
}

// MARK: - Pictures

/// What happens to the room behind the person. Pure Core Image, at the
/// camera picture's own size.
nonisolated enum CameraBackdrop {
    /// - Parameter mask: `nil` while nobody knows where the person is: then
    ///   everything is blurred, so the room never shows.
    static func blurred(_ picture: CIImage, person mask: CIImage?, strength: Double) -> CIImage {
        let extent = picture.extent
        let sigma = Double(extent.height) * (0.008 + 0.052 * min(max(strength, 0), 1))
        guard let mask else { return picture.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent) }
        let person = fitted(mask, to: extent)
        // The room without the person: blurred together, people glow around
        // their own outline.
        let room = picture.applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: person])
            .applyingGaussianBlur(sigma: sigma)
            .unpremultiplyingAlpha().settingAlphaOne(in: extent).cropped(to: extent)
        return picture.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: room, kCIInputMaskImageKey: person,
        ]).cropped(to: extent)
    }

    static func cutOut(_ picture: CIImage, person mask: CIImage) -> CIImage {
        let extent = picture.extent
        // A little inside the outline: its outermost pixels are half room.
        let person = fitted(mask, to: extent)
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1.6),
                                                          "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: -0.45)])
            .applyingFilter("CIColorClamp")
        return picture.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: person,
        ]).cropped(to: extent)
    }

    private static func fitted(_ mask: CIImage, to extent: CGRect) -> CIImage {
        let size = mask.extent
        return mask.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: extent.width / max(size.width, 1), y: extent.height / max(size.height, 1))
                .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY)))
            .cropped(to: extent)
    }
}

// MARK: - Compositor

nonisolated extension VideoWebcamLayer {
    /// The camera frame as it is shown: upright, with its background effect.
    /// `nil` while a person without background can't be shown yet.
    func picture(_ frame: CVPixelBuffer, time: Double) throws -> CIImage? {
        let upright = CIImage(cvPixelBuffer: frame).transformed(by: uprightTransform)
        guard style.background != .original else { return upright }
        let mask = try matte?.mask(for: frame, transform: uprightTransform, time: time)
        if style.background == .blur { return CameraBackdrop.blurred(upright, person: mask, strength: style.blur) }
        return mask.map { CameraBackdrop.cutOut(upright, person: $0) }
    }
}

/// Links a compositor to the masks its frames need.
nonisolated final class CameraMatteFeed: @unchecked Sendable {
    private let lock = NSLock()
    private weak var matte: CameraMatte?

    /// Masks are made while the frames before are still being drawn.
    func prepare(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? EffectsCompositionInstruction,
              let webcam = instruction.scene?.webcam, webcam.style.background != .original, let matte = webcam.matte,
              !instruction.insertHidesScene(of: request), let frame = request.sourceFrame(byTrackID: webcam.trackID) else { return }
        lock.lock()
        self.matte = matte
        lock.unlock()
        matte.prepare(frame, transform: webcam.uprightTransform,
                      time: VideoTimelineMapping(entries: instruction.timeMap).sourceTime(at: request.compositionTime.seconds))
    }

    /// Cancelling waits for the frame being drawn, which may wait for a mask.
    func cancel() {
        lock.lock()
        let matte = matte
        lock.unlock()
        matte?.stopWaiting()
    }
}
