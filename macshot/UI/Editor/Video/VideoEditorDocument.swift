import AVFoundation
import AppKit
import CryptoKit

/// What an edit touched, so each view refreshes only what it must.
struct VideoEditChange: OptionSet {
    let rawValue: Int
    /// Trim, cuts, speed or freezes: the edited timeline itself changed.
    static let timing = VideoEditChange(rawValue: 1 << 0)
    /// Something visible in rendered frames changed.
    static let render = VideoEditChange(rawValue: 1 << 1)
    /// Segments were added, removed or moved on the timeline.
    static let segments = VideoEditChange(rawValue: 1 << 2)
    /// Selected item changed.
    static let selection = VideoEditChange(rawValue: 1 << 3)
    /// Undo/redo availability or dirty state changed.
    static let history = VideoEditChange(rawValue: 1 << 4)
    /// The whole project was replaced (undo, redo, reset).
    static let all: VideoEditChange = [.timing, .render, .segments, .selection, .history]
}

enum VideoSelection: Equatable {
    case zoom(UUID), censor(UUID), text(UUID), cut(UUID), speed(UUID), freeze(UUID), caption(UUID)
    case annotation(UUID), overlay(UUID), insert(UUID), audio(UUID), cameraLayout(UUID), marker(UUID)

    var id: UUID {
        switch self {
        case .zoom(let id), .censor(let id), .text(let id), .cut(let id), .speed(let id), .freeze(let id),
             .caption(let id), .annotation(let id), .overlay(let id), .insert(let id), .audio(let id),
             .cameraLayout(let id), .marker(let id): return id
        }
    }
}

/// Owns one video's editable state: the project, its undo history, recorded
/// pointer data, and persistence. Views observe changes; they never keep
/// their own copies of project data.
@MainActor
final class VideoEditorDocument {
    let source: VideoSourceSnapshot
    let asset: AVAsset
    let duration: Double
    /// Upright source size in pixels.
    let contentSize: CGSize
    let frameDuration: CMTime
    let encodingSource: VideoExportEncodingPlan.Source?
    let audioTrackCount: Int
    /// Source time range of each audio track the editor plays, loaded with
    /// the source: the size estimate counts the ones the timeline keeps.
    let audioTimeRanges: [CMTimeRange]
    let fileSize: Int64
    /// Recorded pointer data, if the take has it.
    let recording: CursorRecording?
    /// Recorded camera, if the take has a separate camera file.
    let cameraURL: URL?
    /// Where the camera bubble sat while recording, if the take has it.
    let cameraPlacement: CameraPlacementTrack?
    /// Folder for the project file and any imported background image.
    let projectDirectory: URL?
    private let projectURL: URL?
    /// Where an edit that couldn't be used goes before the first save replaces it.
    private let unusedProjectURL: URL?
    /// Whether this video had an edit that couldn't be used, so it starts anew.
    var hasUnusedProject: Bool { unusedProjectURL != nil }
    /// The added sounds' files, and everything known about what sounds.
    private(set) lazy var sounds = VideoSoundLibrary(document: self)
    /// Where the window goes while the recording fills the canvas.
    let followPaths = VideoFollowPaths()
    /// Which frames of the recording a cover hides.
    private(set) lazy var coverFrames = VideoCoverFrames(picture: asset.tracks(withMediaType: .video).first, frameDuration: frameDuration)
    let drawingCovers = VideoDrawingCovers()
    /// What a file has to wait for.
    let unfinishedCovers = VideoUnfinishedCovers()
    /// Turns speech into captions. Tests give it another recognizer.
    lazy var transcription = CaptionTranscription(document: self)
    /// Looks for private text and keeps what it found until the user has chosen.
    lazy var privacySearch = VideoPrivacySearch(document: self)

    private(set) var project: VideoProject
    private(set) var selection: VideoSelection? {
        didSet { if selection != oldValue { notify(.selection) } }
    }

