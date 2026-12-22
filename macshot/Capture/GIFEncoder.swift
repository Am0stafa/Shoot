import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreVideo
import CoreMedia
import Darwin

/// Writes an animation incrementally with a bounded queue of independent ImageIO jobs.
/// Unchanged pixels extend the pending frame's hold instead of being quantized
/// again. Calls are serialized by a lock; the exporter uses one worker queue.
final class GIFEncoder: @unchecked Sendable {
    enum EncodingError: LocalizedError {
        case invalidFrame, invalidTime, noFrames, closed, encodingFailed
        nonisolated var errorDescription: String? {
            switch self {
            case .invalidFrame: return "The recording contains an unsupported GIF frame."
            case .invalidTime: return "The recording contains invalid GIF frame timing."
            case .noFrames: return "No frames were read from the recording."
            case .closed: return "The GIF encoder is no longer accepting frames."
            case .encodingFailed: return "A GIF frame could not be encoded."
            }
        }
    }

    /// Frames quantized at once, and the changed pixels they may hold.
    nonisolated static let defaultConcurrentFrames = 4
    nonisolated private static let concurrentPixelBudget = 4 * 1024 * 1024
    private let maximumConcurrentFrames: Int
    private let url: URL
    private let lock = NSLock()
    private let writeData: @Sendable (FileHandle, Data) throws -> Void
    private let loop: GIFLoop
    nonisolated(unsafe) private var file: FileHandle?
    nonisolated(unsafe) private var ownsFile = false
    nonisolated(unsafe) private var complete = false
    private let encodingQueue = DispatchQueue(label: "macshot.gif.frames", qos: .userInitiated, attributes: .concurrent)
    private let jobsCancelled = GIFJobCancellation()
    nonisolated(unsafe) private var pending: [(start: Int64, pixelCount: Int, job: GIFEncodingJob)] = []
    nonisolated(unsafe) private var previousPixels: GIFPixels?
    /// What the frames' values mean; nil for sRGB, the only thing a GIF can
    /// hold. All frames of a movie say the same.
    nonisolated(unsafe) private var colors: CGColorSpace?
    nonisolated(unsafe) private var lastTick: Int64 = -1
    nonisolated(unsafe) private var lastPresentationTime = CMTime.invalid

