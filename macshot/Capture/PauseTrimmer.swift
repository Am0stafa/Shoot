import Foundation

/// Plans cuts that remove dead air and hesitations ("um", "uh") from a
/// recording, using the on-device transcript's word timings, and keeps every
/// moment where something happens on screen: silence in a screen demo often
/// means the presenter is moving the pointer, clicking, typing or waiting for
/// a result. Pure and deterministic: the editor applies the result as
/// automatic cuts, which a second run replaces and Undo reverts.
nonisolated enum PauseTrimmer {
    /// English hesitations, matched after lowercasing and trimming punctuation.
    static let englishFillers: Set<String> = [
        "um", "umm", "ummm", "uh", "uhh", "uhm", "erm", "er", "ah", "ahh", "hmm", "hm", "mmm",
    ]

    /// Hesitations per transcription language (ISO 639 code). Each list holds
    /// only sounds that are not words in that language: English "er" is "he"
    /// in German and "is" in Danish, and "um" is "a" in Portuguese, so the
    /// English list applies to English transcripts alone. Hums that are also
    /// the everyday informal "yes" (Chinese 嗯, Korean 어, Vietnamese ừ/ờ,
    /// Thai อืม, Tamil உம்) stay out as well: cutting them would drop the
    /// speaker's agreement.
    static let fillersByLanguage: [String: Set<String>] = [
        "en": englishFillers,
        "ar": ["إمم", "اممم", "ممم"],
        "bg": ["ъъъ", "ъъ", "ммм", "хм"],
        "bn": ["উম", "উমম"],
        "ca": ["eh", "ehm", "mmm", "hmm"],
        "cs": ["ehm", "eee", "hmm", "mmm"],
        "da": ["øh", "øhm", "hmm", "mmm"],
        "de": ["äh", "ähm", "öh", "öhm", "hmm", "hm", "mmm"],
        "el": ["εμ", "εεε", "μμμ", "χμ"],
        "es": ["eh", "ehm", "mmm", "hmm"],
        "fa": ["اِم", "اممم"],
        "fi": ["öö", "ööh", "äh", "hmm", "mmm"],
        "fil": ["uhm", "uhmm", "hmm"],
        "fr": ["euh", "heu", "hum", "hmm", "mmm"],
        "he": ["אממ", "אמממ", "אהה"],
        "hi": ["अं", "उम्म", "हम्म"],
        "hr": ["ehm", "hmm", "mmm"],
        "hu": ["ööö", "öö", "ööm", "hmm"],
        "id": ["eh", "ehm", "hmm"],
        "it": ["ehm", "eh", "mmm", "hmm"],
        "ja": ["えー", "えーと", "えっと", "えーっと", "あー", "うーん"],
        "ko": ["음", "으음"],
        "ms": ["err", "erm", "emm", "hmm"],
        "nb": ["eh", "øh", "ehm", "hmm"],
        "nl": ["eh", "ehm", "uh", "uhm", "hmm"],
        "pl": ["yyy", "yy", "eee", "hmm"],
        "pt": ["hã", "ahn", "hum", "hmm"],
        "ro": ["ăă", "ăăă", "ăm", "hmm"],
        "ru": ["э", "э-э", "ээ", "эм", "ммм", "хм"],
        "sk": ["ehm", "eee", "hmm", "mmm"],
        "sr": ["ммм", "хм", "ехм", "mmm", "hm", "ehm"],
        "sv": ["öh", "öhm", "eh", "hmm"],
        "ta": ["ம்ம்"],
        "th": ["เอ่อ", "อ่า"],
        "tr": ["ııı", "ıı", "eee", "hımm", "hmm"],
        "uk": ["е", "е-е", "ее", "ем", "ммм", "хм"],
        "vi": ["ờm"],
        "zh": ["呃"],
    ]

    /// Hums that are no word in any language, for transcripts in a language
    /// without its own list.
    static let neutralFillers: Set<String> = ["hmm", "hm", "mmm"]

    /// Hesitations for a transcript in `languageCode` ("en", "pt-BR", "zh_Hans").
    static func fillers(forLanguage languageCode: String?) -> Set<String> {
        guard let code = languageCode?.lowercased(),
              let base = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) else {
            return neutralFillers
        }
        let aliases = ["no": "nb", "nn": "nb", "tl": "fil", "iw": "he", "in": "id"]
        return fillersByLanguage[aliases[base] ?? base] ?? neutralFillers
    }

    /// Pauses at least this long are cut.
    static let defaultMinPause: Double = 0.7
    /// Breathing room kept on each side of speech next to a cut pause.
    static let defaultPadding: Double = 0.15
    /// A gap holding a filler word is cut when at least this long…
    static let fillerMinGap: Double = 0.25
    /// …keeping this much around the neighbouring words.
    static let fillerPadding: Double = 0.05
    /// Shortest cut worth making (matches VideoCutSegment.minDuration).
    static let minCut: Double = 0.1

    static func isFiller(_ text: String, fillers: Set<String> = englishFillers) -> Bool {
        let word = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        return fillers.contains(word)
    }

    /// Source-time ranges to cut, sorted and non-overlapping, inside
    /// `trimStart…trimEnd`. Returns nothing when no real speech was found, so
    /// a silent or music-only recording is never cut away.
    static func cutRanges(words: [CaptionTimeline.Word], trimStart: Double, trimEnd: Double,
                          minPause: Double = defaultMinPause,
                          padding: Double = defaultPadding,
                          fillers: Set<String> = englishFillers) -> [(Double, Double)] {
        guard trimStart.isFinite, trimEnd.isFinite, trimEnd > trimStart else { return [] }
        let sorted = words
            .filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && $0.end > trimStart && $0.start < trimEnd }
            .sorted { $0.start < $1.start }
        guard sorted.contains(where: { !isFiller($0.text, fillers: fillers) }) else { return [] }

        var cuts: [(Double, Double)] = []
        func addCut(_ start: Double, _ end: Double) {
            let s = max(trimStart, start), e = min(trimEnd, end)
            guard e - s >= minCut else { return }
            cuts.append((s, e))
        }

        var lastSpeechEnd: Double?   // nil until the first real word
        var gapHasFiller = false
        for word in sorted {
            if isFiller(word.text, fillers: fillers) {
                gapHasFiller = true
                continue
            }
            let start = max(trimStart, word.start)
            if let previous = lastSpeechEnd {
                let gap = start - previous
                if gap >= minPause {
                    addCut(previous + padding, start - padding)
                } else if gapHasFiller, gap >= fillerMinGap {
                    addCut(previous + fillerPadding, start - fillerPadding)
                }
            } else if start - trimStart >= minPause || (gapHasFiller && start - trimStart >= fillerMinGap) {
                // Leading silence (and any opening "um") before the first word.
                addCut(trimStart, start - (gapHasFiller && start - trimStart < minPause ? fillerPadding : padding))
            }
            lastSpeechEnd = max(lastSpeechEnd ?? start, min(trimEnd, word.end))
            gapHasFiller = false
        }
        // Trailing silence (and any closing "um") after the last word.
        if let last = lastSpeechEnd {
            let tail = trimEnd - last
            if tail >= minPause || (gapHasFiller && tail >= fillerMinGap) {
                addCut(last + (tail >= minPause ? padding : fillerPadding), trimEnd)
            }
        }
        return cuts
    }

    // MARK: Moments to keep

    /// Kept before and after anything visible, so the viewer sees an action
    /// coming and what it did.
    static let activityLead: Double = 0.3
    static let activityTail: Double = 0.6
    /// Pointer travel shorter than this (in points) is a resting hand, not an
    /// action.
    static let minMovement: Double = 4
    /// A step this small (in points) is rounding in the stored positions, not
    /// movement: a pixel is at least half a point.
    static let movementEpsilon: Double = 0.05
    /// Moving samples closer together than this belong to one movement.
    static let movementGap: Double = 0.25
    /// Movement this far outside the recorded area (normalized) is not visible.
    static let visibleMargin: Float = 0.02
    /// The shortest piece of a pause still cut after activity splits it.
    static let minSplitCut: Double = 0.4
    /// Screen changes this close together (between their widened ranges)
    /// are one stretch of activity: slow typing shows up as a change every
    /// keystroke or two, and the still moments between them are part of it.
    static let changeBridge: Double = 1.2

    /// Source-time ranges, sorted and merged, where something visible happens:
    /// the pointer moves inside the recorded area, a button is pressed, or a
    /// recorded key is typed. Each is widened by `activityLead` before and
    /// `activityTail` after.
    static func activityRanges(in recording: CursorRecording) -> [(Double, Double)] {
        var ranges: [(Double, Double)] = []
        func add(_ start: Double, _ end: Double) {
            guard start.isFinite, end.isFinite else { return }
            ranges.append((start - activityLead, max(start, end) + activityTail))
        }
        // Pointer movement, as runs of consecutive moving samples. Positions
        // are normalized, so weigh them by the recorded area's size in points.
        let size = recording.header.sourcePointSize
        let width = size.width > 0 ? Double(size.width) : 1000
        let height = size.height > 0 ? Double(size.height) : 1000
        let area = -visibleMargin...(1 + visibleMargin)
        func visible(_ i: Int) -> Bool { area.contains(recording.xs[i]) && area.contains(recording.ys[i]) }
        let count = min(recording.times.count, recording.xs.count, recording.ys.count)
        var run: (start: Double, end: Double, length: Double)?
        func closeRun() {
            if let run, run.length >= minMovement { add(run.start, run.end) }
            run = nil
        }
        if count > 1 {
            for i in 1..<count {
                let dx = Double(recording.xs[i] - recording.xs[i - 1]) * width
                let dy = Double(recording.ys[i] - recording.ys[i - 1]) * height
                let distance = (dx * dx + dy * dy).squareRoot()
                guard distance > movementEpsilon, distance.isFinite, visible(i - 1) || visible(i) else { continue }
                let from = recording.times[i - 1], to = recording.times[i]
                if let current = run, from - current.end <= movementGap {
                    run = (current.start, to, current.length + distance)
                } else {
                    closeRun()
                    run = (from, to, distance)
                }
            }
            closeRun()
        }
        // A click or a keystroke can change the screen wherever it lands.
        for click in recording.clicks { add(click.time, click.upTime ?? click.time) }
        for key in recording.keys { add(key.time, key.time) }
        return merged(ranges)
    }

    /// Source-time ranges around frames where the screen visibly changes
    /// (`ScreenChangeDetector`), widened like recorded activity and joined
    /// across gaps up to `changeBridge`: whatever a click or a keystroke set
    /// off (a page loading, a log scrolling, unrecorded typing) is kept,
    /// however long after the action it appears.
    static func ranges(around changes: [Double]) -> [(Double, Double)] {
        var result: [(Double, Double)] = []
        for range in merged(changes.filter(\.isFinite).map { ($0 - activityLead, $0 + activityTail) }) {
            if let last = result.last, range.0 - last.1 <= changeBridge {
                result[result.count - 1].1 = max(last.1, range.1)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// The user's own edits a pause cut must leave whole: texts and zooms
    /// for their full length, and the moment around each freeze frame (a
    /// freeze inside a cut never plays).
    static func editRanges(texts: [(Double, Double)], zooms: [(Double, Double)],
                           freezes: [Double]) -> [(Double, Double)] {
        let spans = (texts + zooms).filter { $0.0.isFinite && $0.1.isFinite }
        return merged(spans + freezes.filter(\.isFinite).map { ($0 - activityLead, $0 + activityTail) })
    }

    /// `cuts` without the protected ranges (activity, screen changes, the
    /// user's edits). A cut they touch keeps only the pieces of at least
    /// `minSplitCut` around them; `kept` counts the planned cuts they
    /// removed entirely.
    static func excluding(_ protected: [(Double, Double)],
                          from cuts: [(Double, Double)]) -> (cuts: [(Double, Double)], kept: Int) {
        let protected = merged(protected)
        var result: [(Double, Double)] = []
        var kept = 0
        for (start, end) in cuts {
            let overlapping = protected.filter { $0.0 < end && $0.1 > start }
            guard !overlapping.isEmpty else {
                result.append((start, end))
                continue
            }
            var pieces: [(Double, Double)] = []
            var cursor = start
            for (busyStart, busyEnd) in overlapping {
                if busyStart > cursor { pieces.append((cursor, min(busyStart, end))) }
                cursor = max(cursor, busyEnd)
            }
            if cursor < end { pieces.append((cursor, end)) }
            pieces = pieces.filter { $0.1 - $0.0 >= minSplitCut }
            if pieces.isEmpty { kept += 1 }
            result += pieces
        }
        return (result, kept)
    }

    /// Sorted, with overlapping or touching ranges joined.
    static func merged(_ ranges: [(Double, Double)]) -> [(Double, Double)] {
        var result: [(Double, Double)] = []
        for range in ranges.filter({ $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
            if let last = result.last, range.0 <= last.1 {
                result[result.count - 1].1 = max(last.1, range.1)
            } else {
                result.append(range)
            }
        }
        return result
    }
}
