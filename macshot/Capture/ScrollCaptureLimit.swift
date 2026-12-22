import CoreGraphics
import Foundation

/// How long a scroll capture may get: the user's Max height, or what a single
/// image can reasonably hold when that is unlimited or higher.
nonisolated struct ScrollCaptureLimit: Equatable {

    /// Pixels along the scroll direction at which the capture ends.
    let length: Int
    /// The user chose this limit. False when it is the memory an image may take.
    let isSetting: Bool

    /// Memory the pixels of one capture may take. Copying and saving it needs
    /// several times that for a moment.
    static let maximumBytes = 1 << 30

    /// - Parameters:
    ///   - setting: Max height from Settings, in pixels; 0 is unlimited.
    ///   - breadth: pixels across the scroll direction.
    init(setting: Int, breadth: Int, maximumBytes: Int = Self.maximumBytes) {
        let memory = maximumBytes / (max(1, breadth) * 4)
        isSetting = setting > 0 && setting <= memory
        length = isSetting ? setting : memory
    }

    /// Close enough to the end to say so: a tenth of the length, and at least two more screens.
    func isClose(at reached: Int, screen: Int) -> Bool {
        reached < length && length - reached <= max(length / 10, min(2 * screen, length / 3))
    }

    func isReached(at reached: Int) -> Bool { reached >= length }
}