    /// `maximumConcurrentFrames` 1 quantizes one frame at a time; the output
    /// bytes are the same at any setting (tests compare them).
    nonisolated init(url: URL, loop: GIFLoop = .forever,
                     maximumConcurrentFrames: Int = GIFEncoder.defaultConcurrentFrames,
                     writeData: @escaping @Sendable (FileHandle, Data) throws -> Void = {
        try $0.write(contentsOf: $1)
    }) throws {
        self.maximumConcurrentFrames = max(1, maximumConcurrentFrames)
        self.loop = loop
        self.url = url
        self.writeData = writeData
        guard url.isFileURL else { throw CocoaError(.fileWriteInvalidFileName) }
        let descriptor = try url.withUnsafeFileSystemRepresentation {
            guard let path = $0 else { throw CocoaError(.fileWriteInvalidFileName) }
            // The usual permissions, as a movie gets them (the umask applies):
            // a GIF saved in a shared folder has to open for others.
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        }
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        ownsFile = true
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    deinit { abortLocked() }

    /// Presentation time is relative to the exported timeline. The first frame
    /// must start at zero; subsequent frames must advance on GIF's 100 Hz clock.
    nonisolated func addFrame(_ buffer: CVPixelBuffer, at presentationTime: CMTime) throws {
        lock.lock()
        defer { lock.unlock() }
        do {
            guard let file, !complete else { throw EncodingError.closed }
            let tick = try Self.tick(presentationTime)
            guard tick > lastTick, lastTick >= 0 || tick == 0 else { throw EncodingError.invalidTime }
            guard let changed = try GIFPixels.update(buffer, previous: &previousPixels) else {
                lastTick = tick
                lastPresentationTime = presentationTime
                return
            }
            let width = CVPixelBufferGetWidth(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            // Bound ImageIO working sets by the changed rectangles, so even a
            // Retina recording can encode several small cursor patches at once.
            let pixelCount = changed.pixels.width * changed.pixels.height
            while !pending.isEmpty && (pending.count >= maximumConcurrentFrames ||
                   pending.reduce(pixelCount, { $0 + $1.pixelCount }) > Self.concurrentPixelBudget) {
                try flushFirst(nextTick: tick, to: file)
            }
            if lastTick < 0 {
                colors = VideoColor.playerSpace(of: buffer)
                var header = Data("GIF89a".utf8)
                header.append(contentsOf: Self.littleEndian(width) + Self.littleEndian(height))
                // No global palette; each frame carries the palette generated
                // for its own pixels. Full opaque frames use disposal method 1.
                header.append(contentsOf: [0x70, 0, 0])
                if let repeats = loop.repeats {
                    header.append(contentsOf: [0x21, 0xff, 11])
                    header.append(Data("NETSCAPE2.0".utf8))
                    header.append(contentsOf: [3, 1] + Self.littleEndian(repeats) + [0])
                }
                try writeData(file, header)
            }
            let job = GIFEncodingJob(queue: encodingQueue) { [jobsCancelled, colors] in
                guard !jobsCancelled.isCancelled else { throw CancellationError() }
                return try GIFFramePacket.encode(changed.pixels, colors: colors, x: changed.x, y: changed.y)
            }
            pending.append((tick, pixelCount, job))
            lastTick = tick
            lastPresentationTime = presentationTime
        } catch {
            abortLocked()
            throw error
        }
    }

    /// End time supplies the final frame's actual hold, including a static tail.
    /// GIF delays have a 16-bit limit; longer holds are split without re-encoding.
    nonisolated func finish(at endTime: CMTime) throws {
        lock.lock()
        defer { lock.unlock() }
        if complete { return }
        do {
            guard let file else { throw EncodingError.closed }
            guard !pending.isEmpty else { throw EncodingError.noFrames }
            let rounded = try Self.tick(endTime)
            guard CMTimeCompare(endTime, lastPresentationTime) > 0 else { throw EncodingError.invalidTime }
            let tick = max(rounded, lastTick + 1)
            while !pending.isEmpty {
                try flushFirst(nextTick: tick, to: file)
            }
            try writeData(file, Data([0x3b]))
            try file.synchronize()
            try file.close()
            self.file = nil
            previousPixels = nil
            complete = true
        } catch {
            abortLocked()
            throw error
        }
    }

    nonisolated private func flushFirst(nextTick: Int64, to file: FileHandle) throws {
        let first = pending.removeFirst()
        let end = pending.first?.start ?? nextTick
        try write(first.job.result(), ticks: end - first.start, to: file)
    }

    nonisolated private static func tick(_ time: CMTime) throws -> Int64 {
        guard time.isNumeric, time.seconds.isFinite, time.seconds >= 0,
              time.seconds < 9_000_000_000 else { throw EncodingError.invalidTime }
        let rounded = CMTimeConvertScale(time, timescale: 100, method: .roundHalfAwayFromZero)
        guard rounded.isNumeric else { throw EncodingError.invalidTime }
        return rounded.value
    }

    nonisolated private func write(_ packet: GIFFramePacket, ticks: Int64, to file: FileHandle) throws {
        guard ticks > 0 else { throw EncodingError.invalidTime }
        var remaining = ticks
        while remaining > 0 {
            let delay = Int(min(remaining, Int64(UInt16.max)))
            var control = Data([0x21, 0xf9, 4, 4])
            control.append(contentsOf: Self.littleEndian(delay) + [0, 0])
            try writeData(file, control)
            try writeData(file, packet.imageBlock)
            remaining -= Int64(delay)
        }
    }

    nonisolated private func abortLocked() {
        // A call after successful finish must not delete the completed file.
        guard ownsFile && !complete else { return }
        try? file?.close()
        file = nil
        if !pending.isEmpty {
            // ImageIO cannot interrupt a frame already in progress. Skip queued
            // frames and join active ones before the exporter releases its slot.
            jobsCancelled.cancel()
            encodingQueue.sync(flags: .barrier) {}
            pending.removeAll()
        }
        previousPixels = nil
        try? FileManager.default.removeItem(at: url)
        ownsFile = false
    }

    nonisolated fileprivate static func littleEndian(_ value: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
    }
}

/// Set once when an export stops early. Queued frame jobs check it before
/// quantizing. (An NSLock rather than OSAllocatedUnfairLock: that needs
/// macOS 13 and the app supports 12.3.)
private final class GIFJobCancellation: @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var cancelled = false

    nonisolated init() {}

    nonisolated var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    nonisolated func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
}

private final class GIFEncodingJob: @unchecked Sendable {
    private let ready = DispatchGroup()
    nonisolated(unsafe) private var packet: Result<GIFFramePacket, Error>?

