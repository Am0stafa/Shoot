import Foundation

/// The settings Copy Diagnostics shows, one by one. A setting that isn't
/// named here stays out of the report.
///
/// Each is read as what it has to be: a switch, a number or one of its known
/// choices. So nothing the user typed can come out, not even from under a
/// key where it doesn't belong. Of the settings that hold a folder, a device
/// or a text, the report only says that they are set.
enum DiagnosticsSettings {
    struct Setting {
        let key: String
        /// Nil for a value that isn't what the setting can hold.
        let describe: (Any) -> String?
    }

    static func lines(read: (String) -> Any?) -> [String] {
        all.compactMap { setting in
            read(setting.key).map { "\(setting.key): \(setting.describe($0) ?? "not readable")" }
        }
    }

    static let all = [captures, files, previews, recording, studio, looks, app, uploads].flatMap { $0 }

    private static let captures: [Setting] = [
        choice("quickCaptureMode", QuickCaptureMode.self), choice("saveAction", SaveActionPreference.self),
        flag("copyPathAfterSave"), flag("quickCaptureOpenEditor"), flag("openEditorAfterSelection"),
        flag("closeEditorAfterCopy"), flag("startCapturesInMoveMode"), flag("rememberLastTool"), flag("playCopySound"),
        choice("captureSnapMode", OverlayView.SnapMode.self), flag("windowSnapEnabled"), flag("browserElementSnapEnabled"),
        flag("snapGuidesEnabled"), flag("boundarySnapEnabled"),
        flag("doubleClickToCopy"), choice("doubleClickAction", DoubleClickAction.self),
        choice("magnifierMode", MagnifierMode.self), flag("hideCaptureInstructions"), flag("disableSelectionOutsideShadow"),
        flag("captureCursor"), flag("windowCaptureIncludesShadow"), flag("overlayOnPointerDisplayOnly"),
        number("captureDelaySeconds"), number("ocrAction"), flag("ocrJoinLines"),
        flag("scrollAutoScrollEnabled"), number("scrollAutoScrollSpeed"), flag("scrollFrozenDetection"), number("scrollMaxHeight"),
    ]

    private static let files: [Setting] = [
        choice("imageFormat", ImageEncoder.Format.self), number("imageQuality"), flag("downscaleRetina"),
        flag("clipboardIncludesImageFormat"), flag("markSavedImagesAsScreenshots"),
        presence("saveDirectory"), presence("filenameTemplate"),
        number("historySize"), flag("historyUnlimited"), flag("keepRedactedCapturesEditable"),
    ]

    private static let previews: [Setting] = [
        flag("showFloatingThumbnail"), flag("thumbnailStacking"), number("thumbnailAutoDismiss"),
        choice("thumbnailClickAction", ThumbnailClickAction.self), choice("thumbnailEditBehavior", ThumbnailEditBehavior.self),
        choice("pinPlacement", PinPlacement.self),
    ]

    private static let recording: [Setting] = [
        number("recordingFPS"), choice("recordingOnStop", among: ["editor", "finder", "clipboard", "save"]),
        flag("recordMicAudio"), presence("selectedMicDeviceUID"), flag("recordSystemAudio"),
        choice("recordingAudioMergeMode", RecordingAudioMergeMode.self),
        flag("recordWebcam"), presence("selectedCameraDeviceUID"), choice("webcamShape", WebcamShape.self),
        choice("webcamPosition", WebcamPosition.self),
        flag("recordMouseHighlight"), flag("recordKeystroke"), flag("keystrokeShowAll"), flag("recordEditablePointer"),
        flag("hideRecordingHUD"), presence("recordingSaveDirectory"), presence("recordingFilenameTemplate"),
    ]

    private static let studio: [Setting] = [
        choice("videoEditorExportFormat", VideoExportSettings.Format.self), choice("lastExportQuality", VideoQuality.self),
        number("gifExportFPS"),
    ]

    private static let looks: [Setting] = [
        flag("beautifyEnabled"), choice("beautifyMode", BeautifyMode.self), presence("beautifyCustomBgImageData"),
        choice("hudAppearance", HUDAppearance.self),
    ]

    private static let app: [Setting] = [
        choice("appLanguage", among: LanguageManager.availableLanguages.map(\.code)),
        flag("launchAtLogin"), flag("hideMenuBarIcon"), flag("urlSchemeEnabled"),
        choice("translationProvider", TranslationProvider.self),
        flag("SUEnableAutomaticChecks"), flag("betaUpdatesEnabled"), flag(CaptureTimingTrace.enabledKey),
    ]

    #if OFFLINE
    private static let uploads: [Setting] = []
    #else
    private static let uploads: [Setting] = [
        choice("uploadProvider", among: ["imgbb", "gdrive", "s3"]), flag("uploadConfirmEnabled"),
    ]
    #endif

    // MARK: - Kinds

    private static func flag(_ key: String) -> Setting {
        Setting(key: key) { ($0 as? NSNumber).map { $0.boolValue ? "on" : "off" } }
    }

    private static func number(_ key: String) -> Setting {
        Setting(key: key) { ($0 as? NSNumber).map { String(format: "%g", $0.doubleValue) } }
    }

    private static func choice(_ key: String, among known: [String]) -> Setting {
        Setting(key: key) { ($0 as? String).flatMap { known.contains($0) ? $0 : nil } }
    }

    /// The name of the case, which also tells what a stored number means.
    private static func choice<Choice: RawRepresentable>(_ key: String, _ type: Choice.Type) -> Setting {
        Setting(key: key) { ($0 as? Choice.RawValue).flatMap(Choice.init).map { String(describing: $0) } }
    }

    private static func presence(_ key: String) -> Setting {
        Setting(key: key) { _ in "set" }
    }
}