    private var undoStack: [Data] = []
    private var redoStack: [Data] = []
    private var gestureBase: Data?
    private var gestureDepth = 0
    /// Small edits that are still one undo step, and what ends it (`extendRun`).
    private var run: (item: VideoSelection, end: DispatchWorkItem)?
    private var isExtendingRun = false
    /// What was opened, or saved last. Nil while a save is running, and after one failed.
    private var savedState: Data?
    private var writes = 0
    /// Whether an edit was saved since the video was opened.
    private(set) var wasSaved = false
    private var autosaveWork: DispatchWorkItem?
    private var observers: [UUID: (VideoEditChange) -> Void] = [:]
    private var trackCache: (smoothing: Double, track: CursorTrack)?
    private var trackTask: Task<Void, Never>?
    private var trackWorker: Task<CursorTrack?, Never>?
    private var pendingSmoothing: Double?
    /// Encoded project as loaded; an unchanged project needs no file.
    private let initialState: Data
    private var terminationObserver: NSObjectProtocol?
    /// Project writes are serialized so an older save can never land last.
    private static let saveQueue = DispatchQueue(label: "macshot.video-project-save", qos: .utility)
    /// Revision bumps on every change; exports and caches key off it.
    private(set) var revision: UInt64 = 0
    /// True when no saved project existed: this is the first time the take is opened.
    private(set) var isNewProject = false

    /// Video pixels per screen point while recording (2 on Retina); 1 when
    /// the take didn't record it, such as a file from elsewhere.
    var pixelsPerPoint: CGFloat {
        guard let header = recording?.header, header.sourcePointSize.width > 0, header.pixelSize.width > 0 else { return 1 }
        let ratio = header.pixelSize.width / header.sourcePointSize.width
        return ratio.isFinite ? min(4, max(1, ratio)) : 1
    }

    /// The part of the recording that shows while it fills the canvas; nil when
    /// it is fitted on a background.
    var fillWindow: VideoFillWindow? {
        VideoFillWindow(contentSize: contentSize, crop: project.crop, frame: project.look.frame)
    }

    /// How close a zoom starts, and one that was never set by hand gets.
    var defaultZoomLevel: CGFloat {
        max(VideoZoomSegment.minZoom, VideoZoomSegment.level(CGFloat(project.look.zoom.defaultLevel), in: fillWindow))
    }

    /// Cursor, click and keystroke rendering is available because the take
    /// recorded them separately from its pixels.
    /// In a joined take that can hold for some of its takes only.
    var cursorIsEditable: Bool { recording?.drawsPointer == true }
    var overlaysAreEditable: Bool { recording?.drawsOverlays == true }
    var hasPointerData: Bool { recording?.isEmpty == false }
    var hasKeystrokes: Bool { !(recording?.keys.isEmpty ?? true) }
    /// A Shortcuts Only take kept typing out of its keystrokes.
    var keystrokesExcludeTyping: Bool { recording?.header.keystrokesIncludeTyping == false }

    var canUndo: Bool { !undoStack.isEmpty || run != nil }
    var canRedo: Bool { !redoStack.isEmpty }
    /// A continuous interaction (dragging, slider tracking) is in progress.
    var isInGesture: Bool { gestureDepth > 0 }
    var isDirty: Bool { project.encoded() != savedState }

