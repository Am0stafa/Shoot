import AppKit

/// How takes are described in the Recordings window, its questions and its
/// notices.
@MainActor
enum RecordingTexts {
    /// Dates follow the language macshot is shown in.
    static var locale: Locale {
        let manager = LanguageManager.shared
        return manager.currentLanguage == "system" ? .autoupdatingCurrent : Locale(identifier: manager.resolvedLanguage)
    }

    static func name(of take: RecordedTake) -> String { take.name.isEmpty ? L("Untitled") : take.name }

    /// "Today at 14:03", "22 Dec 2026 at 14:03".
    static func date(_ date: Date?, locale: Locale? = nil) -> String {
        guard let date else { return L("Unknown date") }
        let formatter = DateFormatter()
        formatter.locale = locale ?? Self.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }

    /// "0:42", "12:05", "1:02:07".
    static func length(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded())
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// The same for VoiceOver: "42 seconds".
    static func spokenLength(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute, .second]
        var calendar = Calendar.current
        calendar.locale = locale
        formatter.calendar = calendar
        return formatter.string(from: max(0, seconds.rounded())) ?? length(seconds)
    }

    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    static func pixels(_ size: CGSize) -> String { "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))" }

    static func count(_ number: Int) -> String {
        number == 1 ? L("1 recording") : String(format: L("%d recordings"), number)
    }

    /// Why there is no picture of a take, nil when there should be one.
    static func problem(of take: RecordedTake, movieFailed: Bool = false) -> String? {
        switch take.state {
        case .ready: return movieFailed ? L("This video can't be read.") : nil
        case .recording: return L("Being recorded now")
        case .doubtful: return L("macshot doesn't know whether this video plays. Open it to see.")
        case .withoutMovie: return L("There is no video in this recording's folder.")
        case .unreadable: return L("This recording's folder can't be read.")
        }
    }

    /// Why a take can't go to the Trash now.
    static func reason(_ use: TakeUse) -> String {
        switch use {
        case .recording: return L("It is still being recorded.")
        case .openInStudio: return L("It is open in the video editor. Close it there first.")
        case .exporting: return L("It is still being exported. Try again when the export is done.")
        case .copying: return L("macshot is still copying or converting it. Try again when that is done.")
        }
    }

    /// Everything about a take in one line, for its tooltip and VoiceOver.
    static func description(of take: RecordedTake, facts: TakeFacts?, movieFailed: Bool, isSpoken: Bool = false) -> String {
        var parts = [name(of: take), date(take.createdAt)]
        if let facts {
            parts.append(isSpoken ? spokenLength(facts.duration) : length(facts.duration))
            parts.append(isSpoken ? String(format: L("%1$d by %2$d pixels"), Int(facts.size.width.rounded()), Int(facts.size.height.rounded()))
                             : pixels(facts.size))
        }
        if take.state != .unreadable { parts.append(bytes(take.byteCount)) }
        parts += RecordingBadge.badges(of: take).map(\.title)
        if let problem = problem(of: take, movieFailed: movieFailed) { parts.append(problem) }
        return parts.joined(separator: isSpoken ? ", " : "\n")
    }
}

/// What is worth knowing about a take before it is opened.
enum RecordingBadge: CaseIterable {
    case edits, webcam, pointer, markers

    @MainActor static func badges(of take: RecordedTake) -> [RecordingBadge] {
        allCases.filter {
            switch $0 {
            case .edits: return take.hasEdits
            case .webcam: return take.hasWebcam
            case .pointer: return take.pointer == .editable
            case .markers: return take.hasMarkers
            }
        }
    }

    @MainActor var title: String {
        switch self {
        case .edits: return L("Edited")
        case .webcam: return L("Has a webcam video")
        case .pointer: return L("Editable pointer")
        case .markers: return L("Has marked moments")
        }
    }

    var symbol: String {
        switch self {
        case .edits: return "slider.horizontal.3"
        case .webcam: return "person.crop.circle"
        case .pointer: return "cursorarrow"
        case .markers: return "bookmark"
        }
    }
}
