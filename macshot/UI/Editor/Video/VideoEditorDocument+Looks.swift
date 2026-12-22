import Foundation

/// Saved looks applied to the open video and taken from it, and what a new
/// recording starts with.
extension VideoEditorDocument {

    // MARK: Applying

    /// Gives this edit the look of `preset`, as one undo step. Nothing on the
    /// timeline changes but the pace of its zooms, when the look has another.
    func applyLook(_ preset: VideoLookPreset, from presets: VideoLookPresets = .standard) {
        let look = Self.look(of: preset, from: presets, over: project.look, directory: projectDirectory,
                             hasCameraPlacement: cameraPlacement != nil)
        edit([.render, .segments]) { project in
            let transition = look.zoom.transition
            if project.look.zoom.transition != transition {
                // Like picking it in the Zoom panel.
                for zoom in project.zooms { zoom.fadeIn = transition.duration; zoom.fadeOut = transition.duration * 0.85 }
            }
            project.look = look
            project.lookPresetID = preset.id
        }
        rememberLook()
    }

    /// The look of a preset as one video can show it: its picture in the
    /// project's own folder, the camera where it was while recording only when
    /// that is known, and typing hidden wherever `current` hides it, so a look
    /// never reveals what was typed.
    static func look(of preset: VideoLookPreset, from presets: VideoLookPresets, over current: VideoLook,
                     directory: URL?, hasCameraPlacement: Bool) -> VideoLook {
        var look = preset.look
        look.setBackgroundPicture(bring(presets.pictureURL(of: preset), into: directory))
        look.camera.followsRecording = look.camera.followsRecording && hasCameraPlacement
        if current.keystrokes.shortcutsOnly { look.keystrokes.shortcutsOnly = true }
        return look
    }

    /// What a new recording starts with: the preset chosen for that, else the
    /// look used last (`look`), whose picture was kept for it.
    static func startingLook(over look: VideoLook, from presets: VideoLookPresets = .standard, directory: URL?,
                             hasCameraPlacement: Bool) -> (look: VideoLook, preset: UUID?) {
        if let preset = presets.starting {
            return (Self.look(of: preset, from: presets, over: look, directory: directory,
                              hasCameraPlacement: hasCameraPlacement), preset.id)
        }
        guard look.frame.background.kind == .image else { return (look, nil) }
        var look = look
        look.setBackgroundPicture(bring(presets.lastPicture(of: look), into: directory))
        return (look, nil)
    }

    /// Copies a picture into a project folder. A copy that is there already is
    /// the same picture: every picture gets a name of its own.
    /// - Returns: Its name there, nil when it can't be used.
    static func bring(_ picture: URL?, into directory: URL?) -> String? {
        guard let picture, let directory else { return nil }
        let copy = directory.appendingPathComponent(picture.lastPathComponent)
        if !FileManager.default.fileExists(atPath: copy.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: picture, to: copy)
            } catch { return nil }
        }
        return copy.lastPathComponent
    }

    // MARK: Saving

    /// This edit's look as a preset would keep it: what was chosen, without
    /// what this take imposes on it. What the take can't tell comes from
    /// `preset`, the one about to be replaced.
    func lookToSave(over preset: VideoLookPreset? = nil) -> VideoLook {
        var look = Self.lookToRemember(project.look,
                                       keepsRememberedShortcutsOnly: recording?.header.keystrokeMode == .shortcutsOnly
                                           && !choseShortcutsOnly,
                                       remembered: preset?.look ?? VideoLook.remembered())
        if cameraPlacement == nil {
            // Without a camera: where it was while recording, as always.
            look.camera.followsRecording = preset?.look.camera.followsRecording ?? (cameraURL == nil)
        }
        look.setBackgroundPicture(look.frame.background.imageName)
        return look
    }

    /// The preset this video was given last, while it exists.
    func appliedPreset(in presets: [VideoLookPreset]) -> VideoLookPreset? {
        project.lookPresetID.flatMap { id in presets.first { $0.id == id } }
    }

    /// Whether the look was changed since `preset` was applied.
    func hasChangedLook(from preset: VideoLookPreset) -> Bool {
        var look = lookToSave(over: preset)
        // Typing that stayed hidden is a change only when the user hid it here.
        if !choseShortcutsOnly { look.keystrokes.shortcutsOnly = preset.look.keystrokes.shortcutsOnly }
        return look != preset.look
    }

    /// Saves this look under a name, replacing a preset that has it.
    func saveLook(named name: String, in presets: VideoLookPresets = .standard) throws {
        let old = VideoLookPresets.cleanName(name).flatMap(presets.preset(named:))
        link(to: try presets.save(name: name, look: lookToSave(over: old), picture: backgroundPictureURL), in: presets)
    }

    func updateLook(_ preset: VideoLookPreset, in presets: VideoLookPresets = .standard) throws {
        link(to: try presets.update(preset.id, look: lookToSave(over: preset), picture: backgroundPictureURL), in: presets)
    }

    /// Makes the preset just saved from this look the applied one. Nothing
    /// visible changes, so it is no undo step.
    private func link(to preset: VideoLookPreset, in presets: VideoLookPresets) {
        project.lookPresetID = preset.id
        // The same picture under the preset's name, or the look would seem to
        // differ from the preset.
        if let name = Self.bring(presets.pictureURL(of: preset), into: projectDirectory) {
            project.look.frame.background.imageName = name
        }
        saveNow()
    }

    /// The imported picture behind the recording, if one shows.
    var backgroundPictureURL: URL? {
        let background = project.look.frame.background
        guard background.kind == .image else { return nil }
        return background.imageName.flatMap(projectMediaURL)
    }

    // MARK: A take's first opening

    /// Whether Auto Zoom runs by itself when a take first opens; off unless
    /// the user turned it on.
    nonisolated static let autoZoomKey = "videoAutoZoomNewRecordings"
    nonisolated static var autoZoomsNewRecordings: Bool {
        get { UserDefaults.standard.object(forKey: autoZoomKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: autoZoomKey) }
    }

    /// Whether to place zooms now, without being asked: the first time a take
    /// opens. Says so once per take and writes that down, so zooms that were
    /// undone or deleted never come back when the take is opened again.
    func takesFirstAutoZoom(wanted: Bool = VideoEditorDocument.autoZoomsNewRecordings) -> Bool {
        guard wanted, isNewProject, hasPointerData, !project.placedZoomsOnOpen, project.zooms.isEmpty else { return false }
        project.placedZoomsOnOpen = true
        saveNow()
        return true
    }
}
