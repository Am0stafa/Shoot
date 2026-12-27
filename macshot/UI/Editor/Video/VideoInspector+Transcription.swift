import AppKit

/// Making captions of speech, in the Captions panel: the language, how far it
/// is, and the words as they come.
extension VideoInspectorView {

    /// What decides which rows the Captions panel has.
    struct CaptionRows: Equatable {
        var hasCaptions: Bool
        var isRunning: Bool
        /// The list is there: for the captions, or for what was heard so far.
        var hasList: Bool
        var audio: CaptionTranscription.Audio
        var language: Locale?
        var engine: SpeechEngine?
        var languages: Int
    }

    var captionRows: CaptionRows {
        let transcription = document.transcription, hasCaptions = !document.project.captions.isEmpty
        return CaptionRows(hasCaptions: hasCaptions, isRunning: transcription.progress != nil,
                           hasList: hasCaptions || heardSoFar?.isEmpty == false, audio: transcription.audio, language: transcription.language,
                           engine: transcription.engine, languages: transcription.support?.all.count ?? 0)
    }

    /// What was heard so far, or until then the captions it is going to replace;
    /// nil when nothing is being recognized.
    var heardSoFar: [VideoCaptionSegment]? {
        document.transcription.progress.map { $0.captions.isEmpty ? document.project.captions : $0.captions }
    }

    /// Has the panel follow what is going on, and finds out about the languages.
    func followTranscription() {
        let transcription = document.transcription
        transcription.onChange = { [weak self] in self?.refreshLiveValues() }
        guard transcription.support == nil, document.audioTrackCount > 0 || hasVoiceover else { return }
        Task { [document] in await document.transcription.findSupport() }
    }

    var hasVoiceover: Bool { document.project.audioClips.contains { $0.kind == .voiceover } }

    /// How far it is, with a way to stop it.
    func addTranscriptionProgress() {
        let row = CaptionProgressRow { [weak self] in self?.controller?.cancelCaptions() }
        let show = { [weak self, weak row] in
            guard let progress = self?.document.transcription.progress else { return }
            row?.show(progress)
        }
        show()
        refreshers.append(show)
        add(row)
    }

    /// Whose words get captions, in a recording that keeps what was spoken and what
    /// the Mac played apart.
    func addSpeechAudio() {
        guard document.audioTrackCount > 1 else { return }
        let transcription = document.transcription
        let choices: [(audio: CaptionTranscription.Audio, name: String)] = [(.all, L("All")), (.microphone, L("Microphone")), (.system, L("System audio"))]
        let row = InspectorPopupRow(title: L("Audio"), options: choices.map(\.name),
                                    selected: choices.firstIndex { $0.audio == transcription.audio } ?? 0) { [weak self] index in
            self?.document.transcription.audio = choices[index].audio
        }
        row.popupButton.setAccessibilityLabel(L("Audio"))
        add(row)
    }

    /// The language that is spoken, and what macOS needs for it.
    func addSpeechLanguage() {
        let transcription = document.transcription, support = transcription.support
        let system = support?.engines(for: SpeechSupport.systemLanguage).first?.locale ?? SpeechSupport.systemLanguage
        var languages = support?.all ?? []
        // It can have been picked on another Mac.
        if let chosen = transcription.language, !languages.contains(where: { SpeechSupport.isSame($0, chosen) }) { languages.append(chosen) }
        let choices = languages.map { (locale: $0, name: CaptionTranscription.name(of: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let row = InspectorPopupRow(title: L("Language"),
                                    options: [String(format: L("System: %@"), CaptionTranscription.name(of: system))] + choices.map(\.name),
                                    selected: transcription.language.flatMap { chosen in
                                        choices.firstIndex { SpeechSupport.isSame($0.locale, chosen) }
                                    }.map { $0 + 1 } ?? 0) { [weak self] index in
            self?.document.transcription.language = index == 0 ? nil : choices[index - 1].locale
        }
        row.popupButton.setAccessibilityLabel(L("Language"))
        add(row)
        guard let engine = transcription.engine, engine.needsModel else { return }
        add(note(String(format: L("macOS first downloads the speech model for %@ from Apple."), CaptionTranscription.name(of: engine.locale)),
                 symbol: "arrow.down.circle"))
    }
}

/// What is being done, how far it is, and Cancel.
final class CaptionProgressRow: NSStackView {
    private let title = VideoEditorStyle.label("", size: 12)
    private let share = VideoEditorStyle.label("", size: 11, color: VideoEditorStyle.textSecondary)
    private let bar = NSProgressIndicator()
    private let onCancel: () -> Void

    init(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        orientation = .vertical
        alignment = .leading
        spacing = 8
        share.font = VideoEditorStyle.mono(11, .regular)
        share.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 1
        bar.isIndeterminate = false
        let cancel = VideoPillButton(title: L("Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.heightAnchor.constraint(equalToConstant: 24).isActive = true
        cancel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // The title has a line to itself: in most languages it needs all of it.
        for views in [[title], [bar, share, cancel]] {
            let row = NSStackView(views: views)
            row.spacing = 8
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ progress: CaptionTranscription.Progress) {
        title.stringValue = progress.stage == .downloading ? L("Downloading the speech model…") : L("Transcribing…")
        // Until something is known, it only shows that something goes on.
        let isKnown = progress.share > 0
        share.stringValue = isKnown ? "\(Int((min(1, progress.share) * 100).rounded(.down)))%" : ""
        bar.isIndeterminate = !isKnown
        if isKnown { bar.stopAnimation(nil); bar.doubleValue = progress.share } else { bar.startAnimation(nil) }
        bar.setAccessibilityLabel(title.stringValue)
    }

    @objc private func cancel(_ sender: Any) { onCancel() }
}