    nonisolated init(queue: DispatchQueue, encode: @escaping @Sendable () throws -> GIFFramePacket) {
        ready.enter()
        queue.async {
            self.packet = Result(catching: encode)
            self.ready.leave()
        }
    }

    nonisolated func result() throws -> GIFFramePacket {
        ready.wait()
        return try packet!.get()
    }
}

/// One owned opaque BGRA frame, with no row padding. Comparing owned bytes lets
/// static recordings avoid repeated quantization while the reader reuses buffers.
private struct GIFPixels: Sendable {
    let width: Int
    let height: Int
    var bytes: Data

    nonisolated private init(width: Int, height: Int, bytes: Data) {
        self.width = width; self.height = height; self.bytes = bytes
    }

    /// Compare the locked reader buffer directly against the previous canvas.
    /// Only changed pixels cross the buffer's ownership boundary.
    nonisolated static func update(_ buffer: CVPixelBuffer, previous: inout GIFPixels?) throws
        -> (pixels: GIFPixels, x: Int, y: Int)? {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              (1...65_535).contains(width), (1...65_535).contains(height),
              width * height <= 64 * 1024 * 1024, stride >= width * 4,
              previous.map({ $0.width == width && $0.height == height }) ?? true,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw GIFEncoder.EncodingError.invalidFrame
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw GIFEncoder.EncodingError.invalidFrame }
        let rowBytes = width * 4
        var top = 0, bottom = height - 1, left = 0, right = width - 1
        if let previous {
            previous.bytes.withUnsafeBytes { old in
                let prior = old.baseAddress!
                if stride == rowBytes && bcmp(base, prior, rowBytes * height) == 0 {
                    top = height
                    return
                }
                while top <= bottom && bcmp(base + top * stride, prior + top * rowBytes, rowBytes) == 0 { top += 1 }
                guard top <= bottom else { return }
                while bottom > top && bcmp(base + bottom * stride, prior + bottom * rowBytes, rowBytes) == 0 { bottom -= 1 }
                left = width - 1
                right = 0
                for y in top...bottom {
                    let a = base + y * stride, b = prior + y * rowBytes
                    var x = 0
                    while x < left && memcmp(a + x * 4, b + x * 4, 4) == 0 { x += 1 }
                    left = min(left, x)
                    x = width - 1
                    while x > right && memcmp(a + x * 4, b + x * 4, 4) == 0 { x -= 1 }
                    right = max(right, x)
                    if left == 0 && right == width - 1 { break }
                }
            }
        }
        guard top <= bottom else { return nil }
        let croppedWidth = right - left + 1, croppedHeight = bottom - top + 1
        let croppedStride = croppedWidth * 4
        let region = base + top * stride + left * 4
        var crop = Data(count: croppedStride * croppedHeight)
        crop.withUnsafeMutableBytes { destination in
            for y in 0..<croppedHeight {
                memcpy(destination.baseAddress! + y * croppedStride, region + y * stride, croppedStride)
            }
        }
        let pixels = GIFPixels(width: croppedWidth, height: croppedHeight, bytes: crop)
        if width == croppedWidth && height == croppedHeight {
            previous = pixels
        } else {
            previous!.bytes.withUnsafeMutableBytes { destination in
                let start = destination.baseAddress! + top * rowBytes + left * 4
                for y in 0..<croppedHeight {
                    memcpy(start + y * rowBytes, region + y * stride, croppedStride)
                }
            }
        }
        return (pixels, left, top)
    }

    /// The picture in sRGB. A movie's values taken for that made every GIF
    /// darker than the recording: a gray of 139 was 128.
    nonisolated func image(colors: CGColorSpace?) throws -> CGImage {
        guard let provider = CGDataProvider(data: bytes as CFData),
              let space = colors ?? CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let converted = colors == nil ? image : VideoColor.inSRGB(image) else {
            throw GIFEncoder.EncodingError.invalidFrame
        }
        return converted
    }
}

