import AVFoundation
import XCTest

/// From speech to captions, with a stand-in for the recognizer.
@MainActor
final class CaptionTranscriptionTests: XCTestCase {
    private typealias Word = CaptionTimeline.Word
    private var directory: URL!
    private let speech = StubSpeech()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: CaptionTranscription.languageKey)
        UserDefaults.standard.removeObject(forKey: CaptionTranscription.audioKey)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    /// A take of silence: what is said in it is up to the stand-in.
    private func open(seconds: Double = 12, microphone: Bool = true, system: Bool = false) async throws -> VideoEditorDocument {
        let take = try await StudioAudioFixture.take(in: directory, seconds: seconds, fps: 10, microphone: microphone ? { _ in 0 } : nil,
                                                     system: system ? { _ in 0 } : nil)
        let document = try await StudioAudioFixture.document(for: take, in: directory)
        document.transcription = CaptionTranscription(document: document, speech: speech)
        document.transcription.language = Locale(identifier: "en_US")
        addTeardownBlock { @MainActor in document.saveNow(synchronously: true) }
        return document
    }

    private func recording(_ document: VideoEditorDocument, track: Int = 0) -> String {
        document.source.mediaURL.lastPathComponent + (track == 0 ? "" : "#\(track)")
    }

    private func texts(_ document: VideoEditorDocument) -> [String] { document.project.captions.map(\.text) }

    /// Adds a voice-over in which `words` are said, with times in its file.
    private func addVoiceover(_ words: [Word], at start: Double, seconds: Double, skipping head: Double = 0, to document: VideoEditorDocument) throws {
        let name = try StudioAudioFixture.write({ _ in 0 }, seconds: head + seconds, as: "wav", to: document)
        speech.say(words, in: name)
        document.edit([.render, .timing]) {
            $0.audioClips.append(VideoAudioClip(kind: .voiceover, fileName: name, displayName: "Voice-over", startTime: start, duration: seconds,
                                                mediaStart: head, mediaDuration: head + seconds))
        }
    }

    // MARK: The recording

    func testCaptionsOfARecording() async throws {
        let document = try await open()
        speech.say(Word.spoken("Welcome to the show. Here is what we made.", from: 1), in: recording(document))
        document.edit([.render, .segments]) { $0.captions = [VideoCaptionSegment(startTime: 0, endTime: 1, text: "Old")]; $0.look.captions.show = false }

        let count = try await document.transcription.generate()
        XCTAssertEqual(count, 2)
        XCTAssertEqual(texts(document), ["Welcome to the show.", "Here is what we made."])
        XCTAssertEqual(document.project.captions[0].startTime, 1, accuracy: 0.001)
        for (word, time) in zip(document.project.captions[1].words, [2.6, 3, 3.4, 3.8, 4.2]) { XCTAssertEqual(word.start.source, time, accuracy: 0.001) }
        XCTAssertTrue(document.project.look.captions.show)
        XCTAssertEqual(speech.asked, ["transcriber en_US \(recording(document))"])
        XCTAssertNil(document.transcription.progress)

        document.undo()
        XCTAssertEqual(texts(document), ["Old"], "one step")
        XCTAssertFalse(document.project.look.captions.show)
    }

    /// The microphone was on, but only others spoke: a talk that was watched.
    func testNobodySpokeIntoTheMicrophone() async throws {
        let document = try await open(system: true)
        speech.say(Word.spoken("Welcome to this talk.", from: 2), in: recording(document, track: 1))
        var count = try await document.transcription.generate()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(texts(document), ["Welcome to this talk."])
        XCTAssertEqual(speech.asked, ["transcriber en_US \(recording(document))", "transcriber en_US \(recording(document, track: 1))"])
        // With that sound turned off nobody speaks in the video.
        document.undo()
        document.edit([.render]) { $0.audio.systemVolume = 0 }
        count = try await document.transcription.generate()
        XCTAssertEqual(count, 0)
    }

    func testNothingSaidChangesNothing() async throws {
        let document = try await open()
        document.edit([.render, .segments]) { $0.captions = [VideoCaptionSegment(startTime: 0, endTime: 1, text: "Old")] }
        let revision = document.revision
        let count = try await document.transcription.generate()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(texts(document), ["Old"])
        XCTAssertEqual(document.revision, revision)
    }

    func testWordsAppearAsTheyAreHeard() async throws {
        let document = try await open(), transcription = document.transcription
        speech.say(Word.spoken("One two three four five six seven eight nine ten", from: 0), in: recording(document))
        var shares: [Double] = [], shown: [String] = []
        transcription.onChange = {
            guard let progress = transcription.progress else { return }
            XCTAssertEqual(progress.stage, .listening)
            shares.append(progress.share)
            shown.append(progress.captions.map(\.text).joined(separator: " "))
            XCTAssertEqual(document.project.captions.count, 0, "nothing is there before it is done")
        }
        _ = try await transcription.generate()
        XCTAssertEqual(shares, shares.sorted())
        XCTAssertEqual(shown.first, "")
        XCTAssertTrue(shown.contains("One"), "\(shown)")
        XCTAssertGreaterThan(Set(shown).count, 4)
        for (earlier, later) in zip(shown, shown.dropFirst()) { XCTAssertTrue(later.hasPrefix(earlier), "\(earlier) | \(later)") }
        XCTAssertNil(transcription.progress)
    }

    func testCancellingLeavesEverythingAsItWas() async throws {
        let document = try await open(), transcription = document.transcription
        speech.say(Word.spoken("Never to be seen", from: 0), in: recording(document))
        speech.isHeld = true
        let revision = document.revision
        let task = Task { try await transcription.generate() }
        try await wait { transcription.progress?.captions.isEmpty == false }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertNil(transcription.progress)
        XCTAssertEqual(document.project.captions.count, 0)
        XCTAssertEqual(document.revision, revision)
        // And it can be done again.
        speech.isHeld = false
        let count = try await transcription.generate()
        XCTAssertEqual(count, 1)
    }

    // MARK: A call

    func testACallIsCaptionedOnBothSides() async throws {
        let document = try await open(system: true)
        speech.say(Word.spoken("How are you?", from: 0.5) + Word.spoken("Good, thanks.", from: 5), in: recording(document))
        // The first answer comes while the question is still shown.
        speech.say(Word.spoken("Fine, and you?", from: 1.8) + Word.spoken("Shall we start?", from: 8), in: recording(document, track: 1))
        let count = try await document.transcription.generate()
        XCTAssertEqual(count, 4)
        XCTAssertEqual(texts(document), ["How are you?", "Fine, and you?", "Good, thanks.", "Shall we start?"])
        let captions = document.project.captions
        for (caption, start) in zip(captions, [0.5, 1.8, 5, 8]) { XCTAssertEqual(caption.startTime, start, accuracy: 0.001) }
        XCTAssertEqual(captions[0].endTime, 1.8, accuracy: 0.001, "it makes room")
        XCTAssertEqual(captions[1].endTime, 3.3, accuracy: 0.001)
        document.undo()
        XCTAssertEqual(document.project.captions.count, 0, "one step")
    }

    /// The microphone hears the film too, and gets a word of it wrong.
    func testWhatALoudspeakerPlaysIsThereOnce() async throws {
        let document = try await open(system: true)
        let film = Word.spoken("Here comes the train.", from: 1) + Word.spoken("It is late again.", from: 4)
        var heard = film.map { Word(text: $0.text, start: $0.start + 0.1, end: $0.end + 0.1) }
        heard[3].text = "rain."
        speech.say(heard + Word.spoken("As always.", from: 7), in: recording(document))
        speech.say(film, in: recording(document, track: 1))
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["Here comes the train.", "It is late again.", "As always."])
    }

    func testOnlyTheMicrophoneOrOnlyTheMac() async throws {
        let document = try await open(system: true), tracks = [recording(document), recording(document, track: 1)]
        speech.say(Word.spoken("What a song.", from: 6), in: tracks[0])
        speech.say(Word.spoken("Row, row, row your boat.", from: 1), in: tracks[1])
        let choices: [(audio: CaptionTranscription.Audio, texts: [String], heard: [String])] = [
            (.all, ["Row, row, row your boat.", "What a song."], tracks), (.microphone, ["What a song."], [tracks[0]]),
            (.system, ["Row, row, row your boat."], [tracks[1]]),
        ]
        for (audio, texts, heard) in choices {
            // One that has heard nothing yet.
            document.transcription = CaptionTranscription(document: document, speech: speech)
            document.transcription.audio = audio
            let before = speech.asked.count
            _ = try await document.transcription.generate()
            XCTAssertEqual(self.texts(document), texts, "\(audio)")
            XCTAssertEqual(speech.asked.dropFirst(before).map { $0.replacingOccurrences(of: "transcriber en_US ", with: "") }, heard, "\(audio)")
            // Nobody is cut off by Remove Pauses, whoever gets captions.
            let words = try await document.transcription.recording().words
            XCTAssertEqual(words.count, 8, "\(audio)")
        }
        // A recording with a single sound has nothing to choose from.
        let single = try await open()
        speech.say(Word.spoken("Only me.", from: 0), in: recording(single))
        XCTAssertEqual(single.transcription.audio, .system)
        _ = try await single.transcription.generate()
        XCTAssertEqual(texts(single), ["Only me."])
    }

    func testChoiceOfSoundsIsRemembered() async throws {
        let document = try await open(), key = "captionAudio"
        XCTAssertEqual(document.transcription.audio, .all)
        document.transcription.audio = .system
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "system")
        XCTAssertEqual(CaptionTranscription(document: document, speech: speech).audio, .system)
        XCTAssertTrue(SettingsPortability.isPortable(key))
        for nonsense in ["speakers", 3, ["all"]] as [Any] {
            UserDefaults.standard.set(nonsense, forKey: key)
            XCTAssertEqual(document.transcription.audio, .all, "\(nonsense)")
        }
    }

    /// Most of the time a Mac makes no sound of its own.
    func testSilentSoundIsNotListenedTo() async throws {
        let document = try await open(system: true), transcription = document.transcription
        speech.say(Word.spoken("Nobody else is here.", from: 1), in: recording(document))
        var shares: [Double] = []
        transcription.onChange = { if let progress = transcription.progress { shares.append(progress.share) } }
        _ = try await transcription.generate()
        XCTAssertEqual(texts(document), ["Nobody else is here."])
        XCTAssertEqual(speech.asked, ["transcriber en_US \(recording(document))"])
        XCTAssertEqual(shares, shares.sorted())
        XCTAssertEqual(shares.last, 1, "it isn't waited for: \(shares)")
    }

    func testSoundThatIsTurnedDownIsNotListenedTo() async throws {
        let document = try await open(system: true), transcription = document.transcription
        speech.say(Word.spoken("Me.", from: 1), in: recording(document))
        speech.say(Word.spoken("Somebody else.", from: 4), in: recording(document, track: 1))
        document.edit([.render]) { $0.audio.systemVolume = 0 }
        _ = try await transcription.generate()
        XCTAssertEqual(texts(document), ["Me."])
        XCTAssertEqual(speech.asked, ["transcriber en_US \(recording(document))"])
        document.edit([.render]) { $0.audio.systemVolume = 1; $0.audio.microphoneVolume = 0 }
        _ = try await transcription.generate()
        XCTAssertEqual(texts(document), ["Somebody else."])
        // Without any sound the video still wants its captions.
        document.edit([.render]) { $0.audio.systemVolume = 0 }
        _ = try await transcription.generate()
        XCTAssertEqual(texts(document), ["Me.", "Somebody else."])
        document.edit([.render]) { $0.audio.systemVolume = 1; $0.audio.microphoneVolume = 1; $0.muted = true }
        _ = try await transcription.generate()
        XCTAssertEqual(texts(document), ["Me.", "Somebody else."])
    }

    func testProgressCoversBothSides() async throws {
        let document = try await open(system: true), transcription = document.transcription
        speech.say(Word.spoken("One two three four five six seven eight", from: 0), in: recording(document))
        speech.say(Word.spoken("nine ten eleven twelve", from: 5), in: recording(document, track: 1))
        var shown: [(share: Double, words: Int)] = []
        transcription.onChange = {
            guard let progress = transcription.progress else { return }
            shown.append((progress.share, progress.captions.reduce(0) { $0 + $1.words.count }))
        }
        _ = try await transcription.generate()
        XCTAssertEqual(shown.map(\.share), shown.map(\.share).sorted())
        XCTAssertEqual(shown.map(\.words), shown.map(\.words).sorted(), "what was heard stays")
        XCTAssertEqual(try XCTUnwrap(shown.first { $0.words == 8 }).share, 0.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(shown.first { $0.words == 9 }).share, 0.625, accuracy: 0.001, "the other half")
        XCTAssertEqual(shown.last?.share, 1)
        XCTAssertEqual(shown.last?.words, 12)
    }

    func testVoiceoverSpeaksOverACall() async throws {
        let document = try await open(system: true)
        speech.say(Word.spoken("Can you hear me?", from: 0), in: recording(document))
        speech.say(Word.spoken("Yes, I can.", from: 2) + Word.spoken("Nobody hears this.", from: 5) + Word.spoken("Goodbye.", from: 10), in: recording(document, track: 1))
        try addVoiceover(Word.spoken("Here they talk about the weather.", from: 0), at: 4.5, seconds: 3, to: document)
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["Can you hear me?", "Yes, I can.", "Here they talk about the weather.", "Goodbye."])
    }

    // MARK: Models

    private func needModels(for language: String, dictationInstalled: Bool = false) {
        let locale = [Locale(identifier: language)]
        speech.languages = SpeechSupport(transcriber: .init(known: locale), dictation: .init(known: locale, installed: dictationInstalled ? locale : []))
    }

    func testModelIsDownloadedWhenCaptionsAreAskedForAndNotBefore() async throws {
        let document = try await open(), transcription = document.transcription, italian = Locale(identifier: "it_IT")
        transcription.language = italian
        speech.say(Word.spoken("Ciao a tutti.", from: 0), in: recording(document))
        speech.fail(.classic, with: VideoCaptionTranscriber.TranscriptionError.unavailable)
        needModels(for: "it_IT")
        await transcription.findSupport()
        XCTAssertEqual(transcription.engine, SpeechEngine(kind: .transcriber, locale: italian, needsModel: true))
        // Removing pauses says what to do instead of downloading by itself.
        do { _ = try await transcription.recording(); XCTFail("no model") } catch {
            guard case CaptionTranscriptionError.needsModel = error else { return XCTFail("\(error)") }
            XCTAssertTrue(error.localizedDescription.contains(CaptionTranscription.name(of: italian)), error.localizedDescription)
        }
        XCTAssertFalse(speech.asked.contains { $0.hasPrefix("install") }, "\(speech.asked)")

        var stages: [CaptionTranscription.Progress.Stage] = []
        transcription.onChange = { if let stage = transcription.progress?.stage, stages.last != stage { stages.append(stage) } }
        let count = try await transcription.generate()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(stages, [.listening, .downloading, .listening])
        XCTAssertEqual(speech.asked.filter { !$0.hasPrefix("classic") }, ["install transcriber it_IT", "transcriber it_IT \(recording(document))"])
        XCTAssertEqual(transcription.engine?.needsModel, false, "the panel no longer announces a download")
        // Now that it is here, pauses are found with it.
        let words = try await transcription.recording().words
        XCTAssertEqual(words.count, 3)
    }

    func testDownloadCanBeCancelled() async throws {
        let document = try await open(), transcription = document.transcription
        transcription.language = Locale(identifier: "it_IT")
        needModels(for: "it_IT")
        speech.isHeld = true
        let task = Task { try await transcription.generate() }
        try await wait { transcription.progress?.stage == .downloading && transcription.progress?.share == 0.25 }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertNil(transcription.progress)
        XCTAssertEqual(speech.asked, ["install transcriber it_IT"], "nothing else is tried")
    }

    func testFailedDownloadFallsBackToARecognizerThatIsHere() async throws {
        let document = try await open(), transcription = document.transcription
        transcription.language = Locale(identifier: "it_IT")
        speech.say(Word.spoken("Ciao a tutti.", from: 0), in: recording(document))
        speech.failDownloads(with: URLError(.notConnectedToInternet))
        needModels(for: "it_IT", dictationInstalled: true)
        let count = try await transcription.generate()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(speech.asked, ["install transcriber it_IT", "dictation it_IT \(recording(document))"])

        // Without one, the download is what the user hears about.
        needModels(for: "it_IT")
        speech.fail(.classic, with: VideoCaptionTranscriber.TranscriptionError.unavailable)
        do { _ = try await transcription.generate(); XCTFail("nothing works") } catch {
            guard case CaptionTranscriptionError.download = error else { return XCTFail("\(error)") }
            XCTAssertTrue(error.localizedDescription.contains(URLError(.notConnectedToInternet).localizedDescription))
        }
        XCTAssertEqual(texts(document), ["Ciao a tutti."])
    }

    func testRecognizerThatFailsMakesWayForTheNext() async throws {
        let document = try await open()
        speech.say(Word.spoken("Still here.", from: 0), in: recording(document))
        speech.fail(.transcriber, with: CocoaError(.featureUnsupported))
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["Still here."])
        speech.fail(.dictation, with: CocoaError(.fileReadUnknown))
        speech.fail(.classic, with: VideoCaptionTranscriber.TranscriptionError.notAuthorized)
        document.transcription = CaptionTranscription(document: document, speech: speech)
        do { _ = try await document.transcription.generate(); XCTFail("nothing works") } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .featureUnsupported, "the best one's reason")
        }
    }

    /// No other recognizer hears a sound that can't be read, and none should ask
    /// for a permission to find that out.
    func testUnreadableSoundIsReportedAtOnce() async throws {
        let document = try await open()
        speech.fail(.transcriber, with: SpeechSoundError.unreadable)
        do { _ = try await document.transcription.generate(); XCTFail("unreadable") } catch {
            guard case SpeechSoundError.unreadable = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(speech.asked, ["transcriber en_US \(recording(document))"])
        XCTAssertNil(document.transcription.progress)
    }

    func testLanguageIsRemembered() async throws {
        let document = try await open(), key = "captionLanguage"
        document.transcription.language = nil
        XCTAssertNil(UserDefaults.standard.object(forKey: key), "the Mac's own")
        document.transcription.language = Locale(identifier: "ar_SA")
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "ar_SA")
        XCTAssertEqual(CaptionTranscription(document: document, speech: speech).language, Locale(identifier: "ar_SA"))
        // It goes along with the other settings, and nonsense in them is no language.
        XCTAssertTrue(SettingsPortability.isPortable(key))
        UserDefaults.standard.set("", forKey: key)
        XCTAssertNil(document.transcription.language)
        UserDefaults.standard.set(["en"], forKey: key)
        XCTAssertNil(document.transcription.language)
    }

    // MARK: Pauses

    func testPausesUseWhatWasHeardForTheCaptions() async throws {
        let document = try await open(), transcription = document.transcription
        speech.say(Word.spoken("Um so this is it.", from: 0), in: recording(document))
        _ = try await transcription.generate()
        let heard = try await transcription.recording()
        XCTAssertEqual(heard.words.map(\.text), ["Um", "so", "this", "is", "it."])
        XCTAssertEqual(heard.language, "en_US")
        XCTAssertEqual(speech.asked.count, 1, "once is enough: \(speech.asked)")
        _ = try await transcription.generate()
        XCTAssertEqual(speech.asked.count, 1)
        // Another language is heard anew.
        speech.languages.transcriber.known.append(Locale(identifier: "ar_SA"))
        speech.languages.transcriber.installed.append(Locale(identifier: "ar_SA"))
        transcription.language = Locale(identifier: "ar_SA")
        _ = try await transcription.recording()
        XCTAssertEqual(speech.asked.last, "transcriber ar_SA \(recording(document))")
    }

    func testPausesHearTheOthersInACallToo() async throws {
        let document = try await open(system: true), transcription = document.transcription
        speech.say(Word.spoken("How are you?", from: 0), in: recording(document))
        // Without this, everything the other one says would be cut out.
        speech.say(Word.spoken("Fine, thank you.", from: 3), in: recording(document, track: 1))
        let words = try await transcription.recording().words
        XCTAssertEqual(words.map(\.text), ["How", "are", "you?", "Fine,", "thank", "you."])
        let cuts = PauseTrimmer.cutRanges(words: words, trimStart: 0, trimEnd: 12)
        XCTAssertEqual(cuts.count, 2, "between them, and at the end")
        XCTAssertEqual(cuts[0].1, 2.85, accuracy: 0.001)
        XCTAssertEqual(cuts[1].0, 4.35, accuracy: 0.001)

        // A Mac that makes no sound isn't listened to.
        let quiet = try await open(system: true)
        speech.say(Word.spoken("Just me.", from: 0), in: recording(quiet))
        _ = try await quiet.transcription.recording()
        XCTAssertFalse(speech.asked.contains { $0.hasSuffix(recording(quiet, track: 1)) })
    }

    func testPartNobodyRecognizedIsTriedAgainForCaptions() async throws {
        let document = try await open(), transcription = document.transcription
        speech.say(Word.spoken("Half of it.", from: 0), in: recording(document), unrecognized: [(5, 12)])
        let heard = try await transcription.recording()
        XCTAssertEqual(heard.unrecognized.map(\.0), [5])
        _ = try await transcription.recording()
        XCTAssertEqual(speech.asked.count, 1)
        _ = try await transcription.generate()
        XCTAssertEqual(speech.asked.count, 2)
    }

    // MARK: Voice-overs

    private func card(at time: Double, for seconds: Double) -> VideoInsertSegment {
        var card = VideoInsertSegment.Card()
        card.title = "card"
        return VideoInsertSegment(kind: .card, atTime: time, duration: seconds, card: card)
    }

    /// A voice-over runs in real time over cuts, speed and freezes, and its
    /// captions have to be there when it says them, in the finished video.
    func testVoiceoverIsCaptionedWhereItIsHeard() async throws {
        let edits: [(name: String, edit: (VideoProject) -> Void)] = [
            ("nothing", { _ in }),
            ("a trimmed start", { $0.trimStart = 1.5 }),
            ("a cut", { $0.cuts = [VideoCutSegment(startTime: 3, endTime: 5)] }),
            ("its start cut out", { $0.cuts = [VideoCutSegment(startTime: 1, endTime: 3)] }),
            ("double speed", { $0.speeds = [VideoSpeedSegment(startTime: 2.5, endTime: 6, speedFactor: 2)] }),
            ("half speed", { $0.speeds = [VideoSpeedSegment(startTime: 1, endTime: 4, speedFactor: 0.5)] }),
            ("a freeze", { $0.freezes = [VideoFreezeSegment(atTime: 3, holdDuration: 4)] }),
            ("everything", {
                $0.trimStart = 0.5
                $0.cuts = [VideoCutSegment(startTime: 1, endTime: 1.5), VideoCutSegment(startTime: 7, endTime: 8)]
                $0.speeds = [VideoSpeedSegment(startTime: 2.5, endTime: 4, speedFactor: 1.5)]
                $0.freezes = [VideoFreezeSegment(atTime: 4.5, holdDuration: 2)]
            }),
        ]
        for (name, edit) in edits {
            let document = try await open()
            document.edit([.timing, .render]) { edit($0) }
            // The first second of its file is skipped.
            let words = Word.spoken("First we open the file.", from: 1.3) + Word.spoken("Then we send it.", from: 4.1)
            try addVoiceover(words, at: 2, seconds: 5.5, skipping: 1, to: document)
            let count = try await document.transcription.generate()
            XCTAssertEqual(count, 2, name)
            XCTAssertEqual(texts(document), ["First we open the file.", "Then we send it."], name)

            // What the finished video shows, counted in its own time.
            let project = document.project, clock = document.sounds.clock
            let begins = try XCTUnwrap(clock.plays(project.audioClips[0])).lowerBound - clock.edit.lowerBound
            let shown = VideoOutputClock.captions(project.captions, in: VideoRenderPlanner.pieces(project: project, from: project.trimStart, to: project.trimEnd))
            XCTAssertEqual(shown.count, 2, name)
            for (caption, spoken) in zip(shown, [1.3, 4.1]) { XCTAssertEqual(caption.startTime, begins + spoken - 1, accuracy: 0.002, name) }

            // And each word is lit when it is said.
            guard project.captions.count == 2 else { continue }
            let edited = CaptionClock(entries: clock.timeMap)
            for (index, word) in words.enumerated() {
                let caption = project.captions[index < 5 ? 0 : 1], place = index < 5 ? index : index - 5
                let time = clock.edit.lowerBound + begins + (word.start + word.end) / 2 - 1
                XCTAssertEqual(CaptionWords.lit(at: edited.moment(at: time, .start), in: caption.words), place, "\(name): \(word.text)")
            }
        }
    }

    /// The user can trim it while it is listened to, or do something else.
    func testAVoiceoverThatIsTrimmedMeanwhile() async throws {
        let document = try await open()
        speech.isHeld = true
        try addVoiceover(Word.spoken("This goes. This stays here. This goes too.", from: 0, each: 0.5), at: 2, seconds: 4.5, to: document)
        let captions = Task { try await document.transcription.generate() }
        try await wait { document.transcription.progress?.stage == .listening }
        document.beginGesture()
        document.edit([.segments, .timing]) { ($0.audioClips[0].mediaStart, $0.audioClips[0].duration) = (0.9, 1.7) }
        speech.isHeld = false
        _ = try await captions.value
        document.edit([.segments, .timing]) { ($0.audioClips[0].mediaStart, $0.audioClips[0].duration) = (1, 1.5) }
        document.endGesture()
        // 0.1 s of a word before and of one after it can still be heard.
        XCTAssertEqual(texts(document).flatMap { $0.split(separator: " ") }, ["goes.", "This", "stays", "here.", "This"])
        XCTAssertEqual(try XCTUnwrap(document.project.captions.first).startTime, 2, accuracy: 0.001)
        XCTAssertLessThanOrEqual(try XCTUnwrap(document.project.captions.last).endTime, 3.701)
        document.undo()
        XCTAssertEqual(document.project.audioClips[0].duration, 1.7, "what was dragged since then")
        XCTAssertFalse(document.project.captions.isEmpty, "and not the captions that came during it")
    }

    func testVoiceoverIsHiddenUnderAnInsertAndGoesOnAfterIt() async throws {
        let document = try await open()
        document.edit([.timing, .render]) { $0.inserts = [self.card(at: 4, for: 3)] }
        // Said at 2-4, 5-5.9 (under the card, which plays at 4-7) and 7.5-9.1 of the video.
        try addVoiceover(Word.spoken("Before it comes now.", from: 0, each: 0.5) + Word.spoken("Nobody sees this.", from: 3, each: 0.3)
            + Word.spoken("After it went away.", from: 5.5), at: 2, seconds: 8, to: document)
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["Before it comes now.", "After it went away."])
        XCTAssertEqual(try XCTUnwrap(document.project.captions.first).startTime, 2, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(document.project.captions.last).startTime, 4.5, accuracy: 0.001)
    }

    func testVoiceoverSpeaksOverTheRecording() async throws {
        let document = try await open()
        speech.say(Word.spoken("This is the old one.", from: 0) + Word.spoken("Under the new voice.", from: 4) + Word.spoken("And the old one again.", from: 9),
                   in: recording(document))
        try addVoiceover(Word.spoken("A better explanation of this.", from: 0.5, each: 0.6), at: 3.6, seconds: 4, to: document)
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["This is the old one.", "A better explanation of this.", "And the old one again."])
        for (caption, next) in zip(document.project.captions, document.project.captions.dropFirst()) {
            XCTAssertFalse(next.start < caption.end)
        }
        // Remove Pauses is about the recording alone.
        let words = try await document.transcription.recording().words
        XCTAssertEqual(words.count, 14)
    }

    func testSilencedRecordingIsHeardOnlyWithoutAVoiceover() async throws {
        let document = try await open()
        speech.say(Word.spoken("The old one.", from: 0), in: recording(document))
        document.edit([.render]) { $0.muted = true }
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["The old one."], "a silent video still wants its captions")
        try addVoiceover(Word.spoken("The new one.", from: 0), at: 6, seconds: 2, to: document)
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["The new one."])
        document.edit([.render]) { $0.muted = false; $0.audio.microphoneVolume = 0 }
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["The new one."])
        // A voice-over that can't be heard isn't there either.
        document.edit([.render]) { $0.audioClips[0].volume = 0 }
        _ = try await document.transcription.generate()
        XCTAssertEqual(texts(document), ["The old one."])
    }

    func testRecordingWithoutSoundButWithAVoiceover() async throws {
        let document = try await open(microphone: false)
        do { _ = try await document.transcription.generate(); XCTFail("nothing to hear") } catch {
            guard case SpeechSoundError.noSound = error else { return XCTFail("\(error)") }
        }
        try addVoiceover(Word.spoken("Only this.", from: 0), at: 1, seconds: 2, to: document)
        let count = try await document.transcription.generate()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(speech.asked, ["transcriber en_US \(document.project.audioClips[0].fileName) 0.0-2.0"])
    }

    func testEditsMadeWhileListeningCount() async throws {
        let document = try await open(), transcription = document.transcription
        try addVoiceover(Word.spoken("Moved along.", from: 0), at: 1, seconds: 2, to: document)
        try addVoiceover(Word.spoken("Deleted meanwhile.", from: 0), at: 6, seconds: 2, to: document)
        speech.isHeld = true
        let task = Task { try await transcription.generate() }
        try await wait { speech.asked.count == 1 }
        document.edit([.render, .timing]) { $0.audioClips[0].startTime = 4; $0.audioClips.remove(at: 1) }
        speech.isHeld = false
        let count = try await task.value
        XCTAssertEqual(count, 1)
        XCTAssertEqual(texts(document), ["Moved along."])
        XCTAssertEqual(try XCTUnwrap(document.project.captions.first).startTime, 4, accuracy: 0.001)
    }

    private func wait(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<2_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("waited too long")
    }
}
