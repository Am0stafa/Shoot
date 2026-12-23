import AVFoundation

/// A file beside a voice-over that is being recorded, saying where it belongs.
/// It is gone once the voice-over is in the saved project; one that is still there
/// when the project opens belongs to a recording that a crash, or quitting, or a
/// full disk cut off.
@MainActor
struct VoiceoverNote {
    private let url: URL
    /// Notes of recordings that are running, in this window or another one.
    private static var running: Set<String> = []

    /// - Parameter file: The voice-over.
    init(file: URL) {
        url = file.deletingPathExtension().appendingPathExtension("json")
        Self.running.insert(url.lastPathComponent)
    }

    func write(_ clip: VideoAudioClip) throws {
        try JSONEncoder().encode(clip).write(to: url, options: .atomic)
    }

    func remove() {
        Self.running.remove(url.lastPathComponent)
        try? FileManager.default.removeItem(at: url)
    }

    /// The recording is over and the note is still needed.
    func leave() { Self.running.remove(url.lastPathComponent) }

    /// The voice-overs of a project's folder that were cut off, as long as
    /// their files turned out to be, and what forgets them. `known` are files
    /// the project already has.
    static func unfinished(in directory: URL, known: Set<String>) -> [(clip: VideoAudioClip, forget: () -> Void)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasPrefix(prefix), name.hasSuffix(".json"), !running.contains(name) else { return nil }
            let note = directory.appendingPathComponent(name)
            let file = note.deletingPathExtension().appendingPathExtension("caf")
            let forget = { try? FileManager.default.removeItem(at: note); return }
            guard !known.contains(file.lastPathComponent), let data = try? Data(contentsOf: note),
                  let clip = try? JSONDecoder().decode(VideoAudioClip.self, from: data),
                  let sound = try? AVAudioFile(forReading: file) else {
                forget()
                return nil
            }
            clip.fileName = file.lastPathComponent
            clip.mediaDuration = Double(sound.length) / sound.fileFormat.sampleRate
            clip.duration = clip.mediaDuration - clip.mediaStart
            guard clip.duration >= VideoAudioClip.minDuration else {
                try? FileManager.default.removeItem(at: file)
                forget()
                return nil
            }
            return (clip, forget)
        }
    }

    static let prefix = "voiceover-"
}