    /// - Parameters:
    ///   - externalProjectsRoot: Where projects for files outside the
    ///     recording library are kept; tests pass a temporary folder.
    ///   - recordingsRoot: The recording library, whose takes bring their
    ///     pointer data and webcam; tests pass a temporary folder.
    init(prepared: PreparedVideoSource, asset: AVAsset, externalProjectsRoot: URL? = nil,
         recordingsRoot: URL = RecordingSessionStore.rootURL) {
        source = prepared.snapshot
        self.asset = asset
        duration = prepared.duration
        contentSize = prepared.pixelSize ?? CGSize(width: 1920, height: 1080)
        let cadence = prepared.encodingSource?.frameDuration ?? .invalid
        frameDuration = VideoFrameCadence.isUsable(cadence) ? cadence : CMTime(value: 1, timescale: 30)
        encodingSource = prepared.encodingSource
        audioTrackCount = prepared.audioTrackCount
        audioTimeRanges = prepared.audioTimeRanges
        fileSize = prepared.fileSize

        let original = prepared.snapshot.originalURL
        let sessionOwned = RecordingSessionStore.owns(original, root: recordingsRoot)
        let directory: URL?
        if sessionOwned {
            directory = original.resolvingSymlinksInPath().deletingLastPathComponent()
        } else {
            directory = Self.externalProjectDirectory(for: original,
                                                      root: externalProjectsRoot ?? Self.externalProjectsRoot)
        }
        projectDirectory = directory
        projectURL = directory?.appendingPathComponent(original.deletingPathExtension().lastPathComponent + ".project.json")
        let telemetryURL = sessionOwned ? directory?.appendingPathComponent(CursorTelemetry.filename) : nil
        recording = telemetryURL.flatMap { CursorRecording.load(url: $0) }
        let camera = sessionOwned ? directory?.appendingPathComponent(VideoCameraRecorder.filename) : nil
        cameraURL = camera.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        cameraPlacement = cameraURL == nil ? nil : directory.flatMap {
            CameraPlacementTrack.load(url: $0.appendingPathComponent(CameraPlacementTrack.filename))
        }

        if let url = projectURL, let data = try? Data(contentsOf: url), let saved = VideoProject.decode(data),
           abs(saved.sourceDuration - prepared.duration) < 0.05 {
            saved.sourceDuration = prepared.duration
            saved.sanitizeSegments()
            project = saved
            unusedProjectURL = nil
        } else {
            let look = Self.initialLook(sessionOwned: sessionOwned,
                                        remembered: sessionOwned ? VideoLook.remembered() : nil,
                                        keystrokeMode: recording?.header.keystrokeMode,
                                        hasCameraPlacement: cameraPlacement != nil)
            let start = sessionOwned ? Self.startingLook(over: look, directory: directory, hasCameraPlacement: cameraPlacement != nil)
                : (look: look, preset: nil)
            project = VideoProject(sourceDuration: prepared.duration, look: start.look)
            project.lookPresetID = start.preset
            isNewProject = true
            if sessionOwned { project.markers = VideoMarker.recorded(besides: original.resolvingSymlinksInPath(), lasting: prepared.duration) }
            unusedProjectURL = projectURL.flatMap(VideoProjectFolder.placeAside)
        }
        initialState = project.encoded()
        savedState = initialState
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                     object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.saveNow(synchronously: true) }
        }
    }

    /// The look a new project starts with. A take (`sessionOwned`) starts
    /// from the remembered look, or the first-run recording look; any other
    /// file from the plain look. The camera follows where it was while
    /// recording when the take has a placement track, and a Shortcuts Only
    /// take (`keystrokeMode`, nil for files that don't state it) shows
    /// shortcuts only.
    static func initialLook(sessionOwned: Bool, remembered: VideoLook?,
                            keystrokeMode: CursorTelemetry.KeystrokeMode?, hasCameraPlacement: Bool) -> VideoLook {
        var look: VideoLook
        if sessionOwned {
            if let remembered {
                look = remembered
            } else {
                look = VideoLook.recordingDefault
                look.frame.background.gradientID = VideoGradientCatalog.defaultID
            }
        } else {
            look = VideoLook()
        }
        look.camera.followsRecording = hasCameraPlacement
        look.keystrokes.adopt(recordedMode: keystrokeMode)
        return look
    }

    /// Projects for files outside the recording library live in Application
    /// Support, keyed by the file's path.
    private static var externalProjectsRoot: URL {
        RecordingSessionStore.rootURL.deletingLastPathComponent().appendingPathComponent("VideoProjects", isDirectory: true)
    }

    private static func externalProjectDirectory(for url: URL, root: URL) -> URL? {
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
        let key = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(key, isDirectory: true)
    }

    // MARK: Observation

    @discardableResult
    func observe(_ handler: @escaping (VideoEditChange) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

    private func notify(_ change: VideoEditChange) {
        if change.contains(.render) || change.contains(.timing) || change.contains(.segments) { revision &+= 1 }
        for handler in observers.values { handler(change) }
    }

    // MARK: Editing

    /// Applies one edit. Outside a gesture it becomes its own undo step.
    func edit(_ change: VideoEditChange, _ body: (VideoProject) -> Void) {
        endRun()
        let before = gestureDepth > 0 ? nil : project.encoded()
        let places = VideoPicturePlaces(of: project, contentSize: contentSize)
        body(project)
        places.keep(in: project, contentSize: contentSize)
        if let before, project.encoded() != before {
            pushUndo(before)
        }
        notify(change.union(.history))
        scheduleAutosave()
    }

    /// For edits nobody is making right now: a file was imported, a box was followed.
    /// They can come while the user drags or types something. Then they are a step of
    /// their own in the middle of it, or undoing the drag would take them away as well.
    func meanwhile(_ edits: () -> Void) {
        endRun()
        guard gestureDepth > 0 else { return edits() }
        let before = project.encoded()
        if let gestureBase, gestureBase != before { pushUndo(gestureBase) }
        edits()
        gestureBase = project.encoded()
        if gestureBase != before { pushUndo(before) }
    }

    /// Groups a continuous interaction (dragging, slider tracking) into a
    /// single undo step.
    func beginGesture() {
        endRun()
        if gestureDepth == 0 { gestureBase = project.encoded() }
        gestureDepth += 1
    }

    /// Ending a gesture notifies `.history`; observers that held work back
    /// while `isInGesture` was true catch up then.
    func endGesture() {
        guard gestureDepth > 0 else { return }
        gestureDepth -= 1
        guard gestureDepth == 0, let base = gestureBase else { return }
        gestureBase = nil
        if project.encoded() != base { pushUndo(base) }
        notify(.history)
    }

    /// A small edit that belongs with the ones just before it, such as one more
    /// press of an arrow key. Those of one item are one undo step, which ends
    /// after a pause or as soon as anything else is edited.
    func extendRun(of item: VideoSelection, pause: TimeInterval = 0.5, _ edits: () -> Void) {
        if run?.item != item { endRun() }
        if run == nil { beginGesture() }
        run?.end.cancel()
        let end = DispatchWorkItem { [weak self] in self?.endRun() }
        run = (item, end)
        isExtendingRun = true
        edits()
        isExtendingRun = false
        DispatchQueue.main.asyncAfter(deadline: .now() + pause, execute: end)
    }

    /// Every edit and every gesture calls this first, so none of them becomes
    /// part of a run it doesn't belong to.
    private func endRun() {
        guard !isExtendingRun, let run else { return }
        run.end.cancel()
        self.run = nil
        endGesture()
    }

    private func pushUndo(_ state: Data) {
        undoStack.append(state)
        if undoStack.count > 200 { undoStack.removeFirst(undoStack.count - 200) }
        redoStack.removeAll()
    }

    func undo() {
        endRun()
        guard gestureDepth == 0, let state = undoStack.popLast(), let restored = VideoProject.decode(state) else { return }
        redoStack.append(project.encoded())
        replaceProject(restored)
    }

    func redo() {
        endRun()
        guard gestureDepth == 0, let state = redoStack.popLast(), let restored = VideoProject.decode(state) else { return }
        undoStack.append(project.encoded())
        replaceProject(restored)
    }

    private func replaceProject(_ restored: VideoProject) {
        project = restored
        if let current = selection, !contains(current) { selection = nil }
        notify(.all)
        scheduleAutosave()
    }

    func select(_ newSelection: VideoSelection?) {
        selection = newSelection.flatMap { contains($0) ? $0 : nil }
    }

    private func contains(_ selection: VideoSelection) -> Bool {
        switch selection {
        case .zoom(let id): return project.zooms.contains { $0.id == id }
        case .censor(let id): return project.censors.contains { $0.id == id }
        case .text(let id): return project.texts.contains { $0.id == id }
        case .cut(let id): return project.cuts.contains { $0.id == id }
        case .speed(let id): return project.speeds.contains { $0.id == id }
        case .freeze(let id): return project.freezes.contains { $0.id == id }
        case .caption(let id): return project.captions.contains { $0.id == id }
        case .annotation(let id): return project.annotations.contains { $0.id == id }
        case .overlay(let id): return project.overlays.contains { $0.id == id }
        case .insert(let id): return project.inserts.contains { $0.id == id }
        case .audio(let id): return project.audioClips.contains { $0.id == id }
        case .cameraLayout(let id): return project.cameraLayouts.contains { $0.id == id }
        case .marker(let id): return project.markers.contains { $0.id == id }
        }
    }

    /// Removes the selected item.
    func deleteSelection() {
        guard let selection else { return }
        let change: VideoEditChange = [.segments, .render, .timing]
        edit(change) { project in
            switch selection {
            case .zoom(let id): project.zooms.removeAll { $0.id == id }
            case .censor(let id): project.censors.removeAll { $0.id == id }
            case .text(let id): project.texts.removeAll { $0.id == id }
            case .cut(let id): project.cuts.removeAll { $0.id == id }
            case .speed(let id): project.speeds.removeAll { $0.id == id }
            case .freeze(let id): project.freezes.removeAll { $0.id == id }
            case .caption(let id): project.captions.removeAll { $0.id == id }
            case .annotation(let id): project.annotations.removeAll { $0.id == id }
            case .overlay(let id): project.overlays.removeAll { $0.id == id }
            case .insert(let id): project.inserts.removeAll { $0.id == id }
            case .audio(let id): project.audioClips.removeAll { $0.id == id }
            case .cameraLayout(let id): project.cameraLayouts.removeAll { $0.id == id }
            case .marker(let id): project.markers.removeAll { $0.id == id }
            }
        }
        self.selection = nil
    }

    /// Whether the user set "Shortcuts only" in this document (the inspector
    /// toggle). A Shortcuts Only take turns it on by itself (`initialLook`).
    var choseShortcutsOnly = false

    /// The look is remembered for the next recording whenever it changes.
    func rememberLook() {
        guard RecordingSessionStore.owns(source.originalURL) else { return }
        Self.lookToRemember(project.look,
                            keepsRememberedShortcutsOnly: recording?.header.keystrokeMode == .shortcutsOnly
                                && !choseShortcutsOnly,
                            remembered: VideoLook.remembered()).remember()
        VideoLookPresets.standard.keepLast(backgroundPictureURL)
    }

    /// The look to remember from a project. "Shortcuts only" turned on by a
    /// Shortcuts Only take (`keepsRememberedShortcutsOnly`) is not the user's
    /// choice: remembering it would hide the typing of every later All
    /// Keystrokes take, so the remembered choice (default: off) stays.
    static func lookToRemember(_ look: VideoLook, keepsRememberedShortcutsOnly: Bool,
                               remembered: VideoLook?) -> VideoLook {
        guard keepsRememberedShortcutsOnly else { return look }
        var look = look
        look.keystrokes.shortcutsOnly = (remembered ?? VideoLook()).keystrokes.shortcutsOnly
        return look
    }

    // MARK: Annotation hold freezes

    /// Freezes tied to an annotation's `holdTime` are matched within half a
    /// frame — tight enough that it can only be the freeze that hold created.
    var freezeFrameTolerance: Double { frameDuration.seconds / 2 }

    /// Keeps a "hold video while shown" freeze attached to a drawing whose
    /// `holdTime` just moved (its entrance, entrance duration, stagger or
    /// start changed, or its annotation count changed). No-op unless a freeze
    /// actually sits at `oldHoldTime`; callers run this inside the same
    /// `edit(_:_:)` body that moved it, so the move is one undo step.
    func relocateAnnotationFreeze(in project: VideoProject, from oldHoldTime: Double, to newHoldTime: Double) {
        VideoAnnotationSegment.relocateHoldFreeze(in: project.freezes, from: oldHoldTime, to: newHoldTime,
                                                  tolerance: freezeFrameTolerance)
    }

    // MARK: Pointer motion

    /// Smoothed pointer track for the current smoothing amount. Short takes
    /// are built synchronously; long ones build in the background and call
    /// `onReady` when available (returning the previous track meanwhile).
    func cursorTrack(onReady: @escaping () -> Void) -> CursorTrack? {
        guard let recording, !recording.isEmpty else { return nil }
        let smoothing = project.look.cursor.smoothing
        if let cached = trackCache, cached.smoothing == smoothing { return cached.track }
        if recording.times.count < Self.longTake {
            let track = CursorMotion.buildTrack(from: recording, smoothing: smoothing)
            trackCache = (smoothing, track)
            return track
        }
        if pendingSmoothing != smoothing {
            // Only the newest request keeps computing.
            trackWorker?.cancel()
            trackTask?.cancel()
            pendingSmoothing = smoothing
            let worker = Task.detached(priority: .userInitiated) { () -> CursorTrack? in
                CursorMotion.buildTrack(from: recording, smoothing: smoothing, isCancelled: { Task.isCancelled })
            }
            trackWorker = worker
            trackTask = Task { [weak self] in
                guard let track = await worker.value, !Task.isCancelled, let self,
                      self.pendingSmoothing == smoothing else { return }
                self.trackCache = (smoothing, track)
                self.pendingSmoothing = nil
                onReady()
            }
        }
        return trackCache?.track
    }

    /// The track there is, without asking for a new one: only who asks for it first
    /// hears when it is ready.
    var readyCursorTrack: CursorTrack? {
        guard let recording, recording.times.count >= Self.longTake else { return cursorTrack(onReady: {}) }
        return trackCache?.track
    }

    /// Positions of a take whose track takes a while to build.
    private static let longTake = 200_000

    /// The exact track for an edit, computed now if needed. Exports use this so
    /// they never freeze a stale or missing pointer; one that waited for a sound
    /// may be of an older edit than the editor's.
    func cursorTrackForExport(of edit: VideoProject) -> CursorTrack? {
        guard let recording, !recording.isEmpty else { return nil }
        let smoothing = edit.look.cursor.smoothing
        if let cached = trackCache, cached.smoothing == smoothing { return cached.track }
        let track = CursorMotion.buildTrack(from: recording, smoothing: smoothing)
        trackCache = (smoothing, track)
        return track
    }

    // MARK: Persistence

    private func scheduleAutosave() {
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// Writes the project atomically on a serial queue. A failed write keeps
    /// the project dirty so the next change or close retries it.
    /// - Returns: Whether it is on disk now; one that is still being written
    ///   isn't.
    @discardableResult
    func saveNow(synchronously: Bool = false) -> Bool {
        autosaveWork?.cancel()
        autosaveWork = nil
        guard let url = projectURL else { return false }
        let data = project.encoded()
        let exists = FileManager.default.fileExists(atPath: url.path)
        // A project never changed from its initial state needs no file.
        if savedState != nil, data == (exists ? savedState : initialState) { return true }
        let aside = unusedProjectURL
        let write = { () -> Bool in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let aside, !FileManager.default.fileExists(atPath: aside.path) { try? FileManager.default.moveItem(at: url, to: aside) }
                try data.write(to: url, options: .atomic)
                return true
            } catch {
                return false
            }
        }
        writes += 1
        savedState = nil
        if synchronously {
            let isWritten = Self.saveQueue.sync(execute: write)
            if isWritten { (savedState, wasSaved) = (data, true) }
            return isWritten
        }
        let number = writes
        Self.saveQueue.async { [weak self] in
            let ok = write()
            DispatchQueue.main.async {
                guard ok, let self else { return }
                self.wasSaved = true
                // A newer edit may already be queued.
                if self.writes == number { self.savedState = data }
            }
        }
        return false
    }

    // MARK: Imported media

    /// A file imported into the project folder. Names come from the project
    /// file, so anything that could leave the folder is refused.
    func projectMediaURL(_ fileName: String) -> URL? {
        guard !fileName.isEmpty, !fileName.contains("/"), fileName != "..", fileName != "." else { return nil }
        return projectDirectory?.appendingPathComponent(fileName)
    }

    /// Reserves a unique name in the project folder for media about to be
    /// imported. It doesn't copy anything: sources can be large, so the
    /// caller copies off the main thread.
    func mediaImportDestination(prefix: String, extension ext: String, fallback: String) -> URL? {
        let safeExtension = ext.isEmpty ? fallback : ext.lowercased()
        return projectDirectory?.appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8)).\(safeExtension)")
    }

    /// Where an overlay's media lives (copied into the project folder on import).
    func overlayURL(for segment: VideoOverlaySegment) -> URL? { projectMediaURL(segment.fileName) }

    /// Copies a user-chosen background image into the project folder.
    func importBackgroundImage(from url: URL) -> String? {
        guard let directory = projectDirectory else { return nil }
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
        let name = "background-\(UUID().uuidString.prefix(8)).\(ext)"
        let destination = directory.appendingPathComponent(name)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: destination)
            return name
        } catch {
            return nil
        }
    }

    deinit {
        trackTask?.cancel()
        trackWorker?.cancel()
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
    }
}
