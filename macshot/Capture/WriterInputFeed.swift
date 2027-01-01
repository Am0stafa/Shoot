import AVFoundation

/// Fills a writer's inputs, for the recorder and for exports.
nonisolated extension AVAssetWriterInput {
    #if DEBUG
    /// Test seam: AVFoundation never asks for media.
    nonisolated(unsafe) static var neverAsksForTesting = false
    #endif

    /// Calls `fill` on `queue` whenever this input takes more media, until
    /// `fill` returns true: nothing will follow.
    ///
    /// `requestMediaDataWhenReady` alone should do. But when an input becomes
    /// ready at the very moment that is called, AVFoundation can miss it and
    /// never ask (macOS 27.2: about one file in a thousand, more on a busy
    /// Mac). A take that lacked nothing but its last frame was then given up
    /// as unfinished after 15 seconds. So this looks at the input as well.
    func fillWhenReady(on queue: DispatchQueue, _ fill: @escaping () -> Bool) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        /// While it is being filled, and for good once nothing will follow.
        var isClosed = false
        let look = {
            guard !isClosed else { return }
            isClosed = true
            if fill() { timer.cancel() } else { isClosed = false }
        }
        timer.schedule(deadline: .now() + 0.02, repeating: 0.02, leeway: .milliseconds(5))
        timer.setEventHandler(handler: look)
        timer.resume()
        #if DEBUG
        if Self.neverAsksForTesting { return }
        #endif
        requestMediaDataWhenReady(on: queue, using: look)
    }
}
