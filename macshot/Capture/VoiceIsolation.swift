import AudioToolbox
import Foundation

/// Takes out what is behind a voice, block after block, for one channel.
nonisolated protocol VoiceFilter: AnyObject {
    /// Frames the output runs behind the input.
    var latency: Int { get }
    /// Swaps a block of samples for what comes out, which is from `latency`
    /// frames earlier.
    func process(_ samples: inout [Float]) throws
}

/// Apple's on-device voice isolation (the AUSoundIsolation unit, macOS 13 and
/// later): keeps a voice and takes out what is behind it. Runs over a file,
/// block after block, for one channel.
nonisolated final class VoiceIsolation: VoiceFilter {
    /// How much of what is behind the voice stays: about a twentieth, 26 dB
    /// down. A voice in complete silence sounds cut out.
    static let share: Float = 95

    enum UnitError: Error { case failed(OSStatus) }

    let latency: Int
    private let unit: AudioUnit
    private let feed: Feed
    private let blockSize: Int
    private var position = 0.0

    /// What the unit pulls its input from.
    private final class Feed {
        var samples: [Float] = []
        var taken = 0
        var ranDry = false
    }

    /// Nil where the system doesn't have the unit.
    /// - Parameter blockSize: Frames `process` is given each time.
    init?(sampleRate: Double, blockSize: Int, share: Float = VoiceIsolation.share) {
        guard #available(macOS 13.0, *) else { return nil }
        var description = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { return nil }
        var instance: AudioUnit?
        guard AudioComponentInstanceNew(component, &instance) == noErr, let unit = instance else { return nil }
        let feed = Feed()
        // The better model where there is one. Both settings count from the
        // start on: changed later, they shift the output in time.
        var isolates = AUValue(kAUSoundIsolationSoundType_Voice)
        if #available(macOS 15.0, *) { isolates = AUValue(kAUSoundIsolationSoundType_HighQualityVoice) }
        let isReady = Self.configure(unit, feed: feed, sampleRate: sampleRate, blockSize: blockSize)
            && AudioUnitSetParameter(unit, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0, isolates, 0) == noErr
            && AudioUnitSetParameter(unit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, share, 0) == noErr
            && AudioUnitInitialize(unit) == noErr
        var delay = Float64(0), size = UInt32(MemoryLayout<Float64>.size)
        guard isReady, AudioUnitGetProperty(unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &delay, &size) == noErr,
              delay.isFinite, (0..<2).contains(delay) else {
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            return nil
        }
        self.unit = unit
        self.feed = feed
        self.blockSize = blockSize
        latency = Int((delay * sampleRate).rounded())
    }

    deinit {
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    private static func configure(_ unit: AudioUnit, feed: Feed, sampleRate: Double, blockSize: Int) -> Bool {
        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var frames = UInt32(blockSize)
        var callback = AURenderCallbackStruct(inputProc: { context, _, _, _, count, list in
            let feed = Unmanaged<Feed>.fromOpaque(context).takeUnretainedValue()
            guard let list, let data = UnsafeMutableAudioBufferListPointer(list)[0].mData else { return kAudio_ParamError }
            let target = data.assumingMemoryBound(to: Float.self)
            let available = min(Int(count), feed.samples.count - feed.taken)
            feed.samples.withUnsafeBufferPointer { samples in
                if available > 0 { target.update(from: samples.baseAddress! + feed.taken, count: available) }
            }
            // Never happens for an effect: it takes as much as it gives.
            if available < Int(count) {
                (target + max(0, available)).update(repeating: 0, count: Int(count) - max(0, available))
                feed.ranDry = true
            }
            feed.taken += max(0, available)
            return noErr
        }, inputProcRefCon: Unmanaged.passUnretained(feed).toOpaque())
        return AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, size) == noErr
            && AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, size) == noErr
            && AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames,
                                    UInt32(MemoryLayout<UInt32>.size)) == noErr
            && AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
                                    UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr
    }

    /// - Parameter samples: `blockSize` of them.
    func process(_ samples: inout [Float]) throws {
        precondition(samples.count == blockSize)
        feed.samples = samples
        feed.taken = 0
        var time = AudioTimeStamp()
        time.mFlags = .sampleTimeValid
        time.mSampleTime = position
        let status = samples.withUnsafeMutableBytes { bytes -> OSStatus in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count),
                                                                               mData: bytes.baseAddress))
            var flags = AudioUnitRenderActionFlags()
            return AudioUnitRender(unit, &flags, &time, 0, UInt32(blockSize), &list)
        }
        guard status == noErr else { throw UnitError.failed(status) }
        guard !feed.ranDry, feed.taken == blockSize else { throw UnitError.failed(kAudioUnitErr_NoConnection) }
        position += Double(blockSize)
    }
}
