import CoreMedia

/// What a movie gives up to fit under a number of bytes: first bitrate, as
/// far as text stays readable, then frames and pixels, because a small sharp
/// picture says more than a large smeared one.
nonisolated struct VideoExportSizePlan: Equatable, Sendable {
    /// What the user asked for, and under how many bytes.
    struct Goal: Equatable, Sendable {
        let limit: Int64
        /// The canvas in pixels.
        let size: CGSize
        let frameDuration: CMTime
        /// Seconds the edit plays.
        let duration: Double
        /// What the sound gets without a limit; 0 without sound.
        let audioBitrate: Int
        let codec: VideoCodec
        /// The part of High's bitrate that keeps this picture readable
        /// (`readableShare`).
        let readableShare: Double
    }

    /// Size of the picture relative to the goal's.
    let scale: Double
    let frameDuration: CMTime
    let videoBitrate: Int
    let audioBitrate: Int
    /// False when there was nothing left to give up but sharpness.
    let isReadable: Bool

    /// Part of the limit the plan aims at. Encoders miss an average bitrate
    /// by a few percent in either direction.
    static let safety = 0.96
    /// Below this part of High's bitrate, H.264 stops following it: the
    /// encoder is at its coarsest and the file comes out larger.
    static let lowestShare = 0.05

    /// In the order they are given up. Frames go by whole multiples, so the
    /// ones that stay are frames the recording has.
    private static let steps: [(longEdge: Double, rate: Double)] = [
        (.infinity, .infinity), (.infinity, 30), (1920, 30), (1280, 30), (1280, 15), (960, 15), (640, 15),
    ]

    /// Nil when the movie is too long for the limit.
    static func make(_ goal: Goal) -> VideoExportSizePlan? {
        let candidates = steps.compactMap { step(longEdge: $0.longEdge, rate: $0.rate, for: goal) }
        if let readable = candidates.first(where: { Double($0.videoBitrate) >= $0.best(for: goal) * goal.readableShare }) {
            return readable.with(bitrate: min(Double(readable.videoBitrate), readable.best(for: goal)))
        }
        guard let last = candidates.last, Double(last.videoBitrate) >= last.best(for: goal) * lowestShare else { return nil }
        return VideoExportSizePlan(scale: last.scale, frameDuration: last.frameDuration, videoBitrate: last.videoBitrate,
                                   audioBitrate: last.audioBitrate, isReadable: false)
    }

    /// The second and last try, after the first came out at `bytes`, over the
    /// limit. Nil when there is nothing left to give up.
    func retry(after bytes: Int64, goal: Goal) -> VideoExportSizePlan? {
        let budget = Double(Self.videoBudget(goal, frameDuration: frameDuration, audioBitrate: audioBitrate))
        let soundAndIndex = Double(goal.limit) * Self.safety - budget
        let spent = Double(bytes) - soundAndIndex
        guard budget > 0, spent > budget, videoBitrate > 0, goal.duration > 0 else { return nil }
        let followed = spent * 8 / goal.duration <= Double(videoBitrate) * 1.15
        let lower = with(bitrate: Double(videoBitrate) * budget / spent * 0.98)
        if followed, Double(lower.videoBitrate) >= best(for: goal) * Self.lowestShare { return lower }
        // The encoder is at its coarsest: only fewer pixels or frames make
        // the file smaller, about as much as they make High's bitrate. In a
        // clip of a few seconds they save less than that (half the frames of
        // noise took from half to all of the bytes) and there is no third
        // try, so this one keeps its distance. When even the fewest pixels
        // seem too many, they get their chance.
        let smaller = Self.steps.compactMap { Self.step(longEdge: $0.longEdge, rate: $0.rate, for: goal) }
            .filter { $0.best(for: goal) < best(for: goal) * 0.99 }
        let fitting = smaller.first { candidate in
            let room = Self.videoBudget(goal, frameDuration: candidate.frameDuration, audioBitrate: candidate.audioBitrate)
            return spent * candidate.best(for: goal) / best(for: goal) <= Double(room) * 0.6
        }
        return (fitting ?? smaller.last).map {
            $0.with(bitrate: min(Double($0.videoBitrate) * (fitting == nil ? 0.65 : 0.8), highest(for: goal)))
        }
    }

    // MARK: Budget

    /// Bytes for the picture: what the sound and the file's index leave.
    private static func videoBudget(_ goal: Goal, frameDuration: CMTime, audioBitrate: Int) -> Int64 {
        let frames = goal.duration / max(frameDuration.seconds, 0.001)
        let packets = audioBitrate > 0 ? goal.duration * 48_000 / 1024 : 0
        let index = 16_384 + frames * 16 + packets * 8
        return Int64(Double(goal.limit) * safety - Double(audioBitrate) / 8 * goal.duration - index)
    }

    /// One step of the ladder with the bitrate the limit leaves it, which
    /// may be too little (even negative).
    private static func step(longEdge: Double, rate: Double, for goal: Goal) -> VideoExportSizePlan? {
        let long = Double(max(goal.size.width, goal.size.height))
        guard long > 0, long.isFinite, goal.duration > 0, goal.duration.isFinite, goal.frameDuration.isNumeric,
              goal.frameDuration.seconds > 0 else { return nil }
        let repeats = rate.isFinite ? max(1, Int((1 / goal.frameDuration.seconds / rate - 0.01).rounded(.up))) : 1
        let frameDuration = CMTimeMultiply(goal.frameDuration, multiplier: Int32(min(repeats, 1000)))
        let total = Double(goal.limit) * safety * 8 / goal.duration
        // The sound gives way last: at most an eighth of the file, and never
        // under 64 kbit/s, where voices start to sound like a phone call.
        let audio = goal.audioBitrate <= 0 ? 0
            : [goal.audioBitrate, 128_000, 96_000, 64_000].filter { $0 <= goal.audioBitrate && Double($0) <= total / 8 }.max()
                ?? min(goal.audioBitrate, 64_000)
        let bytes = videoBudget(goal, frameDuration: frameDuration, audioBitrate: audio)
        return VideoExportSizePlan(scale: min(1, longEdge / long), frameDuration: frameDuration,
                                   videoBitrate: Int(max(0, min(Double(bytes) * 8 / goal.duration, 1e9))),
                                   audioBitrate: audio, isReadable: true)
    }

    /// How the encoder keeps to the plan.
    func encodingPlan(for goal: Goal) -> VideoExportEncodingPlan {
        let (width, height) = VideoEncodingSettings.evenDimensions(width: goal.size.width * scale, height: goal.size.height * scale)
        return .limited(width: width, height: height, frameDuration: frameDuration, bitrate: videoBitrate, codec: goal.codec)
    }

    /// High's bitrate for the picture this plan leaves.
    private func best(for goal: Goal) -> Double { Self.best(for: goal, scale: scale, frameDuration: frameDuration) }
    /// High's bitrate for the whole picture: what no limit makes a file exceed.
    private func highest(for goal: Goal) -> Double { Self.best(for: goal, scale: 1, frameDuration: goal.frameDuration) }

    private static func best(for goal: Goal, scale: Double, frameDuration: CMTime) -> Double {
        let (width, height) = VideoEncodingSettings.evenDimensions(width: goal.size.width * scale, height: goal.size.height * scale)
        return VideoExportEncodingPlan.bestBitrate(width: width, height: height, fps: 1 / frameDuration.seconds, codec: goal.codec)
    }

    private func with(bitrate: Double) -> VideoExportSizePlan {
        VideoExportSizePlan(scale: scale, frameDuration: frameDuration, videoBitrate: Int(bitrate.rounded()),
                            audioBitrate: audioBitrate, isReadable: isReadable)
    }

    // MARK: How much a picture needs

    /// The part of High's bitrate that keeps a source readable, from how much
    /// of its own encoder's bitrate it used.
    ///
    /// Measured on 1080p takes: scrolling text needs a fifth (37 dB, below
    /// that letters smear), a still screen with typing a sixteenth (43 dB).
    /// The recorder's encoder spends its whole bitrate only on a picture that
    /// keeps changing, so a take tells which one it is. A file from elsewhere
    /// was compressed by someone who chose a bitrate for it: half of that.
    static func readableShare(source: VideoExportEncodingPlan.Source?, isTake: Bool) -> Double {
        let busiest = 0.2
        guard let source, source.averageBitrate.isFinite, source.averageBitrate > 0,
              source.size.width >= 2, source.size.height >= 2, source.size.width.isFinite, source.size.height.isFinite else { return busiest }
        let codec: VideoCodec
        switch source.codec {
        case kCMVideoCodecType_H264: codec = .h264
        case kCMVideoCodecType_HEVC: codec = .hevc
        default: return busiest
        }
        let cadence = VideoFrameCadence.isUsable(source.frameDuration) ? source.frameDuration.seconds : source.minimumFrameDuration
        let fps = cadence.isFinite && cadence > 0 ? 1 / cadence : 30
        let width = Int(source.size.width), height = Int(source.size.height)
        let share: Double
        if isTake {
            let recorder = VideoEncodingSettings.bitrate(width: width, height: height, fps: Int(fps.rounded()), codec: codec, quality: .high)
            share = 0.02 + 0.3 * source.averageBitrate / Double(max(recorder, 1))
        } else {
            share = 0.5 * source.averageBitrate / VideoExportEncodingPlan.bestBitrate(width: width, height: height, fps: fps, codec: codec)
        }
        return min(busiest, max(lowestShare, share))
    }
}
