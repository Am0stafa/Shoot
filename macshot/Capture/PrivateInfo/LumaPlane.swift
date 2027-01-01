import CoreVideo
import Foundation

/// The brightness of every pixel of a frame, row by row from the top, in
/// memory of its own: a decoder has only so many buffers to lend.
nonisolated final class LumaPlane: @unchecked Sendable {
    let width: Int
    let height: Int
    let bytes: UnsafeMutablePointer<UInt8>

    init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
        bytes = .allocate(capacity: self.width * self.height)
        bytes.initialize(repeating: 0, count: self.width * self.height)
        #if DEBUG
        Self.lock.withLock { Self.living += 1 }
        #endif
    }

    deinit {
        bytes.deallocate()
        #if DEBUG
        Self.lock.withLock { Self.living -= 1 }
        #endif
    }

    #if DEBUG
    /// For tests: how many are in memory. One of a 5K display takes 15 MB.
    static var count: Int { lock.withLock { living } }
    nonisolated(unsafe) private static var living = 0
    private static let lock = NSLock()
    #endif

    /// Copies the first plane of a decoded frame.
    convenience init?(_ pixels: CVPixelBuffer) {
        self.init(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        guard copy(pixels) else { return nil }
    }

    func copy(_ pixels: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard CVPixelBufferIsPlanar(pixels), CVPixelBufferGetPlaneCount(pixels) >= 2,
              CVPixelBufferGetWidthOfPlane(pixels, 0) == width, CVPixelBufferGetHeightOfPlane(pixels, 0) == height,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return false }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        for y in 0..<height { memcpy(bytes + y * width, base + y * stride, width) }
        return true
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
}
