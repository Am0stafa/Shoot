import AVFoundation

/// What inserted clips change about an export's size.
extension VideoEditorExporter {

    /// Sound tracks the inserted clips add to the export's mix.
    static func insertSoundCount(_ project: VideoProject, pieces: [VideoSpeeds.Piece]) -> Int {
        guard !project.muted else { return 0 }
        let played = Set(pieces.compactMap(\.insertID))
        return project.inserts.filter { $0.kind == .clip && $0.hasAudio && played.contains($0.id) }.count
    }
}

extension VideoExportEncodingPlan.Source {

    /// The recording together with the clips joined to it. Medium and Low
    /// never spend more bits than the footage already has; judged by the
    /// recording alone, a few kilobits of still screen would starve a clip
    /// filmed with a camera.
    ///
    /// A clip whose bitrate says nothing about H.264 (another codec, or a
    /// file imported before macshot read it) makes the whole edit
    /// incomparable: the budget then goes by pixels and no size is promised.
    func joined(with inserts: [VideoInsertSegment], playing pieces: [VideoSpeeds.Piece]) -> Self {
        let clips = Dictionary(inserts.filter { $0.kind == .clip }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var clipSeconds = 0.0, clipBits = 0.0, isKnown = true
        for piece in pieces {
            guard let clip = piece.insertID.flatMap({ clips[$0] }) else { continue }
            // Drawn smaller than it was filmed, it needs less.
            let shrink = min(1, size.width * size.height / max(1, clip.mediaSize.width * clip.mediaSize.height))
            clipSeconds += piece.compositionDuration
            clipBits += clip.mediaBitrate * pow(Double(shrink), 0.75) * piece.compositionDuration
            isKnown = isKnown && clip.mediaBitrate > 0
        }
        let total = VideoSpeeds.totalCompositionDuration(pieces)
        guard clipSeconds > 0, total > 0 else { return self }
        return Self(size: size, averageBitrate: isKnown ? (averageBitrate * (total - clipSeconds) + clipBits) / total : 0,
                    codec: isKnown ? codec : nil, nominalFPS: nominalFPS, minimumFrameDuration: minimumFrameDuration,
                    frameDuration: frameDuration)
    }
}