/// Imports one ImageIO-produced image block, preserving its LZW data and
/// interlace flag and converting a global palette to a per-frame local table.
/// Only our own single-frame ImageIO output is accepted, not arbitrary input GIFs.
private struct GIFFramePacket: Sendable {
    let imageBlock: Data

    nonisolated static func encode(_ pixels: GIFPixels, colors: CGColorSpace?, x: Int, y: Int) throws -> GIFFramePacket {
        try autoreleasepool {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 1, nil) else {
                throw GIFEncoder.EncodingError.encodingFailed
            }
            CGImageDestinationAddImage(destination, try pixels.image(colors: colors), nil)
            guard CGImageDestinationFinalize(destination) else { throw GIFEncoder.EncodingError.encodingFailed }
            return try parse(data as Data, width: pixels.width, height: pixels.height, x: x, y: y)
        }
    }

    nonisolated private static func parse(_ data: Data, width: Int, height: Int, x: Int, y: Int) throws -> GIFFramePacket {
        var cursor = 0
        func take(_ count: Int) throws -> Data {
            guard count >= 0, count <= data.count - cursor else { throw GIFEncoder.EncodingError.encodingFailed }
            defer { cursor += count }
            return data.subdata(in: cursor..<(cursor + count))
        }
        func byte() throws -> UInt8 {
            guard cursor < data.count else { throw GIFEncoder.EncodingError.encodingFailed }
            defer { cursor += 1 }
            return data[cursor]
        }
        func blocks() throws {
            while true {
                let count = Int(try byte())
                if count == 0 { return }
                guard count <= data.count - cursor else { throw GIFEncoder.EncodingError.encodingFailed }
                cursor += count
            }
        }
        let header = try take(13)
        guard [Data("GIF87a".utf8), Data("GIF89a".utf8)].contains(header.prefix(6)),
              Array(header[6..<10]) == GIFEncoder.littleEndian(width) + GIFEncoder.littleEndian(height) else {
            throw GIFEncoder.EncodingError.encodingFailed
        }
        let globalSize = header[10] & 7
        let globalPalette = header[10] & 0x80 != 0 ? try take(3 << (Int(globalSize) + 1)) : Data()
        var image: Data?
        while cursor < data.count {
            switch try byte() {
            case 0x21:
                let label = try byte()
                if label == 0xf9 {
                    let control = try take(6)
                    guard control[0] == 4, control[1] & 1 == 0, control[5] == 0 else {
                        throw GIFEncoder.EncodingError.encodingFailed
                    }
                } else {
                    try blocks()
                }
            case 0x2c:
                guard image == nil else { throw GIFEncoder.EncodingError.encodingFailed }
                var descriptor = try take(9)
                guard descriptor.prefix(4).allSatisfy({ $0 == 0 }),
                      Array(descriptor[4..<8]) == GIFEncoder.littleEndian(width) + GIFEncoder.littleEndian(height) else {
                    throw GIFEncoder.EncodingError.encodingFailed
                }
                let local = descriptor[8] & 0x80 != 0
                let size = local ? descriptor[8] & 7 : globalSize
                let palette = local ? try take(3 << (Int(size) + 1)) : globalPalette
                guard !palette.isEmpty else { throw GIFEncoder.EncodingError.encodingFailed }
                descriptor.replaceSubrange(0..<4, with: GIFEncoder.littleEndian(x) + GIFEncoder.littleEndian(y))
                descriptor[8] = (descriptor[8] & 0x40) | 0x80 | size
                let start = cursor
                let codeSize = try byte()
                guard (2...8).contains(codeSize) else { throw GIFEncoder.EncodingError.encodingFailed }
                try blocks()
                var block = Data([0x2c])
                block.append(descriptor)
                block.append(palette)
                block.append(data.subdata(in: start..<cursor))
                image = block
            case 0x3b:
                guard let image, cursor == data.count else { throw GIFEncoder.EncodingError.encodingFailed }
                return GIFFramePacket(imageBlock: image)
            default:
                throw GIFEncoder.EncodingError.encodingFailed
            }
        }
        throw GIFEncoder.EncodingError.encodingFailed
    }
}
