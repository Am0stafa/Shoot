import AVFoundation
import MediaToolbox

/// Runs the exports' peak limiter over everything the preview plays, so a mix
/// that is too loud sounds in the editor the way it will in the file (5 ms
/// late, which nobody hears).
///
/// Players take a processing tap for their whole mix from macOS 27 on. Before
/// that the preview plays without it: the output device then cuts off what
/// exceeds full scale.
nonisolated enum VideoPreviewLimiter {
    /// What a tap keeps between two callbacks. Prepared and used on the
    /// player's audio threads, never at the same time.
    private final class State {
        var limiter: PeakLimiter?
        var channels = 0
        /// Distance between a channel's samples, 0 when each has a buffer.
        var interleaved = false
    }

    /// A tap for one player item. An item keeps its own while its volumes
    /// change: giving it another one interrupts the sound for a moment.
    static func makeTap() -> MTAudioProcessingTap? {
        guard #available(macOS 27.0, *) else { return nil }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(State()).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                let format = format.pointee
                let float = format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 32
                    && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
                let state = VideoPreviewLimiter.state(of: tap)
                state.channels = Int(format.mChannelsPerFrame)
                state.interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
                // Anything but plain stereo or mono plays as it is.
                state.limiter = float && (1...2).contains(state.channels)
                    ? PeakLimiter(channels: state.channels, sampleRate: format.mSampleRate) : nil
            },
            unprepare: { tap in VideoPreviewLimiter.state(of: tap).limiter = nil },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let state = VideoPreviewLimiter.state(of: tap)
                guard let limiter = state.limiter else { return }
                // Nothing from before a seek may follow it.
                if flagsOut.pointee & kMTAudioProcessingTapFlag_StartOfStream != 0 { limiter.reset() }
                let list = UnsafeMutableAudioBufferListPointer(buffers)
                guard let left = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
                if state.interleaved {
                    limiter.process(left, state.channels == 2 ? left + 1 : nil, stride: state.channels, frames: framesOut.pointee)
                } else {
                    let right = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil
                    limiter.process(left, right, stride: 1, frames: framesOut.pointee)
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr else {
            // `init` never ran, so nothing else gives the state back.
            if let info = callbacks.clientInfo { Unmanaged<State>.fromOpaque(info).release() }
            return nil
        }
        return tap
    }

    private static func state(of tap: MTAudioProcessingTap) -> State {
        Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    /// `mix` with the limiter over all of it.
    static func limit(_ mix: AVAudioMix?, with tap: MTAudioProcessingTap?) -> AVAudioMix? {
        guard let tap else { return mix }
        let whole = AVMutableAudioMixInputParameters()
        // No track of its own: the mix of all of them.
        whole.trackID = kCMPersistentTrackID_Invalid
        whole.audioTapProcessor = tap
        let limited = AVMutableAudioMix()
        limited.inputParameters = (mix?.inputParameters ?? []) + [whole]
        return limited
    }
}
