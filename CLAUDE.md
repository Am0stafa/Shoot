# macshot

Native macOS screenshot & annotation tool inspired by Flameshot. Built with Swift + AppKit. No Qt, no Electron.

## Project Setup

- **Language:** Swift 5.0
- **UI:** AppKit (all windows created in code, storyboard is minimal — just app entry + main menu)
- **Min Target:** macOS 12.3+ (Monterey)
- **Bundle ID:** com.sw33tlie.macshot.macshot
- **Sandbox:** Enabled (entitlements: network.client, files.user-selected.read-write, files.bookmarks.app-scope)
- **LSUIElement:** YES (menu bar only app, no dock icon — switches to `.regular` while editor windows are open, minimized ones included; see Dock presence under Focus management)
- **Permissions:** Screen Recording (Info.plist has Privacy - Screen Capture Usage Description)
- **Document types:** only the `.macshot` project type is Editor/Owner. Image and video types are Viewer at Alternate rank, so macshot appears under Open With but never becomes their default app (#546: an Editor claim made macOS 27 open every .mp4 in macshot). `InfoPlistTests` enforces this. Route every opened URL (files and macshot:// links) through `OpenRoute`, which applies the link switch and picks the editor with `OpenedFileKind`.
- **Xcode:** File system synchronized groups — just create .swift files in `macshot/` and Xcode picks them up automatically

## Build Variants

macshot has two release variants:

- **Normal:** product name `macshot`, bundle id `com.sw33tlie.macshot.macshot`, Sparkle feed `appcast.xml`, release asset `MacShot.dmg`.
- **Offline:** product name `macshot Offline`, bundle id `com.sw33tlie.macshot.offline`, Sparkle feed `appcast-offline.xml`, release asset `MacShot-Offline.dmg`.

The offline build is selected with the `OFFLINE` Swift compilation condition. Use `BuildVariant.isOffline` / `BuildVariant.displayName` for runtime variant checks and display names. Upload and cloud storage integrations must be compiled out of the offline build with `#if !OFFLINE`, including upload UI, upload shortcuts, upload settings, upload context menu items, and uploader implementations.

The variant's bundle ID and product name come from the project-level `MACSHOT_BUNDLE_ID` and `MACSHOT_PRODUCT_NAME` settings; override those, never `PRODUCT_BUNDLE_IDENTIFIER`/`PRODUCT_NAME`, on the command line. Command-line settings apply to every target, and the embedded OCR service derives its own ID (`$(MACSHOT_BUNDLE_ID).ocr`) and keeps its own product name.

The release workflow builds both variants from the same tag. It patches the offline app's `SUFeedURL` to `appcast-offline.xml`, removes the Google OAuth URL scheme from the offline app, signs both apps, packages both DMGs, notarizes both DMGs, and writes both appcasts. Do not point the offline app at the normal appcast or vice versa; Sparkle updates must stay variant-specific so offline users never update into the normal app.

Beta handling is shared: beta items get `<sparkle:channel>beta</sparkle:channel>`, and users opt in through the existing "Check for beta updates" setting. Stable offline releases will appear to offline users through `appcast-offline.xml` once a stable offline item exists.

Homebrew status: beta releases skip Homebrew. Stable releases update the normal cask and generate `macshot-offline` in the personal tap. The official Homebrew cask remains normal-only unless a separate `macshot-offline` cask is submitted later.

## Architecture

Menu bar agent app. No main window. Global hotkey (Cmd+Shift+X) or menu bar click triggers screen capture → fullscreen overlay → selection → annotation → output.

### File Structure

```
macshot/
├── main.swift                          # App entry point
├── AppDelegate.swift                   # App lifecycle, status bar, hotkey, capture orchestration
│
├── Model/
│   ├── Annotation.swift                # Data model + drawing for all annotation types
│   ├── MeasureCalibration.swift        # Measure scale (mm/cm/m/in/ft), length parser + formatter
│   ├── PictureSize.swift               # A picture's size in pixels and the others it can be given, in its proportions
│   └── LenientDecoding.swift           # Backward/forward-compatible Codable helpers
│
├── Capture/
│   ├── ScreenCaptureManager.swift      # Multi-screen capture via ScreenCaptureKit (async/await); ScreenRecordingPermission refusal classifier
│   ├── OverlayDisplayScope.swift       # Which displays get an overlay: all, or only the pointer's (Capture Last Area: its area's)
│   ├── InstantCapture.swift            # Captures without an overlay (active window, full screen), with a deadline
│   ├── FrontmostWindowSelection.swift / FrontmostWindowResolver.swift  # Which window "the active window" is (pure) / reads the window list for it
│   ├── SnappedWindowCompositor.swift   # Pure: a snapped window's own capture + its sheets and popovers, put into the frozen screen
│   ├── WindowShadowGeometry.swift      # Pure: a window inside its shadow: trimming, shape, mask
│   ├── FrozenWindow.swift / FrozenContent.swift  # Pure: the window as the frozen screen showed it: what covered it, its sheets and menus / whether the window's own capture looks the same there
│   ├── WindowOutline.swift             # Pure: a window's rounded corners, for covers that are opaque up to its edge
│   ├── CapturePixelGrid.swift          # Pure: point on the canvas ↔ pixel of the capture
│   ├── RecordingEngine.swift           # Screen recording to durable MP4 originals
│   ├── RecordingConfiguration.swift    # A take's fixed settings; area snapped to whole pixels (capturedRect)
│   ├── RecordingVideoFormat.swift      # A take's codec (H.264, HEVC) and pixels per point (Retina at 1x)
│   ├── RecordingContentFilterPlan.swift / RecordingExclusions.swift / RecordingFilterSource.swift  # What a take leaves out: the pure plan / its filter kept up to date / ScreenCaptureKit behind a protocol
│   ├── NeverRecordedApps.swift / RecordingFrameGate.swift / TakeExclusionState.swift  # Processes of the listed apps / holds frames back while one shows / what the controls say
│   ├── RecordingPowerActivity.swift    # Display kept awake while recording, system sleep only held off while paused
│   ├── RecordingRecovery.swift         # Launch scan: takes cut off by a crash or never delivered (Quit, failed finalization)
│   ├── OpenRecording.swift / RecordingDiskGuard.swift  # Takes that are still being written, here or by another copy / ends a take while 256 MB are left
│   ├── RecordingMediaClock.swift       # Host time → movie time (first frame, pauses removed): the camera file and the marks
│   ├── RecordingMarkers.swift / RecordingMarkerRecorder.swift  # markers.json beside the movie: moments marked during a take
│   ├── RecordingAudioMerge.swift       # One mixed copy of a take's two audio tracks (merge / ask / separate, volumes)
│   ├── TakeDisposition.swift           # TakeAction: all that can be done to a running take, and its links; TakeDelivery; RecordingTrash
│   ├── TakeConfirmation.swift          # Pure: may Restart or Discard run, by who asks; TakeGuard puts the question up and takes it back
│   ├── TakeMicrophone.swift            # The microphone a take records; the question when the chosen one isn't connected
│   ├── MicrophoneLevel.swift           # Level meter and "nothing heard" detector; only listens
│   ├── CaptureCountdown.swift          # Delay countdown state machine (Esc from any app), CountdownPlan, RecordHotkeyAction
│   ├── CaptureCountdownCoordinator.swift  # Owns the one pending countdown and all that can end it; TakeRequest
│   ├── ScrollCaptureCoordinator.swift  # The one scroll capture that may run: its overlay, its preview, what becomes of it however it ends
│   ├── ScrollCaptureController.swift   # One scroll capture: following the user, Auto Scroll, waiting while the page is covered, undo, why it ended
│   ├── ScrollCaptureEngine.swift       # Actor: matching and stitching off the main thread, one frame after the other
│   ├── ScrollCaptureEnvironment.swift  # What a scroll capture sees and does outside macshot (frames, windows, pointer, events, time); tests replace it
│   ├── ScrollCaptureInput.swift / ScrollCaptureAccess.swift / ScrollCaptureSettings.swift  # Auto Scroll's events / may macshot scroll other apps / settings, read once
│   ├── ScrollCaptureTarget.swift / AutoScrollPlan.swift  # Pure: the page's window and what covers it / how far the next step goes, when the page ends
│   ├── ScrollCanvas.swift / ScrollCaptureLimit.swift  # The one bitmap a scroll capture grows in / how long it may get
│   ├── ScrollCaptureStitcher.swift     # Pure: picks the axis; horizontal scrolls go through a transposed ScrollStitcher
│   ├── ScrollFrameMatcher.swift        # Pure: exact scroll shift, ignoring navbars, sidebars, fixed backgrounds, pinned boxes
│   ├── ScrollRowMatcher.swift          # Pure: the rows of one frame found again in the next, sample for sample (tables, logs)
│   ├── ScrollPinnedBottom.swift        # Pure: the bar that stays at the lower edge, and what changed there between two frames
│   ├── ScrollStitcher.swift            # Pure: appends new rows; sticky content appears once (tested pixel-exact)
│   ├── ScrollFrameAnalyzer.swift       # Pure pixel access + frozen header / scrollbar helpers
│   ├── GIFExporter.swift              # Edited timeline → timestamped GIF frames
│   ├── GIFEncoder.swift               # Bounded-memory streaming GIF writer
│   ├── CursorTelemetry.swift          # Pointer/click/key data file format + media-clock view (CursorRecording)
│   ├── CursorTelemetryRecorder.swift  # Samples the pointer during a take (no permissions needed); press counts catch taps
│   ├── KeystrokeCapturePolicy.swift   # Pure: what the key track stores (Shortcuts Only: no typed text, timing only)
│   ├── CursorMotion.swift             # Spring smoothing, idle/typing hiding, click timing
│   ├── CursorStretches.swift          # The parts of a joined take, each drawn from its own pointer data
│   ├── TakeJoin/                      # One take out of several (TakeJoiner): movie, webcams, pointer data and marks on one clock (TakeJoinClock), built in scratch and moved into the library as a whole
│   ├── VideoSceneGeometry.swift       # Canvas/frame layout, camera path (zooms), auto-zoom planner
│   ├── VideoSceneRenderer.swift       # Per-frame Core Image scene: frame, camera, cursor, overlays, webcam
│   ├── VideoSceneBuilder.swift        # Main-actor snapshot builder: background art, sprites
│   ├── KeystrokeTimeline.swift        # Keystroke labels; which caption is up, SubRip text
│   ├── VideoCameraRecorder.swift      # Separate webcam file aligned to the screen clock
│   ├── CameraPlacementTrack.swift     # Webcam bubble moves/resizes during a take, replayed by the editor
│   ├── Transcription/                 # Speech → words with times: which recognizer of macOS hears a language, its models, the sound it gets, the words put onto it
│   ├── VideoCaptionTranscriber.swift  # The recognizer from before macOS 26, and for languages the newer ones don't know
│   ├── PrivateInfo/                   # Studio's covers that follow what they hide, and the search for private text: frames read back, compared, followed; what of the screen has been read (ReadMap); pure but for reading the movie
│   ├── PauseTrimmer.swift             # Pure: Remove Pauses cuts, per-language hesitations, what must stay
│   ├── ScreenChangeDetector.swift     # Frames that visibly change (luma thumbnails vs recent states)
│   └── Camera…, Sound…, Voice…, VideoExport…, VideoInsert…  # The rest of Studio: every file is in docs/studio-internals.md
│
├── Services/
│   ├── ImageEncoder.swift              # PNG/JPEG/HEIC/WebP encoding, clipboard copy, resolution scaling
│   ├── MacshotProjectFile.swift        # .macshot editable project: snapshot, atomic write, lenient read
│   ├── BeautifyRenderer.swift          # Gradient frame / background beautification (linear + mesh gradients)
│   ├── AutoRedactor.swift              # Finds text, sensitive text, faces or people in a capture (large ones in pieces) and makes the censors
│   ├── SensitiveTextDetector.swift     # Pure: every rule for sensitive text, for one string or for recognized lines
│   ├── PlainSecret.swift / SecretLabels.swift / LookalikeLetters.swift  # Pure: passwords known only by the name before them in a line / beside or above them / Cyrillic and Greek letters read as the Latin ones meant
│   ├── PIIRedactionPlanner.swift / SecretContinuation.swift  # Pure: what only several lines show (cards in pieces, wrapped tokens, private keys)
│   ├── RedactionPreferences.swift      # What automatic redaction looks for and how it covers it
│   ├── CensorFill.swift                # Covers of Erase and Scramble, made only from uncovered pixels around a censor
│   ├── TransparentCover.swift          # The censor that leaves a hole: squares on a canvas, nothing in an output (`clearing`)
│   ├── FaintCovers.swift               # Where a cover still lets something be made out: no text from there in a PDF
│   ├── AnnotationCompositor.swift      # Drawing order of annotations, the final covers (sealCensors), loupes over redactions
│   ├── RedactedCapturePolicy.swift / ProjectRedactions.swift  # What history and projects may keep of a redacted capture
│   ├── RoundedCover.swift              # Censors and spotlights with round corners: every pixel the shape touches is covered
│   ├── ScreenCaptureMetadata.swift     # The extended attribute that marks saved images as screenshots
│   ├── MovedAreas.swift                # Move Area: pixels cut out of the picture, the hole they leave, and what stays hidden in both
│   ├── PictureResampler.swift          # Gives a picture another number of pixels without a dark or clear line along its edges
│   ├── CombinedPicture.swift / CombinableCapture.swift  # Several captures in one picture: pure layout and pixels / one finished capture for it
│   ├── PDFImage.swift                  # A capture as a PDF page, with its recognized text invisible over it
│   ├── PDFText.swift                   # The text for that page: read in overlapping pieces, put together again; pure but for the reading
│   ├── PinStore.swift                  # Pins on disk for the next launch: one PNG and one lenient PinRecord each
│   ├── ClipboardMoment.swift           # Whether the clipboard is still what it was when something slow was asked for
│   ├── TranslationOverlay.swift        # OCR → translate → overlay annotations
│   ├── TranslationService.swift        # Google Translate API wrapper
│   ├── VisionOCR.swift                 # Vision text recognition (compiled into the app AND the OCR service)
│   ├── VisionOCR+Routing.swift         # App-only OCR entry points: performTextRecognition → OCRServiceClient
│   ├── OCRLineJoiner.swift             # Pure: which line breaks of recognized text a layout made (Join lines)
│   ├── RecognizedText.swift            # OCRScanResult; recognized text with or without joined lines, and with the user's changes
│   ├── OCRServiceClient.swift          # Sends OCR to macshotOCR.xpc; timeouts, fast fallback, service replacement
│   ├── OCRServiceProtocol.swift        # Shared XPC interface + wire format (also compiled into the service)
│   ├── HotkeyManager.swift            # Global keyboard shortcut (Carbon RegisterEventHotKey), defaults, refused chords
│   ├── HotkeyManager+Transient.swift   # Short-lived Carbon bindings (Escape during a countdown)
│   ├── HotkeyManager+Take.swift        # Shortcuts held only while a take runs (pause, restart, discard, mark)
│   ├── KeyboardShortcutMatcher.swift   # Layout-aware character matching for shortcuts
│   ├── ModifierTap.swift               # Pure: a modifier key tapped on its own, as opposed to held for something
│   ├── ToolShortcutManager.swift       # Single-key overlay tool shortcuts
│   ├── EditorCommandShortcutManager.swift  # Configurable undo/redo chords
│   ├── FilenameFormatter.swift         # Filename templates ({date}, {window}, {random}, …)
│   ├── SettingsPortability.swift       # Settings export/import + the secret filter
│   ├── PresetColorPalette.swift        # User-editable preset swatch list for the color picker
│   ├── LanguageManager.swift           # Locale resolution + L("…") lookup
│   ├── OpenRequestRouting.swift        # OpenRoute: what an opened URL does (macshot:// opt-in via URLSchemeAccess, editor via OpenedFileKind)
│   ├── UIFonts.swift                   # Cached monospaced system fonts (macOS 27 nil-font abort guard)
│   ├── RelaunchHandoff.swift           # Lets a "Restart macshot" replacement pass the single-instance check
│   ├── LoginItemPolicy.swift           # Launch at login vs SMAppService status: reinstall repair, System Settings removals, checkbox
│   ├── BuildOrigin.swift               # Release vs build from source (Sparkle gate), revision shown in About
│   ├── DockPresence.swift              # When macshot keeps its Dock icon (open editors, minimized windows)
│   ├── ScreenshotHistory.swift         # Local history in ~/Library/Application Support/
│   ├── NSImage+BackingCGImage.swift    # An image's own bitmap, never AppKit's screen-matched copy
│   ├── LaunchCleanup.swift / ScratchHold.swift  # Old temporary files, at launch and hourly / files that are still needed
│   ├── FreeDiskSpace.swift / RunningCopies.swift  # Free space, asked anew at every look / other running copies of macshot
│   ├── Log.swift / PrivateTextScrubber.swift  # The one way to log, without names / takes names, paths and links out of a text
│   ├── CaptureTimingTrace.swift        # Times a capture (Debug builds, or the hidden default debugTimingTrace) into a bounded timing.log
│   ├── LastExit.swift                  # RunRecord: a file per process while it runs; one left behind means that run never quit
│   ├── AppPermission.swift             # Every permission macshot can ask for: what macOS says about it, what a button beside it can do
│   ├── OwnLog.swift / DiagnosticsReport.swift / DiagnosticsSettings.swift / DiagnosticsCollector.swift  # Copy Diagnostics: this run's log lines / pure: values to text / the settings it may show / what reads this Mac
│   ├── Recordings/                     # The recording library: the list of takes read from their folders, search, facts and pictures, the way to the Trash, the optional clean-up
│   ├── MediaExportPace.swift           # Pure: frames per second and time left of a running export
│   └── SaveDirectoryAccess.swift       # Security-scoped bookmark for save directory
│
├── Upload/
│   ├── UploadPayload.swift             # Streamed upload bodies (chunking, incremental SHA256, multipart on disk)
│   ├── ImgbbUploader.swift             # imgbb image upload
│   ├── GoogleDriveUploader.swift       # Google Drive OAuth2 upload
│   └── S3Uploader.swift               # S3-compatible upload
│
├── UI/
│   ├── RecentCapturesMenu.swift        # Rows of the Recent Captures submenu, by history id
│   ├── StatusMenuHotkeys.swift         # Hands the global shortcuts to the menu bar menu while it is open
│   ├── SpeakerNotes/                   # Notes above every app that no take shows: controller, panel, text view, scroller (pure), settings
│   ├── Overlay/
│   │   ├── OverlayView.swift           # Base canvas: selection, drawing, annotation rendering, input routing
│   │   ├── OverlayView+Popovers.swift  # Popover factories + auto-redact/translate action helpers
│   │   ├── RecordingHUDPanel.swift     # Recording bar: stop, pause/resume, mark, time, microphone, restart, discard, drag handle
│   │   ├── RecordingHUDLayout.swift    # Pure layout of the bar; its width never changes during a take
│   │   ├── RecordingHUDHintPanel.swift # The line next to the bar (tooltips don't show for a background app)
│   │   ├── RecordingMicrophoneView.swift  # Microphone glyph and level meter in the bar
│   │   ├── RecordingStatusItem.swift   # Menu bar item during a take: elapsed time, click to stop, right-click menu
│   │   ├── SelectionBorderOverlay.swift  # Click-through border around the recorded area
│   │   ├── TakeWindowRole.swift        # NSWindow.takeRole: what a window of macshot's is to a take
│   │   ├── PreSelectionPresetButton.swift  # The active ratio or size, named before there is a selection
│   │   ├── RecordingHiddenAppsView.swift / HoverObserver.swift  # How many never-recorded apps are open / hover for a background app
│   │   ├── MouseHighlightOverlay.swift # Click highlights during a recording
│   │   ├── KeystrokeOverlay.swift      # Pressed keys during a recording (event tap)
│   │   ├── WebcamOverlay.swift / WebcamPlacement.swift  # Webcam bubble + its pure geometry/persistence
│   │   ├── OverlayView+ScrollCapture.swift  # The overlay while a scroll capture runs, and what its keys do
│   │   ├── ScrollCaptureControls.swift # Everything a scroll capture takes from the rest of the Mac (bar, keys, pointer) and gives back
│   │   ├── ScrollCaptureHUDView.swift / ScrollCaptureHUDLayout.swift / ScrollCapturePreviewPanel.swift  # Its bar / pure: where everything in it sits / live preview
│   │   ├── OverlayView+WindowSnapping.swift    # Window detection + snap highlight drawing
│   │   ├── OverlayView+SnappedWindow.swift    # A window snap's own capture: waiting for it, showing it, exporting it
│   │   ├── OverlayView+Redaction.swift / OverlayView+Censors.swift  # Automatic redaction: buttons, notices / covers made again after a change
│   │   ├── OverlayView+TransparentCover.swift  # Beautify's background in the hole of a see-through censor, the note about JPEG
│   │   ├── OverlayView+MoveArea.swift  # Move Area on the canvas: when pixels are cut, picked, copied and deleted
│   │   ├── RedactionGate.swift         # Searches that still run, and the output that waits for them
│   │   ├── OverlayView+SavedSettings.swift    # Rereads every remembered drawing setting when a pooled overlay starts a capture
│   │   ├── OverlayPool.swift           # The overlays kept warm for the next capture, one per display
│   │   ├── CaptureMagnifier.swift      # Pixel magnifier of a capture: keys, aim, copying; one for all displays (+ MagnifierColorFormat, MagnifierRenderer, MagnifierPanelView, OverlayView+Magnifier)
│   │   ├── OverlayWindowController.swift       # One per screen: fullscreen borderless overlay window
│   │   ├── OverlayKeyboardFocus.swift  # After another app activates: which overlay, if any, takes the keyboard back, and which app gets the focus afterwards
│   │   ├── CrossScreenStitch.swift     # A selection spanning displays, on the starting display's pixel grid
│   │   └── ColorWheelRenderer.swift    # Radial color wheel for right-click quick color pick
│   │
│   ├── Editor/
│   │   ├── EditorView.swift            # OverlayView subclass: NSScrollView mode, no selection chrome
│   │   ├── DetachedEditorWindowController.swift  # Standalone editor window (resizable, titled)
│   │   ├── EditorTopBarView.swift      # NSView with crop, rotate, flip, zoom buttons
│   │   ├── OpenEditorIdentity.swift    # Which open editor shows a history entry; the last capture for Edit Last Capture
│   │   ├── QuarterTurn.swift           # A quarter turn of the picture and of each annotation type
│   │   ├── PictureFlip.swift           # Flips of the picture and of everything drawn on it; words that a shape covers in part become a picture
│   │   ├── PictureResize.swift / ResizedLabel.swift  # Another size for the picture and everything drawn on it / labels, which keep their lines
│   │   ├── EditorFit.swift             # The one fit of the picture between the editor's toolbars
│   │   ├── EditorDragHandleView.swift  # Top-bar handle: drag the edited image out as a file, click to copy
│   │   ├── CenteringClipView.swift     # NSClipView subclass that centers document when smaller than clip
│   │   ├── VideoEditorWindowController(+Export).swift  # Studio video editor window, actions, exports
│   │   └── Video/                      # Editor document, playback, planner, exporter (+ resolution menu, result reporting), inspector, stage, timeline
│   │
│   ├── Toolbar/
│   │   ├── ToolbarDefinitions.swift    # ToolbarButtonAction enum, ToolbarButton struct, ToolbarLayout constants
│   │   ├── ToolbarButtonView.swift     # NSView for a single toolbar button (hover, press, selection states)
│   │   ├── ToolbarStripView.swift      # NSView container for horizontal/vertical button rows
│   │   ├── ToolbarDragHandleView.swift / ToolbarMover.swift / ToolbarPlacement.swift  # The grip of a strip / where the user put it (never saved) / pure: where it may go
│   │   └── ToolOptionsRowView.swift    # NSView-based tool options bar (sliders, segments, text formatting)
│   │
│   ├── Tools/
│   │   ├── AnnotationToolHandler.swift # AnnotationToolHandler + AnnotationCanvas protocols, shared helpers
│   │   ├── PencilToolHandler.swift     # Freeform draw with Chaikin smoothing
│   │   ├── MarkerToolHandler.swift     # Highlighter (semi-transparent wide stroke)
│   │   ├── LineToolHandler.swift       # Straight line with 45° snap
│   │   ├── ArrowToolHandler.swift      # Arrow with styles (single, thick, double, open, tail)
│   │   ├── RectangleToolHandler.swift  # Rectangle with corner radius, fill style, line style
│   │   ├── FilledRectangleToolHandler.swift  # Opaque filled rectangle (redact)
│   │   ├── EllipseToolHandler.swift    # Ellipse with fill style
│   │   ├── PixelateToolHandler.swift   # Censor: solid, erase, scramble, transparent, pixelate, blur (`CensorMode`)
│   │   ├── HighlightToolHandler.swift  # Spotlight: dims what is outside
│   │   ├── MoveAreaToolHandler.swift   # Frames a part of the screenshot; dragging it cuts and moves its pixels
│   │   ├── LoupeToolHandler.swift      # Click-to-place 2x magnifier
│   │   ├── MeasureToolHandler.swift    # Pixel ruler with 45° snap
│   │   ├── NumberToolHandler.swift     # Auto-incrementing numbered circle
│   │   ├── StampToolHandler.swift      # Emoji/image stamp + StampEmojis data
│   │   ├── ScopedUndoTextView.swift    # NSTextView with view-owned undo history
│   │   └── TextEditingController.swift # Text tool: NSTextView lifecycle, formatting, commit, cancel
│   │
│   ├── Popover/
│   │   ├── PopoverHelper.swift         # Static helper for showing/dismissing NSPopovers
│   │   ├── ColorPickerView.swift       # Custom color picker: swatches, HSB gradient, opacity, custom slots, hex entry
│   │   ├── ListPickerView.swift        # Reusable list picker with checkmark selection
│   │   ├── EmojiPickerView.swift       # Emoji grid with category tabs
│   │   ├── ResizeImagePopoverView.swift  # Width, height or percent for the editor's picture
│   │   ├── GradientPickerView.swift    # Beautify gradient style swatch grid
│   │   └── MeasureScalePopoverView.swift  # Measure tool "Set Scale" popover
│   │
│   └── Windows/
│       ├── PinWindowController.swift          # One pin: its window, its menu, applyOptions(to:)
│       ├── PinBoard.swift / PinOptions.swift / PinGeometry.swift / PinView.swift  # All pins: what is on screen, the Pins menu, the next launch / opacity, locked, hidden / pure: place and scale / picture, controls, scrolling
│       ├── Recordings/                        # The Recordings window, joining takes, and the library's rows in Settings
│       ├── FloatingThumbnailController.swift  # Auto-dismiss thumbnail after capture
│       ├── SettingsWindowController.swift     # Settings: General, Capture, Shortcuts, Tools, Recording, Uploads, Permissions, About
│       ├── PermissionSettingsView.swift / MissingPermission.swift  # Settings › Permissions: only reads, again while it is on screen / the one alert for something a missing permission stops
│       ├── CopyDiagnosticsView.swift          # The button in Settings › About
│       ├── SaveOptionsView.swift              # Format (PDF only here) and size for this one file, in every save panel for a picture
│       ├── OCRResultController.swift          # Text recognition results window with translation
│       ├── RedactionSettings.swift            # The redaction rows of Settings
│       ├── CleanRecordingSettingsView.swift / NeverRecordedAppsView.swift / RecordingFormatSettings.swift  # Rows of Settings › Recording: what recordings leave out, the app list, codec and size
│       ├── FloatingHintPanel.swift            # Tooltips of previews and pins, as child windows, so no capture can have one
│       ├── ColorCopyToastController.swift     # "Copied #…" next to the pointer
│       ├── HistoryOverlayController.swift     # Recent captures visual overlay panel
│       ├── HistoryMarks.swift / Combine/      # Captures marked there to be combined / the Combine Captures window
│       ├── UploadToastController.swift        # Upload progress/success toast; failure toasts; button notices
│       ├── FailureToastQueue.swift            # Failure toast turns: failures at once, notices never cover them
│       ├── RecoveredRecordingsNotice.swift    # Launch notice for recovered takes: Open / Show in Finder
│       ├── AudioMergeController.swift         # The "Ask each time" panel for a take's two audio tracks (the merge: RecordingAudioMerge)
│       ├── MediaExportProgressController.swift  # Export progress window, owned by the export (outlives its editor)
│       ├── CountdownView.swift                # Countdown number disc
│       ├── CountdownPanel.swift               # Non-activating countdown panel + "Press Esc to cancel" hint
│       └── PermissionOnboardingController.swift  # First-run permission guide
│
├── Info.plist
├── Assets.xcassets/
└── Base.lproj/Main.storyboard

macshotOCRService/                      # macshotOCR.xpc target, embedded in Contents/XPCServices
├── main.swift                          # NSXPCListener; serial Vision reads; exits on stuck request or dropped connection
└── Info.plist                          # XPCService / ServiceType = Application
```

### Component Overview

#### AppDelegate — Entry Point & Orchestrator
- NSStatusItem in menu bar with "Capture Screen", "Recent Captures", "Settings...", "Quit"
- Registers global hotkey via HotkeyManager
- On trigger: ScreenCaptureManager captures all screens → creates one OverlayWindowController per screen
- Implements `OverlayWindowControllerDelegate` — handles confirm, cancel, pin, OCR, recording, scroll capture, upload, delay
- Manages: `overlayControllers[]`, `thumbnailControllers[]`, `pinBoard`, `ocrController`, `recordingEngine`, `countdowns`, `scrollCaptureSession` (`ScrollCaptureCoordinator`)

#### OverlayView — The Main Interaction Surface
The core canvas view. Handles selection state machine, annotation rendering, input routing, and toolbar positioning. Tool-specific creation/update/finish logic is delegated to `AnnotationToolHandler` implementations in `UI/Tools/`.

**State machine:** `idle` → `selecting` → `selected`

**Rules with their reasons:** window captures, captures without an overlay, the magnifier, pooled overlays, redaction, editors and history, Join lines and temporary files are described in [docs/capture-internals.md](docs/capture-internals.md). Read the matching section before changing one of them: each rule there is one whose breakage is hard to see.

**Zoom system:** 0.1x–8x (min 1.0x in overlay, 0.1x in editor), scroll/pinch to zoom, pan while zoomed, clickable zoom label

**Toolbars:** Real NSView-based toolbar strips (`ToolbarStripView` + `ToolbarButtonView`) positioned by OverlayView. Tool-specific options in `ToolOptionsRowView` with real NSSlider/NSSegmentedControl/NSButton controls. Popovers use `NSPopover` via `PopoverHelper`.

**Editor mode (EditorView subclass):** `EditorView` is a subclass of `OverlayView` that overrides behavior via clean override points. Uses NSScrollView for zoom/pan/centering. The old `isDetached` flag is removed — use `isEditorMode` computed property instead. `VideoFrameCanvas`, the canvas for drawing on a video frame, subclasses `EditorView` in turn: `offers(_:)`, `canvasGrows` and `placeForAddedImage(of:)` are its override points.

**CRITICAL — Overlay vs Editor coordinate rules:**
- **Never use `bounds` for image-to-pixel mapping.** Always use `captureDrawRect` (returns `bounds` in overlay, `selectionRect` in editor).
- **Never use raw view-space points for annotation positions.** Always convert via `viewToCanvas()` first.
- **Never call `viewToCanvas()` on a point that's already in canvas space.** `startAnnotation(at:)` receives canvas-space points — don't double-convert inside it.
- **When positioning NSViews (e.g. NSTextView for text tool),** convert canvas coords back to view coords via `canvasToView()`.
- **`compositedImage()`** renders at `captureDrawRect.size`, not `bounds.size`.
- **`sourceImageBounds`** for pixelate/blur/loupe must be set to `captureDrawRect`, not `bounds`.
- **For Vision API region crops** (OCR, barcode), draw the screenshot at `captureDrawRect` size, not `bounds` size. Automatic redaction reads the original pixels instead, in pieces (`AutoRedactor.Region`).
- **Outputs are pixel-exact.** Everything rendered from the selection uses `pixelSnappedSelectionRect` (Copy, pins, Open in Editor, editable history's raw image and its annotation offsets, the cross-display stitch). Turn a snapped length into pixels with `OverlayView.pixelCount` (rounds; truncating made 0.99999… a missing row). Read an image's pixels with `NSImage.backingCGImage`: `cgImage(forProposedRect: nil, …)` can hand back a copy re-rendered at 2x the points when the pixel size isn't the multiple it expects (300 dpi files), which halves an export. `HistoryImageSnapshot.Image` (every copy, save, upload, project and history write) and `ImageEffects` read it too. Redraw pixels in `CGImage.rgbaContextColorSpace`: a gray or CMYK file has no RGBA context of its own. Annotations that move with the image under them (hand-over to the editor or to history, crop, growth) use `Annotation.moveWithImage`, which takes a two-circle loupe's source along. Copy pixels at whole-pixel offsets with interpolation `.none`; canvas growth grows by whole pixels.
- **Cursor management** is fully imperative (no cursor rects) via `updateCursorForPoint()` + `mouseMoved`. Each window only sets cursors when the mouse is actually over it (prevents cross-window flicker on multi-monitor).

**Drawing pipeline in `draw(_:)`:**
1. Background: screenshot image (full-screen in overlay, centered in editor via NSScrollView)
2. Dark overlay mask (except inside selection) — skipped in editor
3. Selection rectangle with 8 resize handles — skipped in editor
4. Annotations rendered with cached composite when not actively drawing
5. Toolbars positioned (real NSView subviews, not drawn inline)
6. Overlay error message and the hovered toolbar button's tooltip

The editor's zoom readout (`EditorTopBarView`) and the resolution box are real views, and the recording and scroll-capture HUDs are separate `NSPanel`s (`RecordingHUDPanel`, `ScrollCaptureHUDPanel`): `draw(_:)` draws none of them.

#### Tool Handler Architecture
Each annotation tool's creation logic (start/update/finish) is extracted into an `AnnotationToolHandler` implementation. OverlayView dispatches through `toolHandlers[currentTool]` in `startAnnotation`, `updateAnnotation`, `finishAnnotation`.

**`AnnotationCanvas` protocol** — the interface tool handlers use to access OverlayView state (colors, stroke width, annotations, undo stack, snap guides, etc.) without coupling to the full class.

**`TextEditingCanvas` protocol** — additional interface for `TextEditingController` to access coordinate transforms and commit annotations.

Tools not extracted (handled directly in OverlayView): `select` (annotation interaction system), `colorSampler` (touches private color state; its pixel lookup is in `OverlayView+Magnifier.swift`), `crop` (editor-only image manipulation), `text` start/click detection (but all formatting/commit/cancel logic is in `TextEditingController`).

**Text still in the box is not an annotation until `commitTextFieldIfNeeded()`.** Toolbar buttons and the editor's top bar are views of their own, so a click on them never reaches the canvas's mouseDown commit. Anything that renders, hands off or rewrites the canvas commits first: `handleToolbarAction` does it for the actions in `actionNeedsCommittedText` (outputs and canvas rewrites), and so do the Save menu items, flips, the overlay controller's `captureRegion`/`captureImageForSave`/detach, and the editor's `captureHistorySave` and `closeNeedsConfirmation` (asked by `windowShouldClose`; it commits before `isDirty()`, so typing triggers "Save changes?"). A new output path must do the same. Toolbar Undo and Redo commit only a re-edit (`TextEditingController.isReEditing`): a new label is in neither the annotations nor the undo stacks, so its box stays open while the step before it is replayed. A click acts on its own event's modifier flags, never `NSEvent.modifierFlags`. Re-edit a label only through `editTextAnnotation(_:)` → `TextEditingController.beginEditing`: the label leaves `annotations` while its box is open, commit writes the new text into the same object as one `.propertyChange`, cancel puts it back at its old index, and `dismiss()` forgets it so a pooled overlay can't restore it into the next capture.

#### Annotation — Data Model + Drawing
Class (not struct) with `clone()` for safe copying. Lives in `Model/Annotation.swift`.

**Tools (AnnotationTool enum, 20 cases):**
```
pencil, line, arrow, rectangle, filledRectangle, ellipse, marker,
text, number, stamp, pixelate, blur, measure, loupe, select,
translateOverlay, crop, colorSampler, highlight, moveArea
```

**Each annotation draws itself** via `draw(in:)`. Has `hitTest(point:threshold:)`, `move(dx:dy:)`, `isMovable`, `boundingRect`, `drawSelectionHighlight()`.

#### Editable projects (`.macshot`)
- `MacshotProjectFile` writes a binary plist (`MacshotProjectArchive`): raw PNG + point size, annotations JSON (same serializer as history), edit state JSON, flattened PNG. Field names are the file format: add optional fields, never rename them. Every field decodes leniently.
- Save Project (⇧⌘S) / Save Project As (⌥⇧⌘S) are File-menu actions answered by the editor window's delegate; the top-bar button does the same. Snapshot the editor (`captureProjectSave`) before showing a panel; writes go through `MediaExportCoordinator` + `AtomicMediaSave`.
- Opening (Finder, Open..., `macshot://open?file=`) decodes off the main thread. If any annotation or the edit state can't be restored, the flattened copy opens unlinked so a save can't overwrite the project with a flat image. One window per project (`focusEditor(forProjectURL:)`).
- A linked editor shows the file name, proxy icon and dirty dot; Save & Close writes the project instead of history.

#### Measure scale
- `OverlayView.measureCalibration` is image-wide (stored in `CaptureEditState.measureCalibration`) and mirrored onto each measure annotation's `measureCalibration` so it draws alone. Change it only through `setMeasureCalibration(_:)`: it relabels every measure line and is one `.measureCalibration` undo entry.

#### DetachedEditorWindowController — Standalone Editor
- Opens from overlay ("Open in Editor Window" button) or from thumbnail/pin "Edit" action
- From the overlay it gets `OverlayWindowController.editorHandoff`: `captureSelectedRegionRaw()` (or the cross-display stitch) and the annotations moved by the snapped origin. Never crop the screenshot again for it: that resampled every pixel (#525).
- Creates: NSScrollView → CenteringClipView → EditorView (documentView)
- The document view is the image plus `OverlayView.editorDocumentMargin` on every side (bounds origin `(-m, -m)`), so canvas coordinates still equal view coordinates and the image stays at (0, 0). Resize it only with `layoutEditorDocument(forImageSize:)`. Handles past the image edge are clickable there (`pointHitsAnnotationInteraction`), nothing new is drawn outside the image, and annotation content is clipped to the export area (`clipToEditorCanvasContent`).
- Container view holds scroll view + EditorTopBarView
- `chromeParentView` set BEFORE `applySelection` so toolbars go in container (not document view)
- Static `activeControllers[]` array keeps instances alive; switches activation policy to `.regular` when open, `.accessory` when all closed

#### Recording pipeline
- `AppDelegate.beginRecording` puts up the chrome (`RecordingHUDPanel`, `SelectionBorderOverlay`, and when enabled `MouseHighlightOverlay`, `KeystrokeOverlay`, `WebcamOverlay`) and says which of these overlays are part of the picture: the click, keystroke and webcam windows are, except in a take that opens in the editor with "Editable pointer", which redraws them from recorded data (the camera then records to its own file).
- `RecordingEngine` runs the SCStream and microphone samples on one serial queue into `MP4WriterSession` (which owns the AVAssetWriter); `RecordingSessionStore` gives each take its durable folder, and `CursorTelemetryRecorder` writes `cursor.mstl` beside the MP4.
- A take that doesn't open in the editor gets a copy with its microphone and system audio mixed into one track (`RecordingAudioMerge`, setting `recordingAudioMergeMode`). The original keeps both tracks, and an editor take is never merged.
- `AppDelegate.performTakeAction(_:from:)` carries out everything done to a running take: stop, pause, mark, restart, discard.
- `RecordingExclusions` makes every filter of a take. **Read [docs/recording-internals.md](docs/recording-internals.md) before changing what a take leaves out, its codec or size, or the speaker notes.** A window of macshot's that must not be in a take sets `takeRole` where it is made.

### Protocols

```
OverlayWindowControllerDelegate  — OverlayWindowController → AppDelegate
OverlayViewDelegate              — OverlayView → OverlayWindowController / DetachedEditorWindowController
PinWindowControllerDelegate      — PinWindowController → PinBoard
AnnotationToolHandler            — Tool creation/update/finish lifecycle
AnnotationCanvas                 — OverlayView state interface for tool handlers
TextEditingCanvas                — Coordinate transforms + annotation storage for TextEditingController
```

### Video editor (Studio)

**Read [docs/studio-internals.md](docs/studio-internals.md) before changing Studio.** It has the map of its files, the draw order, its three clocks, and the rules for inserts, sound, voiceover, webcam layouts, looks and exports. Here is what everything else in the app has to know.

The video editor is built around `VideoEditorDocument` (one `VideoProject`: timeline edits plus the look — frame/background, pointer, click sounds, zoom, keystrokes, camera, captions). Views observe it; they never keep copies. Undo is a stack of encoded project snapshots; group continuous interactions with `beginGesture()`/`endGesture()`. Projects autosave beside a recording (`<take>.project.json`) or in `VideoProjects/` for other files, and decode leniently.

- **One render path.** `VideoRenderPlanner` builds every composition (preview and all exports) and the compositor renders `VideoSceneSnapshot` through `VideoSceneRenderer`: color and censors in content space → placed on the canvas → camera (zoom, with motion blur) → texts, overlays, drawings → clicks and pointer → webcam → texts, overlays and drawings that lie on a webcam filling the picture → keystrokes and captions → inserted clips, pictures and cards → fade of the whole edit. Preview only lowers the render scale. Don't add effects to one path only.
- **Recorded pointer data.** Every take writes `cursor.mstl` (`CursorTelemetry`) beside the MP4. Takes that open in the editor with "Editable pointer" hide the system cursor from ScreenCaptureKit and exclude the click/keystroke/webcam overlay windows; the editor redraws them. Any other destination keeps them in the pixels. Telemetry is host-clock based and anchored to the writer's first frame (`MP4WriterSession` `onSessionStart`); pauses are removed exactly like the writer removes them. Telemetry and camera failures never affect the screen recording.
- **Keystrokes never hold more than the take's mode.** The Show Keystrokes mode is read once when a take starts and filtered at the source (`KeystrokeCapturePolicy`, applied in `KeystrokeOverlay.press(from:mode:pillShowsAll:)` before `onKey`): Shortcuts Only keeps key combinations and special keys (the named keys in `KeystrokeTimeline.commandSymbols`: Return, keypad Enter ⌤, arrows, F1–F20, Help…) with their text and stores every other press as timing only (no text, key code 0, no modifiers; the key code and Shift could rebuild the text). Key text is the event's Unicode string, read once with a bounded buffer (`KeystrokeOverlay.typedUnits(of:)`: the event reports its full length, and a text expander posts up to 20 UTF-16 units in one key-down). No control character is ever recorded or shown: ⌃ with U+0001–U+001D shows the character 64 above (⌃C is "C"), ⌃ with another control character (⌃- types U+001F) is named from the keyboard layout, which the tap reads on the main run loop, and a press with no key cap left is not stored in either mode. A combination is ⌘ or ⌃, or ⌥ with a named key (⌥←, ⌥⌫, ⌥Space); ⌥ alone types ordinary characters on many layouts (⌥L is "@" on German), so those are typing. `KeystrokeTimeline.isShortcut` is that one rule for the record, the live pill (which non-editable takes keep in their pixels) and Studio's "Shortcuts only". The times keep auto zoom on typing and hide-while-typing working. A new Studio project (`VideoEditorDocument.initialLook`) never starts more revealing than the take: a take whose header states Shortcuts Only (`keystrokeMode`) starts with "Shortcuts only" on, while All Keystrokes takes and files without a mode (they may hold typing: `keystrokesIncludeTyping` is true) keep the remembered or default choice, so a remembered "Shortcuts only" keeps their typing out of exports. Only the user's choice is remembered: the "Shortcuts only" a Shortcuts Only take turns on by itself never is (`VideoEditorDocument.lookToRemember`), or every default take would hide the typing of the next All Keystrokes take. Never rewrite existing `cursor.mstl` files.
- **Clicks between polls.** Buttons are polled every 8 ms; a trackpad tap usually presses and releases between two polls. `PointerSampler` compares the window server's left/right press counts (read before the states, no permission needed) and adds the clicks the states missed at the press time the window server reports. Resuming a paused take forgets the counts.
- **Time-dependent motion is precomputed and pure.** Cursor smoothing (`CursorMotion`) and the camera path (`CameraPathBuilder`) are sampled deterministically so scrubbing, playback and export produce identical frames. Motion-blur averaging must weight alpha only (Core Image color matrices are unpremultiplied).
- **Clicks land on target.** Smoothing yields to the recorded pointer around clicks (`CursorClickSnap`): it eases onto it before each press (lead-in `max(0.12, 5/ω)` s, so it never darts faster than the hand), is pinned to it while a button is down, and the spring resumes from there at the hand's recent speed. Read positions through `CursorTrack.position(at:)`, never `xs`/`ys` directly.
- **Webcam.** When the camera records separately, `VideoCompositionBuilder` adds its track in lockstep with every cut/speed/freeze piece. Anything that is glued to the recording asks `VideoSceneSnapshot.recordingCamera(at:laidOut:)` where the recording is: a webcam layout moves it aside.
- **Preview player items.** `VideoEditorPlayback` swaps its `AVPlayerItem` only when the structure of cuts, speeds, freezes and inserts (`topologyKey`) or of the added sounds (`soundTopologyKey`) changes, when it moves between the plain source and a composition, or when there is none; trim and visual edits only replace the composition. Only cut, speed and freeze edits carry `.timing` from timeline drags (`VideoTimelineView.dragChange`). During a gesture (`VideoEditorDocument.isInGesture`) swaps are at least `gestureSwapInterval` (150 ms) apart and the gesture's end swaps once; `itemGeneration` counts swaps for tests. Swaps resume through `seek(toSource:)`, and a requested play waits for the seek (`playAfterSeek`), at the window's preview rate (1x/1.5x/2x, never applied to exports).
- **Timeline follows the playhead only until the user takes over (#506).** Moving the view sideways stops following: a scroll, a live scroll (gesture, momentum, scroller drag), an item or trim drag that autoscrolls, zooming around the pointer. Judge by the clip view's x origin, never by event deltas: a vertical scroll to see other lanes and a click on an item must keep following, and a page playback makes mid-gesture is not the user's. Play, explicit seeks (`seekAndReveal`) and the playhead returning into view resume it. Ticks only page forward (`PlayheadFollowPolicy`), also to a playhead already past the edge (the window narrowed); never add a tick-driven scroll that can move backward. Route user seeks through `seekAndReveal` and user play through `startPlayback`; an item swap's resume must not reveal. The zoom keys anchor at the playhead only while it is on screen (`zoomAnchor`).
- **Esc never cancels an export.** It leaves Crop, then deselects (`escapeAction`); cancelling belongs to the progress panel, which an editor's export keeps above its window (`MediaExportProgressController.show(for:above:)`, a child window detached when the editor closes) so its Cancel can't end up behind the editor. A capture that hides macshot's windows leaves a child to its parent (`AppDelegate.windowsToStash(from:)`): ordering a child out detaches it, and it would come back behind.
- **Remove Pauses.** Transcribes on device (cached per window), plans cuts with `PauseTrimmer` and flags them `VideoCutSegment.isAutomatic` (a re-run replaces them; Restore or Undo removes them). One run at a time; Restore cancels a run in progress. Hesitations come from the recognizer language's list, which must hold only sounds that are not words in that language (English "um" is Portuguese "a"), nor the informal "yes" (嗯, 어, ừ). Planned cuts lose any part that overlaps what the viewer must see or hear: recorded pointer travel, clicks or keystrokes (`activityRanges`), frames that visibly change (`ScreenChangeDetector`, which reads only the planned cuts plus 2 s before each, inside the edit's crop; changes close together are one stretch, `changeBridge`, so slow typing nobody recorded stays whole), the user's texts, zooms and freezes (`editRanges`), and transcript chunks the recognizer gave up on (`Transcript.unrecognized`, error 203). Keep these guards for anything that cuts automatically, and fail the run when frames can't be read: an unreadable video must never pass for a still one.
- **Visual checks (screenshot editor).** `scripts/probe-annotation-workflows.sh` builds the real editor into an isolated sandboxed app, drives the Select tool, editing past the canvas edge, measure scale, `.macshot` save/reopen, text still being typed (close prompt, re-edit undo), covers with round corners or a hole (alone and with Beautify), a PDF and its text, the save options, resizing, Move Area, Option-drag, label styles, the locked ratio in three toolbar looks and combining with synthesized events, prints PASS/FAIL, and renders its own windows to PNGs in its container. Every run starts with the shipped settings. It works while the screen is locked; no window is key then.
- **Visual checks.** `scripts/probe-video-editor.sh` builds the real editor into an isolated app; with `-D VIDEO_EDITOR_PROBE` it accepts scripted commands (`PROBE_COMMANDS` file) and renders in-process snapshots, including the preview frame. `timeline` reports the timeline's scroll origin, follow state and player item count; `scroll <dx> [dy]` live-scrolls the timeline like a trackpad gesture, `wheel <points>` hands it a scroll-wheel event, and `windows` lists the editor's child windows (an export's progress panel) and visible panels. A new source file the editor needs must be added to the script's source list (types the probe stubs, like `ToolbarLayout`, get their additions in `scripts/probe-video-editor.swift`). `scripts/make-studio-fixture.swift` generates a synthetic recording with pointer data.
- **Visual checks (recovered recordings).** `scripts/probe-recovered-recordings.sh` builds the real app into an isolated sandboxed app with a fixture recording library and drives the launch notice: layout in every language, hidden off screen during captures, leaving unanswered, answered by a click or Open. It prints PASS/FAIL and renders its own windows to PNGs in its container.

### Undo/Redo

`UndoEntry` enum: `.added(Annotation)`, `.deleted(Annotation, Int)`, `.propertyChange(...)`, `.imageTransform(...)`, `.measureCalibration(...)`, `.annotationsChange(...)` (several annotations moved together, e.g. a multi-selection drag or nudge: one step), `.replaced(_:by:)` (one annotation in the place of another, e.g. an Erase censor where a moved area is deleted). An image transform that moves annotations (crop, flip, turn, resize, canvas growth) must store `annotationSnapshots` taken before it moves them; undo/redo restore them with the image. Stacks: `undoStack` / `redoStack`. Batch undo via `groupID` (e.g. auto-redact creates multiple annotations with same groupID, all undone together). The options row changes the selected annotation at once and stores one step for it later: whatever pushes an entry of its own calls `commitOptionChange()` first, or the two are undone in the wrong order.

**CRITICAL — transient `NSTextView` undo ownership:** `UndoManager` keeps undo-operation targets unowned. A disposable editable `NSTextView` that obtains the window's shared undo manager through the responder chain can therefore leave `_undoRedoTextOperation:` entries pointing at a deallocated view; the next Cmd+Z may crash in `_NSUndoStack popAndInvoke`. Every editable app-created text view with `allowsUndo = true` must use `ScopedUndoTextView` (or subclass it), never a plain `NSTextView`. Call `discardUndoHistory()` before removing and releasing an editing session. Read-only text views that cannot register editing actions are exempt. Do not move transient text editing back onto a window-level undo manager.

### Coordinate Systems
- **Overlay:** View coordinates = screen frame, bottom-left origin (AppKit)
- **Editor:** EditorView inside NSScrollView — `isInsideScrollView` makes all transforms identity. NSScrollView handles zoom/pan/centering.
- **ScreenCaptureKit:** Top-left origin, needs conversion from AppKit bottom-left for recording crop rects (`RecordingEngine.cropRect`). An area take records `RecordingConfiguration.capturedRect`: the selection snapped to whole pixels with even sides, so the crop equals the encoded size and nothing is resampled. `beginRecording` snaps once up front, so the border, HUD, overlays, camera placement and pointer data all use that rect (a reused webcam setup preview, set up for the selection, is refitted with `WebcamOverlay.setRecordingRect`); snapping is idempotent.
- **Annotation coords:** Always relative to the overlay/editor view — shifted when transferring between overlay and editor

### Persistence (UserDefaults)
- Drawing: `currentStrokeWidth`, `numberStrokeWidth`, `markerStrokeWidth`
- Text labels, the whole style picked last: `textFontSize`, `textFontFamily`, `textBold`, `textItalic`, `textUnderline`, `textStrikethrough`, `textAlignment` (left/center/right), `textBgEnabled` + `textBgColor`, `textOutlineEnabled` + `textOutlineColor`, `textGlyphStrokeEnabled` + `textGlyphStrokeColor`
- Combine Captures: `combineArrangement`, `combineSpacing`, `combineMatchesSizes`, `combineBackground` (0 none, 1 color, 2 Beautify; missing = color), `combineColor`
- Hotkey: `hotkeyKeyCode`, `hotkeyModifiers` (per slot: `HotkeySlot.keyCodeKey`/`modifiersKey`/`disabledKey`; nothing stored means the slot's default)
- URL scheme: `urlSchemeEnabled` (missing = off; read through `URLSchemeAccess.isEnabled`)
- Login: `launchAtLogin` is what the user wants, and the Settings checkbox shows it, so a click always turns it on or off; a note with "Open Login Items" says when `SMAppService.mainApp.status` disagrees (waiting for approval, or not in Login Items). `launchAtLoginRegisteredCopy` (machine-specific, never exported) records the copy last seen registered: bundle path plus team ID for Developer ID builds, else the code hash. At launch an installed copy (in an Applications folder) re-registers itself only when wanted, unregistered and not that copy, i.e. after a reinstall or a differently signed rebuild. The recorded copy found unregistered means the user removed it in System Settings: the preference turns off and nothing re-adds it; an item that opens at login turns it on. That reconciliation also runs when macshot quits (`reconcileBeforeQuit`, skipped within 10 s of the user's own click), so a removal made while a build from source ran is recorded before the next build, signed differently, looks like a reinstall. A DerivedData or worktree build never registers at launch or records itself. Only turning the setting off (checkbox or import) unregisters, and register/unregister errors go to `showFailureToast` (`LoginItemPolicy`).
- Output: `saveDirectory`, `quickCaptureMode`, `copyPathAfterSave`, `playCopySound` + `captureSoundVolume` (0–1, missing = full volume; read through `CaptureSound.volume`), `pinPlacement` (0 = screen center, 1 = original capture position; only overlay pins have a capture position), `doubleClickToCopy` + `doubleClickAction` (0 = copy, 1 = same as Enter; missing = copy), `markSavedImagesAsScreenshots` (missing = on), `windowCaptureIncludesShadow` (missing = on), `ocrJoinLines` (missing = off)
- Selection: `lastSelectionRect`, `lastSelectionScreenFrame` (written only when a capture is accepted: `OverlayWindowController.rememberSelection`), `rememberLastSelection`, `overlayOnPointerDisplayOnly` (missing = off: every display gets an overlay; read through `OverlayDisplayScope.pointerDisplayOnly`)
- Thumbnails: `showFloatingThumbnail`, `thumbnailStacking`, `thumbnailAutoDismissSeconds`
- Pins: `keepPinsAfterRestart` (missing = off); kept pins are in `Application Support/com.sw33tlie.macshot/Pins`
- Recording library: `recordingCleanupEnabled` (missing = off), `recordingCleanupDays` (missing or unusable = 30), `recordingCleanupIncludesEdited` (missing = off), never exported or imported: a settings file from elsewhere must not start moving recordings
- Diagnostics: `debugTimingTrace` (hidden; missing = on in Debug builds, off in Release; not exported)
- Image: `imageFormat` (png/jpeg/heic/webp/avif; a picture that is too long for WebP or JPEG is saved as PNG), `imageQuality` (0.0–1.0), `downscaleRetina` (bool), `clipboardIncludesImageFormat` (bool, opt-in: adds the configured format ahead of PNG/TIFF on the clipboard)
- Recording: `recordingFPS`, `recordingOnStop` (editor/finder/clipboard/save), `recordMicAudio` + `selectedMicDeviceUID`, `recordSystemAudio`, `recordWebcam` + `selectedCameraDeviceUID`, `webcamPosition`, `webcamShape`, `webcamSize`, `recordKeystroke` + `keystrokeShowAll`, `recordMouseHighlight`, `hideRecordingHUD`, `recordEditablePointer` (missing = on), `recordingAudioMergeMode` (merge/ask/separate, missing = merge) + `recordingAudioMergeMicVolume` and `recordingAudioMergeSystemVolume` (0–1, missing = 1), `recordingHideDesktopItems` (missing = off), `recordingHideNotifications` and `recordingHideMacshotWindows` (missing = on), `recordingExcludedBundleIDs`, `recordingVideoCodec` (`hevc`, missing = H.264), `recordRetinaAt1x` (missing = off). Speaker notes: `speakerNotesFontSize`, `speakerNotesScrollSpeed` (lines per minute), `speakerNotesOpacity`; `speakerNotesText` and `speakerNotesFrame` are never exported. `captureDelaySeconds` is also the recording countdown. There is no format key: Record GIF is chosen per take and converts the finished MP4.
- History: `historySize`, `keepRedactedCapturesEditable` (missing = off: a capture with a redaction is kept flattened)
- Redaction: `censorMode` (0 pixelate, 1 blur, 2 solid, 3 erase, 4 scramble, 5 transparent; missing = solid), `autoRedactCensorMode` (same values, a choice of its own), `redactTypeChoices` (kind → on/off, only what the user changed; the older forms are still read)
- Magnifier: `magnifierMode` (0 off, 1 press Option, 2 always; missing = 1), `magnifierColorFormat`
- Tools: `enabledTools`, `knownToolRawValues`
- Studio's panels: `captionLanguage` (spoken language of the captions, missing = the Mac's), `videoSpeedUpFactor` (Speed Up Idle Time and Typing, missing = 4)
- Features: `imgbbAPIKey`, `beautifyEnabled`, `beautifyStyleIndex`, `beautifyMode`, `beautifyPadding`, `beautifyCornerRadius`, `beautifyShadowRadius`, `beautifyBackgroundEnabled` (missing = on), `pencilSmoothEnabled`, `loupeSize`, `stampSize`, `translateTargetLang`
- Toolbar look: `hudAppearance` (dark/light/system, missing = dark), `toolbarAccentColor`, `toolbarIconColor`, `toolbarBgColor`
- Styles: `currentLineStyle`, `currentArrowStyle`, `currentRectFillStyle`, `currentRectCornerRadius`; `censorCornerRadius` and `highlightCornerRadius` (0 = square corners, also when missing)
- Measure: `measureInPoints`, `measureClampToSelection`, `measureScaleUnit` (last unit used in the scale popover)
- Studio: the look used last (`videoEditorLook`), saved looks and the export settings; the keys are in docs/studio-internals.md (What is stored)
- Picker: `presetColors` (hex list for the editable default swatches; unset means the shipped 12; capped at `PresetColorPalette.maxCount` (24) on save and load so the picker popover fits small displays)
- Upload: `uploadProvider` (imgbb/gdrive), `googleDriveRefreshToken`, `gdriveFolderName` (Drive destination folder, defaults to "macshot"), `uploadConfirmEnabled`, `s3VirtualHostAddressing` (missing = off: the bucket is in the path)

### Threading Model
- **Capture:** Displays are captured one at a time, the one under the pointer first (on macOS 26 `replayd` serializes concurrent screenshot requests and charges far more per queued request), on both ScreenCaptureKit paths (`ScreenCaptureManager.captureOrder`): when the rect path gives up part way, the content-filter path captures only the displays not yet handed to `onCapture`. Before macOS 26, where the content-filter path is the only one, it still captures every display at once and installs them as one batch. Each display's overlay is shown as soon as its capture lands; keyboard focus stays on the display with a selection, else the one under the pointer, and a partial failure falls back only for the displays not yet shown. Nothing may bring an overlay up on a display before its capture lands (overlay windows are in captures): Capture Last Area's selection waits for its display (`LastSelectionRestore`, checked after every install, bound to its capture session by `restoreLastAreaSession`). With "Show capture overlay only on the display under the pointer" (`OverlayDisplayScope`), every display is still captured but only one gets an overlay: the pointer's, or for Capture Last Area the display its area is on, which is then captured first. `performCapture` reads that request from `restoreLastAreaSession`: `startCapture` has already cleared `pendingRestoreLastArea`. One display or one window alone is captured with `only:` / `captureWindow(...)`, always with a deadline.
- **Recording:** SCStream output on background thread, main actor for state updates
- **Scroll capture:** Frames grabbed every 50 ms while scrolling (a mouse wheel animates without events) plus a settled capture after; matching and stitching in the `ScrollCaptureEngine` actor. Following the user, Auto Scroll and finishing are one task (`work`), so only one of them runs at a time. More in [docs/capture-internals.md](docs/capture-internals.md#scroll-capture)
- **OCR:** Accurate recognition runs in the `macshotOCR` XPC service, one request at a time; the fast fallback runs in-process on a serial GCD queue. Results to main
- **Upload:** URLSession background task
- **GIF:** Frame encoding on background thread
- **UI:** All drawing, state changes, and user interaction on main thread

## Features

### Core
- Multi-screen capture (one overlay per screen, pointer display first, each shown as it lands; optionally only the pointer's display dims)
- Rubber-band selection with 8-point resize handles; a tap of Option shows a pixel magnifier with the color under the pointer
- Window capture: a click on a window captures it by itself, with transparent corners and its macOS shadow
- Capture Active Window and Capture Full Screen Instantly: no overlay, straight to Quick Capture's output
- Full-screen capture (single click without drag)
- Remember last selection rectangle

### Annotation Tools (20)
Pencil, Line, Arrow, Rectangle, Filled Rectangle, Ellipse, Marker/Highlighter, Text (rich formatting), Number (auto-incrementing), Stamp/Emoji, Pixelate, Blur, Measure (pixel ruler, optional real-world scale), Loupe (2x magnifier), Highlight (spotlight), Select & Move (first toolbar button, V: marquee on empty space, never draws; arrow keys nudge the selection 1 pt / Shift 10 pt, one undo step per run), Move Area (drag a part of the screenshot somewhere else), Translate Overlay, Crop (editor only), Color Sampler

- **Line styles:** Solid, dashed, dotted
- **Arrow styles:** Single, thick, double, open, tail
- **Annotation rotation:** Rotate shapes via handle, Shift to snap to 90°
- **Bend control points:** Draggable cubic bezier curve on lines and arrows
- **Stamp tool:** Place emoji or custom images, load from file

### Output Actions
Copy to clipboard, Save to file (PNG/JPEG/HEIC/WebP), Pin (floating always-on-top), OCR with translation (30+ languages) and Join lines, Upload to imgbb or Google Drive (OAuth2), Remove background (VNGenerateForegroundInstanceMaskRequest), Open in editor, Beautify (30 gradient styles including 7 mesh gradients on macOS 15+), Flip horizontal/vertical, Rotate by quarter turns (editor)

### Advanced
- **Editor Window:** Standalone resizable window for post-capture editing, full annotation tools, zoom 0.1x–8x via NSScrollView
- **Video Editor (Studio):** trim, cut, speed, freeze; zooms (automatic too), texts, overlays, drawings; censors that follow what they hide, and a search for private text to hide (Find Private Information); intro and outro cards, joined clips and pictures; music, voiceovers, volumes, ducking, microphone clean-up, click and key sounds; webcam layouts, placement, background blur and removal; captions; saved looks; fades and color. Exports MP4, HEVC, ProRes (with transparency), GIF, sound alone and single frames, with presets and size limits, or uploads. 1x/1.5x/2x preview speed; Remove Pauses & Filler Words (keeps whatever moves or changes on screen, and the user's texts, zooms and freezes)
- **Screen Recording:** set up on the live screen; MP4 takes (Record GIF converts the finished take), configurable FPS (up to 120fps), system audio + microphone, webcam bubble, click highlights and keystroke overlays (redrawn and restyleable in Studio with "Editable pointer"), a selection border, a dimmed surround (not with "Hide recording controls") and a control HUD kept out of the capture, display kept awake while recording (not while paused)
- **Scroll Capture:** Automatic scroll detection + stitching to the very end of a page, vertical or horizontal (`ScrollCaptureStitcher` locks to the axis of the first strip it appends; Auto Scroll follows it). `ScrollFrameMatcher` matches only the columns that scroll, cancels fixed backgrounds and leaves out navbars (translucent too) and pinned boxes; `ScrollRowMatcher` tells the rows of a table or a log apart; `ScrollStitcher` shows headers, sidebars and bottom banners once. A frame that can't be placed is left out, and the bar asks the user to scroll back
- **Redaction:** Censor tool with Solid (default), Pixelate, Blur, Erase, Scramble and Transparent; All Text, PII, Faces and People cover what they find (`SensitiveTextDetector`: tokens, keys, passwords, cards, addresses, contacts…). Every output waits for a search that still runs
- **Barcode/QR Detection:** Live Vision detection with decoded payload, open/copy actions
- **Floating Thumbnail:** Stackable, draggable, auto-dismiss, quick actions
- **Screenshot History:** Local storage with thumbnails, "Recent Captures" menu, visual history overlay panel, Edit Last Capture
- **Delay Capture:** Configurable countdown (3s, 5s, 10s) that leaves the target app active; Esc cancels it from any app. A take counts down once, right before it starts
- **Color Opacity:** Adjustable per annotation via custom color picker
- **Smooth Pencil Strokes:** Toggle in settings
- **Zoom:** 0.1x–8x, scroll/pinch, pan, clickable label to edit percentage
- **Sparkle Auto-Updates:** Automatic update checks via Sparkle framework
- **Permission Onboarding:** First-run guide for granting Screen Recording permission

## Coding Conventions

- Pure AppKit, no SwiftUI except `BeautifyRenderer` which uses SwiftUI `MeshGradient` + `ImageRenderer` for mesh gradient rendering (macOS 15+ only, guarded with `@available`)
- **Use proper AppKit components:** NSPopover for popovers, NSView subclasses for toolbar buttons and strips, NSSlider/NSSegmentedControl/NSButton for controls, NSScrollView for editor zoom/pan, NSTextView for text editing. Avoid reimplementing standard UI components with manual `draw()` + coordinate hit-testing.
- **Strict concurrency:** CI builds with Xcode 16+ and `-Owholemodule` which enforces strict Swift concurrency. Any code using `@MainActor`-isolated SwiftUI APIs (e.g. `ImageRenderer`) must itself be `@MainActor`. Always mark classes/functions that touch SwiftUI rendering with `@MainActor`. Calling `@MainActor`-isolated methods (e.g. on AppDelegate) from non-`@MainActor` classes requires `MainActor.assumeIsolated { }`. **Local Debug builds do NOT catch these errors.** Before tagging a release, always verify with a Release build: `xcodebuild -scheme macshot -configuration Release build 2>&1 | grep "error:"`
- **Tool handler pattern:** New annotation tools should implement `AnnotationToolHandler` protocol in `UI/Tools/`, not add switch cases to OverlayView. The handler's `start`/`update`/`finish` methods use `AnnotationCanvas` to access shared state.
- Apple frameworks: ScreenCaptureKit, Vision, CoreImage, AVFoundation + Sparkle for auto-updates + Swift-WebP for WebP encoding
- SF Symbols for toolbar icons
- Minimal allocations during mouse tracking (reuse paths, avoid per-mouseMoved object creation)
- `[weak self]` in all closures to avoid retain cycles
- Tear down overlay windows and images promptly after capture
- UserDefaults for all preferences (no Core Data, no plist files)
- Annotation is a class (reference type) for mutation during drag/resize — use `clone()` for safe copies. **When adding new properties to Annotation, update four places:** the property declaration, `clone()`, `CodableAnnotation` in `AnnotationCodable.swift` (the struct field, `toCodable`, `fromCodable`, and a line in its `init(from:)`), and the census in `macshotTests/AnnotationPersistenceTests.swift`. The compiler won't catch a missing field — annotations silently lose data on clone or history reload — but the census test will: it reflects over every stored property and fails naming the new one. One with a position or a size must also follow the picture when it is turned (`turn(_:on:)`), mirrored and resized (`resize(x:y:pixel:)`).
- **Persisted models must decode leniently.** Swift's synthesized `init(from:)` requires a key for every non-optional property *even when it has a default value*, so adding a field silently breaks every file written by an older build. Any `Codable` type that is written to disk or UserDefaults needs a hand-written `init(from:)` using `decode(_:or:)` / `decodeOptional(_:)` from `Model/LenientDecoding.swift`, and arrays of them should decode through `LenientArrayDecoder` so one corrupt entry doesn't discard the file. This applies to `CodableAnnotation`, `CaptureEditState`, `ScreenshotHistory.IndexEntry`, and anything new that joins them.
- **History cleanup is conservative.** Missing or salvaged indexes do not establish orphanhood. `HistoryFileCleanup` only reclaims old unreferenced thumbnails/previews using a captured cutoff; captures, raw images, annotations and edit state remain for recovery. Explicit retention/deletion owns those files. Index identifiers must remain UUIDs, extensions must be recognized image types, and duplicate rows must be removed before enforcing retention.
- **History writes are transactions.** `HistoryImageSnapshot` owns composited/raw pixels and serialized annotations before enqueueing. `HistoryStorage` serializes saves, deletion and retention; a new immutable revision becomes current only after atomic index publication. Do not publish unwritten rows or delete the previous revision before success. Resolve preview URLs on the main actor, decode bounded pixels in ImageIO on the worker, and discard obsolete preview completions. Quit drains pending history writes.
- **Reopen editable history as a unit.** Use `loadEditableCapture`; if an existing sidecar or annotation cannot be restored, use the flattened capture rather than exposing raw pixels with an omitted annotation/effect. `AnnotationSerializer` still supports lenient salvage for callers that explicitly want it. `SavedCaptureValidation` validates embedded PNG dimensions before decoding, bounds saved numeric settings, and rejects impossible canvas geometry. Keep the full capture available when editable data exceeds these limits. See `docs/history-recovery.md` for the revision layout and downgrade limitations.
- **History queues retain a bounded amount of snapshot data.** Admission counts pixel buffers and serialized sidecars, with defaults of 512 MiB and 32 pending saves. A single oversized capture may save alone. Report saturation through the normal failed-save completion and visible error; never silently drop a queued capture or replace a committed revision. Release reservations on both success and failure before invoking the caller's completion.
- **Screenshot clipboard is image data only.** Never put a file URL on the pasteboard for a screenshot: it points into the sandbox, and Teams, Photopea and RDP clients prefer it over the image data but can't read it (#309, #393). PNG and TIFF are always present; the opt-in configured format (#373) is added first, never instead. `clipboardRepresentations` encodes the flavors concurrently from the same frozen pixels and keeps that order; only the clipboard PNG limits its filter search to UP|SUB (`encodeClipboardPNG`), file saves keep ImageIO's default. A newer copy supersedes a queued one, and a copy never overwrites a clipboard that changed after it was requested.
- **Image output carries its resolution.** Saved PNG/JPEG/HEIC/AVIF files, the clipboard PNG/TIFF and uploaded PNGs are tagged with `ImageEncoder.dpi(...)`: 72 per point of the capture's size, so 144 for Retina and 72 after "downscale Retina", as macOS `screencapture` writes. Untagged, a Retina capture pastes into Keynote, Pages, Word or Mail at twice its on-screen size. Pass `dpi:` to `encodeWithCGImageDestination` for any new user-facing image output. WebP has no resolution field and libwebp writes no ICC profile, so `encodeWebP` converts to sRGB before encoding; the ImageIO formats keep and embed the capture's own profile (Display P3).
- **Clipboard HTML is formatting-only.** Generate import markup through `ClipboardHTML` after local parsing with external entities disabled. Copy only supported tags and validated style values; never pass source markup, resource attributes, declarations or arbitrary CSS to AppKit's HTML importer. Apply rich-input byte limits before parsing and text limits before layout, preserving composed characters when truncating.
- **Editor saves keep their original state.** Capture the image, cloned annotations, edit state and editor revision together before showing a save panel or starting an asynchronous output. Save completion must not combine an older image with current annotations, overwrite an already submitted newer history edit, mark subsequent edits clean, or close the editor after failure.
- **Filename components are sanitized one by one.** Both rendered templates and direct recording names use `FilenameSanitizer`. Template expansion is one pass: window titles containing `{date}` or `{random}` stay literal. Preserve complete Unicode characters while capping UTF-8 length, and sanitize again at the direct recording boundary. A `/` in an image filename template creates subfolders (`FilenameFormatter.formatRelativePath`): every component is sanitized separately, empty/`.`/`..` components are dropped so saves stay inside the save folder, and `ImageSaveService.createSubfolders` only creates folders below an existing save folder. Slashes inside token values (window titles, app names) never create folders.
- **Notices never cover failures.** The failure toast is one slot. Information that loses nothing (an ignored macshot:// link, a refused shortcut) goes through `AppDelegate.showNoticeToast`, never `showFailureToast`: `FailureToastQueue` keeps a notice from replacing a visible failure; it waits, comes back if a failure pushed it off, and is worded when it goes up (nil drops it). Every toast sits in the same spot, so they take turns (`ToastVisibility`, applied by `AppDelegate.updateToastVisibility()`): Studio result and upload toasts and the image upload toast stay off screen while the failure toast is up, and the recovered-recordings notice (a panel of its own, the tallest) also waits for those. A Studio upload's error closes its progress toast and goes to the failure toast, never stays in a toast the next export's toast replaces. No toast is ever in a capture: all of them leave the screen while macshot captures or records (none is `.stationary`: an ordered-out one fades, for good while the display sleeps, and is in the picture until then), a toast that comes meanwhile starts off screen, and its auto-dismiss runs only while it is on screen. A toast that slides out is also dismissed on a timer: window animations stall while the display sleeps, and the failure toast frees its slot only in `onDismiss`.
- **Report failures the user can't otherwise see.** A capture that fails to save or a recording that produces no file used to disappear silently (a `#if DEBUG` log at most). Anything that can lose a user's capture must surface: `ImageSaveService.onFailure` is wired to `AppDelegate.showFailureToast(_:)` at launch, and the recording completion handler reports its error the same way. Never swallow such a failure into an ignored `false` completion.
- **Log through `Log`, never `Logger`, `OSLog`, `NSLog` or `print`.** `Log.<category>` (`capture`, `recording`, `export`, `ocr`, `hotkeys`, `history`, `ui`, `lifecycle`) uses the bundle id as subsystem, and Copy Diagnostics collects those lines. Mark a value `.public` only when it can't name the user, a file or anything typed or captured: errors as `Log.describe(error)` (domain and code; `localizedDescription` quotes file names), somebody else's text as `Log.scrub(text)`. `LogTests` reads the sources and fails on a line that breaks this. `PrivateTextScrubber` finds names by the quotation marks around them, and what stands beside a mark says whether it begins or ends a quotation; a language that quotes with other marks needs them in `enders`. When in doubt more goes, not less. It takes 1,000 characters of a text and drops the rest: a server can answer with any amount of it, and the patterns get slow.
- **Copy Diagnostics names nobody.** People paste it into public issues. A setting gets in only by being added to `DiagnosticsSettings`, as a switch, a number or one of its known choices; a folder, a device or a free text is `presence`, which only says "set". `DiagnosticsReport` takes numbers, enums and fixed words, and names the commit, never the branch. Never read `composedMessage` for it: macOS hands a process its own private log values in the clear.
- **Reading a permission never asks for it.** `AppPermission.currentState` uses only calls that can't prompt; `ask()` belongs to a click. A new permission is an `AppPermission` case, a new "needs a permission" alert a `MissingPermission` case. System Settings has its own names for some (macOS 27 calls Accessibility "Device Control and Data Access"): texts that send the user there say `whereInSettings`. `RunRecord.end()` stays the last statement of `applicationWillTerminate`.
- **Whatever lets an image out waits for its redactions.** A new way to copy, save, share, pin, upload or open a capture starts with `waitsForRedactions`, and whatever swaps the canvas image calls `remakeCovers()` ([docs/capture-internals.md](docs/capture-internals.md), Redaction).
- **A Screen Recording refusal ends the capture.** Never fall back to `CGWindowListCreateImage` after ScreenCaptureKit refuses (`ScreenRecordingPermission.classify`: `userDeclined`, or any failure while the preflight says no and nothing was captured yet in that attempt): without the grant it returns only the wallpaper and menu bar (gray on macOS 27). `performCapture` dismisses the overlays, clears `isReadyForScreenCapture` and shows onboarding, which asks for a relaunch instead of polling. Later captures open onboarding without asking ScreenCaptureKit again until the user goes back to Settings from onboarding (which allows another attempt) or relaunches. A ScreenCaptureKit capture that succeeds proves the grant (`screenCaptureKitProvedTheGrant`): it forgets the refusal and, if captures were still waiting for the grant, closes onboarding as granted and marks capture ready. Don't add a hard preflight gate to `canStartCapture`: the preflight can lag behind a grant the capture accepts (e4329e3).
- **A take is set up on the live screen and counts down once.** `OverlayWindowController.enterRecordingMode()` clears the frozen screenshot as scroll capture does (#206); the overlay dims outside the selection with `OverlayView.selectionScrimAlpha`. `SelectionBorderOverlay` draws the same scrim and border for the countdown and the take (it is excluded from the stream, but a screen share shows it, so with "Hide recording controls" the scrim goes when the take starts and only the border stays); it goes up before the overlay is dismissed and is reused, never rebuilt, so the dimming never blinks off. Capture Delay counts down before the freeze for screenshots only; Record Area and Record Screen skip it and count down once, right before the take (`CountdownPlan`), keeping the webcam preview and "Hide recording controls" (`TakeRequest`).
- **One countdown, never dropped.** `AppDelegate.countdowns` (`CaptureCountdownCoordinator`) owns the only countdown (`CaptureCountdown`, kind `.screenshot` or `.recording`) and routes all that can end it: Escape, a click, a record hotkey, `macshot://stop-recording` and Quit. `canStartCapture` is false while it exists; the record hotkeys toggle (`RecordHotkeyAction`: stop the take, or call off its countdown). It ends in exactly one of its two closures: a dropped countdown would keep its Escape binding and timer. Cancelling a screenshot countdown runs `abandonPendingCapture()` (pending flags, stashed windows, previews); cancelling a take's runs `abandonPendingTake()`.
- **macshot's own previews stay out of takes.** From the moment a take is requested until it ends or its countdown is called off, floating previews are held off screen (`FloatingThumbnailController.holdOffScreen`/`releaseOffScreenHold`, which also stops an editor close from sliding one back). Don't exclude the whole app from the stream instead: pins, editors and previews opened during a take must stay recordable.
- **Pins go through `PinBoard`, and nowhere else.** It alone puts a pin on the screen or takes it off (`settle(_:)`). A pin is never key, its options never change its picture, and "Hide from Screenshots and Recordings" sets `takeRole` to `.never` and takes it off the screen for a screenshot; `sharingType = .none` is only for other apps, and works once per window. More: [docs/capture-internals.md](docs/capture-internals.md#pins-and-previews).
- **Double-click to copy is a screenshot-overlay gesture.** It never fires in the editor, in recording setup (#375) or in scroll capture; `isDoubleClickToCopyEnabled` owns that rule.
- **Alerts from the overlay go through `runAlertAboveOverlay`.** The overlay sits at level 257, above an alert's level; an alert run there opens behind it and its modal session blocks the overlay.
- **Recording originals are durable.** `RecordingSessionStore` gives each take a unique Application Support folder. Do not delete or sweep these on editor close or failed export. `AtomicMediaSave` stages output on the destination volume and publishes it atomically; keep heavy copying off the main thread and preserve the old destination on failure.
- **Finished takes leave the library only through `TakeRemoval.moveToTrash`,** which refuses while one is recorded, open in Studio, exported or copied. Manifests change only through `RecordingSessionStore.update/setStatus/setName/setPlayable/setCleanedUp`, under one lock. macshot opens a take's movie on its own only when `Manifest.mayOpenMovie` says so and inside `TakeReadingJournal.noting`. More: [docs/recording-internals.md](docs/recording-internals.md#the-library).
- **Finalization never deletes or withholds a take.** Once a frame is written, `MP4WriterSession` never calls `cancelWriting()` (AVFoundation deletes the file): a finish that outlives `finalizationTimeout` (15 s) calls `finishWriting`, parks the writer until AVFoundation completes, and reports the take unfinished with its fragments on disk. The last frame and the sound that still waits reach the writer through `AVAssetWriterInput.fillWhenReady` (`WriterInputFeed.swift`), never through `requestMediaDataWhenReady` alone: macOS 27.2 now and then never asks, and a complete take was given up after those 15 s. A parked writer holds up Quit for one more `finalizationTimeout` after it was parked (`parkedWritersHoldUpQuit`, `waitForParkedWritersBeforeQuit`) and never after: AVFoundation may never complete it, and `ApplicationTerminationCoordinator` retries Quit until nothing holds it up, so counting it for longer makes Quit, logout and Restart macshot drain forever. A completed movie with a writer warning (audio overload, format change) is `Finished.warning`: the engine delivers it with the warning ("Recording finished with a problem"). A movie that exists but is not delivered (a failed finalization, or Quit via `stopRecordingForQuit`) ends `undelivered` (`RecordingSessionStore.Status.ending`), and so does one whose two audio tracks are being merged or asked about (`deliveryAwaitsConfirmation`) until that is over (`confirmDelivery`). The steps before the writer's finish (`stream.stopCapture()`, the camera's `finish()`) are bounded by the same timeout (`RecordingEngine.waitAtMost`): a stuck one is left behind and the screen take is delivered without it. Once stop is requested only system sleep is held off, not display sleep. `removeIfEmpty` removes a session folder only while its manifest is all it holds; a camera file, placement track or `cursor.mstl` keeps it. A take that never wrote a frame leaves no movie either: `finish()` removes the writer's file itself (`discardTakeWithoutFrames`, only while `frameCount == 0`), since `cancelWriting()` does nothing once the writer has failed. `close(status:error:)` then drops `cursor.mstl` when it and the manifest are all a take left, so a failed start leaves no folder. The failure toast names Show Recordings in Finder only when the movie exists.
- **Takes that never reached the user are offered until answered.** `session.plist` stays at `recording` until the engine completes a take, so one still there from an earlier run was cut off by a crash, force quit or power loss; an `undelivered` one was ended by Quit or never finalized. After launch (and after an outgoing Restart instance exits) `RecordingRecovery.scan` runs off the main thread, skips sessions created since the launch, marks each candidate `interrupted` before opening its movie (a movie that takes the process down is never opened again; a manifest it can't write means the take isn't opened), then `undelivered` again if the movie plays, keeping every other manifest field. `RecoveredRecordingsNotice` shows one non-activating notice with Open and Show in Finder (one Finder window for several takes). It is never in a capture: `AppDelegate.updateToastVisibility()` hides it from the start of a capture until macshot is neither showing its overlay, counting down to a recording, nor recording, and a scan that finishes meanwhile waits. It waits the same way while the failure toast or another toast is up, so it never covers a failure or an upload's error. Its panel (`UploadToastController.showNotice`) is not `.stationary` and never animates: both fade when ordered out, and a fade stalls while the display sleeps. Unanswered, it leaves after 60 s on screen and returns at the next launch; Open, Show in Finder or a click on it retire its takes (`RecordingRecovery.acknowledge`, back to `interrupted`). It never moves or deletes anything.
- **One door for everything done to a take.** The bar, the menu bar, shortcuts, links and the overlay's stop button all call `AppDelegate.performTakeAction(_:from:)`. A new action is a `TakeAction` case (`isAvailable`, `givesUpTake`, `urlAction`), never a second path to the engine. The latest request wins: Stop right after Discard keeps the take. "Recording" means the first frame is in the movie (`RecordingLifecycle.hasStarted`); until then the bar says "Starting…" and only Stop and Discard work.
- **Only the user gives up a long take, and only to the Trash.** `TakeConfirmation.decide` alone says whether Restart or Discard may run: past `longTakeSeconds` (30) a click or shortcut asks and only its repetition within 4 s confirms, and a link never confirms anything. `RecordingTrash.moveTake` takes only a UUID folder directly in the recording library and never deletes; a take that can't be moved stays, and `reportTrashedTake` always says so.
- **Nothing the recording bar says is recorded.** The bar and its hint line both have `takeRole = .never`. The hint panel is on screen, empty, from the start, because a take can only leave out windows that exist when it starts. The menu bar is part of a full-screen take: its item shows a question or the silent-microphone sign only when the bar is hidden (`messageDisplay`).
- **Take shortcuts belong to other apps outside a take.** `holdTakeHotkeys`/`releaseTakeHotkeys` bracket every take, and `KeystrokeOverlay` leaves those chords (`HotkeyManager.takeChords()`) out of the record and the live pill. Code that walks `HotkeySlot.allCases` while no take runs skips `HotkeyManager.takeSlots`; `refreshTakeHotkeys()` stays the last line of `registerAll`.
- **Everything recorded beside the movie uses the writer's clock.** Use `RecordingMediaClock` and pass it the first frame (`markStart` from `onSessionStart`) and every pause. Readers clamp marks to the movie's length. A new file that only describes the movie joins `describesTheMovie` in `RecordingSessionStore.close`, or a failed start leaves its folder behind.
- **The microphone guard only listens.** It never stops a take, changes a sample or picks another device by itself. A pause isn't silence; missing buffers are.
- **Continuous audio keeps every sample** (system audio pauses only while `RecordingFrameGate` holds frames back)**.** `AudioBoundaryPolicy` joins each buffer of a running stream onto the audio already written: whole frames of overlap are trimmed and the sub-frame remainder is retimed onto the boundary, so timestamp jitter costs nothing and clock drift costs one frame at its true rate (#18). The session start, the first buffer after a resume, and overlaps of 20 ms or more keep the start-boundary trim (`RecordingSampleValidation.audio(_:startingAt:)`). Never round a partial-frame overlap up to a whole trimmed frame.
- **A gap in a sound is silence, never nothing.** AVFoundation writes a track's samples end to end whatever their times say, so everything after an unfilled quiet stretch would play too early. `MP4WriterSession` fills a gap of 20 ms or more before the next buffer of either track (`silenceTarget`) in bounded chunks (`RecordingAudioSilence`), and a quiet system track follows the picture a second behind, so it never holds up the writer. A source that never had a sound gets no track. Never allocate the silence of a whole gap at once, or discard the final audio queue when an encoder temporarily refuses input. Finish readiness callbacks must keep draining queued real audio; persistent overload remains a visible failure. More: [docs/recording-internals.md](docs/recording-internals.md#sound).
- **What finishes late doesn't take the clipboard back.** Whatever copies after more than a moment (a finished recording, an export, Copy Diagnostics) takes a `ClipboardMoment` at the click and copies only while it `isCurrent`; otherwise it says so and offers to copy.
- **Exports outlive their windows.** Register media exports, audio mixes and recording copies with `MediaExportCoordinator`. Retain their input/directory leases until the worker actually completes, including cancellation. Their results outlive the window too: Studio completions hold captured values plus a `VideoExportReporter` (weak editor), which always calls `snapshot.didSave`, puts the result on the editor's status line (even a minimized one, so it never stays at "Exporting... 100%") and adds a toast when the window isn't on screen; a `[weak self]` completion that drops the result when the editor closed is a bug. Uploads go through `VideoUploadReporter`: progress moves to a toast while the editor is closed or hidden, and that toast ends with the link; an error closes it and goes to the status line, and to the failure toast when the editor isn't on screen. Copy checks the clipboard's `changeCount` from the click: a render that finishes after the user copied something else writes nothing and says so. Gate atomic publication with `MediaExportCancellation.beginPublication` so a completed save cannot be reported as cancelled. `ApplicationTerminationCoordinator` keeps the normal event loop running while work drains, then retries Quit; `terminateLater` stalled MainActor completions in the native macOS 27 probe.
- **Video sources stay stable.** Open through `VideoSourceSnapshot` and `PreparedVideoSource`; use the working `mediaURL` for reads and `originalURL` for names. A later save can replace the public file without changing the active timeline's input. Prepared assets and thumbnail callbacks retain the read lease. Clipboard URLs need their own published copy so closing the editor cannot remove their backing file. Only the snapshot service cleans temporary working folders, honoring live-reader locks; durable original backups are never part of that sweep.
- **Offline bitrate targets differ from capture.** MP4 and HEVC exports use `VideoExportEncodingPlan` at every quality, with source metadata loaded during preparation. Do not apply live-recording bitrate minimums or estimate size by multiplying input bytes by a quality percentage. For comparable H.264 sources with near-uniform cadence, estimates use the same target settings and edited duration as export, including audio. Omit estimates for sparse or unknown cadence, different codecs, High and GIF; fallback encoder budgets are not size predictions. Keep file/track metadata reads out of editor drawing.
- **MP4 exports write one audio track.** Browsers, Slack and Discord play only the first. Only the audio tracks a player plays are taken (`PreparedVideoSource.playedAudioTracks`: the enabled tracks, or the first when none is enabled), by `VideoCompositionBuilder` (so the preview and every export) and by the editor's track count, so a movie's other languages or an OBS file's per-source tracks beside its full mix are never summed; a take enables both its tracks. A timeline with several sounds (microphone, system audio, music, voiceovers, inserted clips) is mixed by `AudioMixdown` into one stereo AAC track (`mixedAudioBitrate`) with the volumes the preview plays (`VideoAudioMix`). Never hand AVFoundation several sounds of an edited timeline to mix offline, and never use `AVAssetExportSession` for one: both can hang for good (docs/studio-internals.md, Sound and Export). A single source keeps its layout; a mono microphone stays mono. Such a take is never copied as is (`VideoEditorExporter.mixesAudio`). Size estimates price the one track from the played tracks with sound in a kept, non-freeze piece plus the added sounds (`VideoEditorExporter.keptAudioTrackCount`, over time ranges loaded with the source), as the builder drops the others (`outputAudioBitrate`). Recordings themselves keep separate tracks.
- **Export sizes are intents.** `VideoExportSettings` stores a `VideoExportResolution` per format (Original, a long edge, an exact size, or GIF's on-screen size), never a ratio of some canvas. `VideoExportResolutionMenu` lists the open canvas's choices and resolves the intent to one of them against the exact native canvas (`VideoSceneGeometry.nativeCanvasSize`); the menu, Save, Copy, Upload and the estimate all use `VideoEditorExporter.scale(for:)`, so a file is always the size the menu shows. GIF's on-screen size is capped at 1280 px for every take, 1x and unknown included, except that a canvas within 2% of the cap (a long edge up to 1306 px, `minimumReduction`) keeps its own size: the menu offers no 1280 row that close to it. Picking the row that is already selected keeps the intent it stands for (`VideoExportResolutionMenu.intent(afterPicking:...)`). On a canvas the recording fills, sizes above its own are choices too, up to a short side of 1080 (`enlarges`, not for GIF): a 9:16 cut out of a landscape recording would otherwise be narrower than any place that shows it. The source file is copied as is only when that copy is exactly what a render would write (`VideoEditorExporter.needsRender`): an MPEG-4 file with H.264 video (`isH264MP4`; a QuickTime movie, HEVC or ProRes renders rather than reaching `name.mp4` as is), MP4 at High and the source's own frame rate, no size limit it exceeds, nothing edited, drawn or heard on top of it, one played audio track, and Original rendering the source's own size (a 5K or odd-sized source renders, because Original is fitted to 4096 px and rounded to even pixels).
- **Video cadence is not the shortest sample.** Idle heartbeats and final tails produce variable timing. `VideoFrameCadence` stores the intended interval in MP4's supported software metadata field and performs a bounded background timing inspection for unmarked files. Cache that interval during preparation and reuse it for preview, rendering and bitrate targets; preserve it through audio mixing and MP4 exports. Do not derive rendering FPS from a single minimum interval or the average across long idle gaps.
- **GIF export streams.** Use `GIFExporter` with the processed timeline and an explicit output cadence. `GIFEncoder` consumes presentation timestamps, combines unchanged pixels into holds, and quantizes changed rectangles as independent single-frame ImageIO jobs: at most 4 frames and 4 MP of changed pixels at once, written strictly in presentation order, so the bytes match a one-at-a-time encode (`GIFEncoderTests` compares them). Aborting skips queued jobs and joins running ones. Do not accumulate an animation in one ImageIO destination, decimate by guessed source FPS, spool every frame into scratch PNGs, or let the job queue grow without bound.
- **OCR goes through the service.** Call `VisionOCR.performTextRecognition` (or `performTextAndQRCodeRecognition`); never run an accurate `RecognizeTextRequest`/`VNRecognizeTextRequest` in the app process. On macOS 27 an accurate request can block forever, ignore `cancel()` and poison every later request in that process (FB25403069), and `RecognizeTextRequest.perform` blocks a Swift concurrency thread while it waits. `OCRServiceClient` gives the service `softTimeout` (10 s) before answering from the in-process fast model, lets the service keep running up to `hardDeadline` (120 s) so a cold model compile (44-66 s) can finish, and replaces the service after an error or an empty result the fast model contradicts. launchd won't relaunch a service younger than 10 s, so a replaced young service is skipped (fast model) until then. The service is unsandboxed (the release workflow fails if any `.xpc` carries a sandbox entitlement) and only decodes pixels it is sent. Files it shares with the app (`VisionOCR.swift`, `OCRServiceProtocol.swift`) must stay free of app state; it gets them through the `macshot` folder's membership exception for the `macshotOCR` target. `scripts/probe-ocr-service.sh` builds the real sandboxed app with `OCR_FAULT_INJECTION` and checks recovery from a hung, failing or silently empty service.
- **A search for secrets never trusts a rough reading.** Call `VisionOCR.readText(in:… waitsForAccurateModel: true)`, which can take minutes, so show that it runs and let the user cancel it, and look at `OCRReading.isAccurate` in every answer: false means the fast model stood in, and the search is incomplete. It keeps its covers, says so and lets nothing out by itself (`AutoRedactor.Outcome.incomplete`); it never counts as "nothing found". After the first rough piece the rest needs no waiting. `emptyIsPlausible` is only for a second look at what was read in pieces before.
- **Ask a new URL for every number that can change.** `URL.resourceValues` keeps its first answer in the URL object, away from the main thread for good. Free space goes through `FreeDiskSpace`, a growing file through `FileManager.currentSize(ofFileAt:)`.
- **Uploads stream, they don't buffer.** A recording is routinely larger than the memory the app can hold, so uploaders take an `UploadPayload` (`.file` for recordings, `.data` for encoded screenshots). `UploadPayload` chunks, hashes incrementally for SigV4, and `MultipartBodyWriter` writes request bodies straight to a temp file. Don't reintroduce `Data(contentsOf:)` on a recording.
- **Upload bodies and callbacks belong to one job.** Prepare `PreparedUploadBody` off the main actor, hash the bytes while writing that owned body, and retain it through every retry. Never reread the public source for a retry or put progress on a shared uploader property. `UploadJob` participates in the existing quit drain; completion owns source leases until the request finishes. Drive retries reuse one pre-generated file ID and one multipart body. Account/cache changes stay on the main actor, and stale responses must not restore signed-out credentials or folders. Verify requests with local fixtures, not live cloud uploads.
- **Keyboard shortcuts:** Character-based commands must go through `KeyboardShortcutMatcher`; do not compare raw letter key codes or read `charactersIgnoringModifiers` directly. The matcher follows the character produced by rearranged Latin layouts such as QWERTZ, AZERTY, and Dvorak, while falling back through the user's ASCII-capable layout for non-Latin input sources such as Russian or Arabic. Use `EditorCommandShortcutManager` for configurable Undo/Redo chords and `ToolShortcutManager` plus `KeyboardShortcutMatcher.toolCharacters(for:)` for single-key overlay tools. Raw `event.keyCode` checks are appropriate only for layout-independent non-character keys such as Escape, Return, Tab, Space, Delete, arrows, and function keys. Global Carbon hotkeys remain physical key-code bindings; translate them only for display with `KeyboardShortcutMatcher.currentLayoutCharacter(for:)`, and disable `NSMenuItem` automatic key-equivalent localization after applying an already-translated physical binding.
- **Global hotkey defaults take a chord from every app.** A Carbon hotkey fires before any window sees the key, macshot's own included. Only Capture Area defaults to ⇧⌘X; every other default uses ⌃⇧⌘ and must not equal a macshot command (⌘S, ⇧⌘S Save Project, ⌥⇧⌘S, ⌘C, ⌘V, ⌘Z, ⇧⌘Z, ⌘W…) or a common app chord (⇧⌘T/R/F/H) — `HotkeyDefaultsTests` lists them. A slot without a default key gets modifiers 0 automatically (`defaultModifiers` checks `defaultKeyCode`; keyCode 0 is A). A chord the user stored wins over a colliding default in `resolveDuplicateHotkeys`; the default's slot then keeps its pre-#115 chord (`previousDefaultModifiers`, stored as its own) when that is free, else shows None. A chord macOS refuses lands in `HotkeyManager.failedSlots`: it is reported once by a notice toast (`HotkeyFailureReporter`, `showNoticeToast`; the ⌘/⌃ advice only for a chord with neither), shown red in Settings › Shortcuts, and left out of the status menu. Refusals survive a suspension (nothing is asked of macOS then); anything that shows them follows `HotkeyManager.onDidRegister`, which fires after `registerAll` and `resume()`. A chord another app uses is not refused: a registration without `kEventHotKeyExclusive` succeeds and both apps get the key, so macshot can't detect that conflict; don't claim it does.
- **Monospaced fonts come from `UIFonts`.** On macOS 27 `NSFont.monospacedSystemFont`/`monospacedDigitSystemFont` sometimes return nil despite being non-null, and a nil font in text attributes aborts the app inside CoreText. Use `UIFonts.monospaced(ofSize:weight:)` / `UIFonts.monospacedDigit(ofSize:weight:)` (cached, nil-checked, thread-safe); don't store one in a `static let`. `UIFontsTests` fails on any direct call.
- `autoreleasepool` for overlay teardown to prevent memory spikes
- Extension files (`OverlayView+Feature.swift`) for self-contained feature code that accesses OverlayView state but is logically separate (window snapping, popovers). Chrome that floats over other apps, such as the recording and scroll-capture HUDs, is its own `NSPanel` class (`RecordingHUDPanel`, `ScrollCaptureHUDPanel`), not an OverlayView extension.
- **Light/dark mode:** Toolbar chrome (strips, options row, popovers, resolution box, recording and scroll-capture HUDs, editor top bar, capture hint pills) is independent of the system appearance unless the user picks otherwise. The Settings > Appearance > "Toolbar appearance" choice is `HUDAppearance` (key `hudAppearance`): Dark (the default, also for a missing or unknown value), Light, or Follow System. Dark paints the stored theme colors (`ToolbarLayout.storedBgColor`/`storedIconColor`); Light, and Follow System while macOS is light, paint the fixed `lightBgColor`/`lightIconColor`. Chrome reads `ToolbarLayout.bgColor`/`iconColor`, which apply that choice; Settings color wells read the `stored*` values. `ToolbarLayout.appearance` is `.aqua` or `.darkAqua` from the brightness of the effective `bgColor` (so a custom light theme background also gets `.aqua`); `ToolOptionsRowView`, `PopoverHelper`, `ResolutionBoxView`, `EditorTopBarView` and `ScrollCaptureHUDView` set it so system controls render readable text. AppKit draws the title of a button like Done in the color of its appearance, so a view with a titled button needs it. Draw chrome text and icons with `ToolbarLayout.iconColor`, never hardcoded white, and use adaptive colors (`.labelColor`, `.secondaryLabelColor`) only inside a view whose appearance comes from `ToolbarLayout.appearance`. A hardcoded dark-palette detail that must stay exactly as it was in Dark switches on `ToolbarLayout.usesLightPalette`. Changes post `.toolbarColorsDidChange` (from Settings, and from `HUDSystemAppearanceObserver`, a KVO observer of `NSApp.effectiveAppearance`, when following the system); long-lived chrome observes it and repaints. Test new toolbar UI in Dark and Light, under both system appearances, and with a custom light theme background.
- **Focus management:** macshot is an `LSUIElement` (menu bar app) that temporarily shows windows. All focus return is handled by `AppDelegate.returnFocusIfNeeded()` — one centralized method. Rules:
  - `previousApp` is the app that gets the focus back. `setCaptureTarget` captures it, with what the filename says of it, in `startCapture()` before the overlay steals focus, and again when a Capture Delay ends: the user may have switched apps while it ran (`retargetDelayedCapture`). Cleared after single use.
  - An app the user switches to during a capture, with the pointer on a display without an overlay (`OverlayDisplayScope`), becomes the `previousApp`, so the end of the capture leaves it in front (`OverlayKeyboardFocus.appToRefocus`, called at every activation by `otherAppDidActivate`, during a scroll capture too). It is the same rule that lets that app keep the keyboard. An app activated under an overlay never does: with every display covered, ⌘-Tab still ends at the app from the start. So `previousApp` can change while an overlay is up: anything that describes the start of a capture (the focused window's title, `capturedAppName` for `{app}`, `stashBackgroundWindows()`) reads it before the first overlay is up (`setCaptureTarget`, `startCapture()`), never later. Known gap: macOS reports no activation for an app that is already active, so a click on the other display into an app that ⌘-Tab brought up under the overlay goes unnoticed.
  - `returnFocusIfNeeded()` checks for visible titled windows, switches to `.accessory` policy, activates `previousApp`. When `previousApp` is nil it activates the frontmost non-macshot app instead. It deliberately does **not** call `NSApp.hide(nil)`: that can suspend the Carbon event loop and break global hotkeys.
  - **Dock presence (`DockPresence`):** focus goes back when no titled window is visible, but macshot leaves the Dock (`.accessory`) only when nothing can come back: no titled window visible or minimized, no window stashed for a capture, and no image or video editor open in any state (`openEditorCount` of `DetachedEditorWindowController` and `VideoEditorWindowController`; the latter drops a controller whose GIF opened in `GIFPreviewController`, so the count can't stick). The image editor, video editor and Settings set `.regular` on every open, never only for the first. A Dock click with only minimized windows brings one back instead of opening Settings. `scripts/build-local.sh` relies on this rule to ask before quitting a copy whose editor may hold an unsaved capture; `MacshotDockShowsOpenEditors` in `macshot/Info.plist` tells it a build keeps the rule (`BuildConfigurationTests` guards the key), so keep both when changing activation policy. `scripts/probe-dock-presence.sh` checks the rule with real editor windows against `build-local.sh`'s own detection; its minimized-editor part is skipped where the session doesn't minimize windows on request (it didn't with Stage Manager on).
  - `dismissOverlays(refocusPreviousApp: true)` (default) calls `returnFocusIfNeeded()`. Pass `false` only when macshot creates floating panels immediately after (pin, upload toast, recording HUD).
  - **Pattern for pin/upload/OCR-window paths:** an overlay dismiss that creates a floating panel afterward should: (1) save `previousApp` locally, (2) `dismissOverlays(refocusPreviousApp: false)`, (3) create the panel, (4) manually `app.activate(options: .activateIgnoringOtherApps)` on the saved app. See `overlayDidRequestPin` and `overlayDidRequestUpload`. (This originally guarded against the `NSApp.hide(nil)` fallback, which no longer exists; the ordering still gives the panel a clean hand-off.)
  - Every window close (editor, video editor, OCR, preferences) calls `returnFocusIfNeeded()` — never inline `setActivationPolicy`/`activate` directly.
  - All floating panels (thumbnails, pins, upload toasts, HUD, countdowns, overlays) must set `hidesOnDeactivate = false` so they survive app deactivation. Pin windows must use `orderFrontRegardless()` instead of `makeKeyAndOrderFront` to avoid activating macshot; only `PinBoard` orders them in.
  - The overlay is a non-activating panel, so another app activating mid-capture (⌘-Tab) takes the keyboard while the overlay still covers the screen. `otherAppDidActivate` makes an overlay key again 0.15 s later (taken inside the notification, the key was lost again): only one already showing its capture (`OverlayKeyboardFocus`), never during scroll capture or a recording, and never while the pointer is on a display without an overlay (`OverlayDisplayScope`), where the activated app is usable and keeps the keyboard. The overlays and `NSScreen.screens` decide which displays are covered, not the setting; one whose capture hasn't landed yet counts as covered. It uses `reclaimKeyboard()`, not `makeKey()`: whatever inside the overlay had the keys (a text annotation being typed) keeps them.
  - Countdowns never activate macshot, or the app being captured loses its hover states, open menus and active window chrome. `CountdownPanel` is a borderless `.nonactivatingPanel` that can't become key, shown with `orderFrontRegardless()`. Escape reaches it from any app through a transient Carbon hotkey (`HotkeyManager.registerTransient`: no Input Monitoring, the key never reaches the frontmost app) with a local monitor as fallback. A cancelled screenshot countdown hands focus back only if macshot became active meanwhile.
  - `NSApp.activate(options: .activateIgnoringOtherApps)` is the only reliable way to switch focus to another app — plain `activate()` and `NSApp.deactivate()` do not reliably transfer focus on macOS 26.
  - `NSApp.hide(nil)` transfers focus but hides ALL windows and can suspend the Carbon event loop that global hotkeys depend on — don't reintroduce it.

## Tests

- `scripts/run-tests.sh` runs everything; add `--offline` for the offline variant, and pass `ClassName` or `ClassName/testName` to narrow it. It builds with the optimizer, as CI does: many tests compare whole films and pages pixel by pixel, and some take a hundred times as long without it (set `SWIFT_OPTIMIZATION_LEVEL=-Onone` to debug one). It reports failures and preserves the full log/result bundle on failure. Set `MACSHOT_KEEP_TEST_RESULTS=1` to preserve successful results too. Empty/all-skipped runs are errors. It resolves packages with `-scmProvider system -packageAuthorizationProvider netrc` like the other scripts, so a fresh checkout (a sync worktree) never stalls on a keychain prompt.
- The `macshotTests` target compiles the app sources directly (a synchronized group over `macshot/`, minus `main.swift`), so there is **no host app**: tests run headless, with no Screen Recording permission and no window server dependency. `internal` symbols are reachable without `@testable import`; `private` ones are not.
- Shared helpers live in `macshotTests/TestSupport.swift`: `withDefaults` (isolated UserDefaults), `ImageProbe` (scale-independent fixture images + pixel probes — never build fixtures with `lockFocus`, it produces 2x buffers on Retina and 1x in CI), `TestKeyEvent` (synthesized `NSEvent`s), and `Reflect`/`FieldDescriber` (compare every stored property of a value at once).
- Every test process has preferences of its own: `TestHygiene` (the test bundle's principal class) makes `UserDefaults.standard` a throwaway suite, so no run reads or changes another's settings or the developer's. A test that needs a suite takes one from `ScratchDefaults.make(prefix:)`; a suite with a plain name leaves its plist in `~/Library/Preferences`.
- `VideoStudioTogetherTests` puts everything Studio can do into one edit and reads the result back from every export format, single frames and the preview. Extend it with anything new that can be in a video.
- Pixel-exactness helpers live in `macshotTests/PixelTestSupport.swift`: `Checkerboard` (a 1-px black/white fixture: resampling turns it gray, a 1-px shift swaps every pixel) and `PixelGrid` (reads an output's own bitmap; asking an `NSImage` for a CGImage with no hints can return a copy re-rendered for the main screen).
- Logic that is worth testing but buried in a permission-gated class should be extracted rather than left untested — see `ScrollFrameAnalyzer` and `RecordingEngine.cropRect(for:displayBounds:)`.
- `.github/workflows/tests.yml` (upstream's, Xcode 26) runs the suite plus a Release build of both variants on pushes to `main` and on every PR. The Release build is what catches strict-concurrency errors that Debug builds let through.
- `.github/workflows/fork-ci.yml` runs only in this fork, on `production-ready` pushes and PRs, weekly and on demand: the suite for both variants on Xcode 27.2 / macOS 27 (a job each), `scripts/test-build-local.sh`, `scripts/build-local.sh --build-only` for both variants, shellcheck/actionlint, and a pinned-team guard.
- `scripts/test-build-local.sh` tests `build-local.sh` without a build: it sources the script (which then only defines functions) and stubs xcodebuild, lsappinfo, osascript, lsregister and open. Its `test_main_*` tests run `main` itself in a subshell, with test bundle ids and scratch build and install folders, and check the order of building, quitting, installing, LaunchServices and reopening through an event log. It never touches LaunchServices, the keychain or a running app. Run it after changing `build-local.sh`.

## Build & Run

- Open `macshot.xcodeproj` in Xcode
- Build & Run (Cmd+R). No target pins a development team, so Xcode signs the app and its OCR service to run locally on any Mac. An upstream target can bring a team back (the OCR service did); `BuildConfigurationTests` and fork CI fail when one does.
- Grant Screen Recording permission when prompted
- App appears as icon in menu bar (no dock icon)
- Click menu bar icon → "Capture Screen" or use global hotkey (default: Cmd+Shift+X)

### Building from source for daily use

This fork's runbook (branches, install, update, sync, permissions, crash reports) is [docs/fork.md](docs/fork.md). Its modification notice is `FORK-CHANGES.md`: add a dated line there for fork changes, never to `CHANGELOG.md`, whose first heading `build-local.sh` reads as the version.

- `scripts/build-local.sh` builds Release for this Mac's architecture (`--universal` for both) from the versions pinned in `Package.resolved`, signs it inside-out like the release workflow (no hardened runtime: a self-signed certificate has no Team ID, so library validation would refuse Sparkle), verifies the bundle, and installs `/Applications/macshot.app` (`MACSHOT_INSTALL_DIR` elsewhere). Options: `--setup` (first install: Xcode preflight, offers the signing identity), `--offline`, `--build-only`, `--no-open`, `--quit`/`-y`, `--uninstall`. A build folder and an installed app take one run at a time: each lock is a symbolic link to its holder's pid, which `ln -s` creates atomically, and a stale lock is taken over by one run only, under `<lock>.takeover`. A takeover guard left by a run that died is reported, never removed by a run: rm and ln can't replace it only if unchanged, so two runs could each take the lock. It signs with the "macshot Local Signing" identity, else a valid (`find-identity -v`) Developer ID or Apple Development identity, else ad hoc; an expired or revoked certificate is never chosen.
  - The offline variant is selected with `MACSHOT_BUNDLE_ID`/`MACSHOT_PRODUCT_NAME`, never product name or id overrides (see Build Variants); `verify_bundle` fails a bundle without `XPCServices/macshotOCR.xpc` as `<bundle id>.ocr`, without the app sandbox, with a sandboxed XPC service, with Google OAuth in the offline app, with an update feed, without the revision stamp, or with the wrong architectures. `BuildConfigurationTests` fails if a script or workflow overrides the product identity again.
  - Before signing it removes `SUFeedURL`/`SUPublicEDKey`, turns `SUEnableAutomaticChecks` off and stamps `MacshotSourceRevision` (`<branch>@<commit>[-dirty]`, dirty including untracked files). Each build's dSYMs get a folder of their own in `build/local/dSYMs/`; the 10 newest are kept, and always the installed build's (named in `dSYMs/.installed`).
  - A running copy (found by bundle id with `lsappinfo`, wherever it runs from, or in the process table when `lsappinfo` can't see the login session) is quit only with consent (a terminal prompt or `--quit`) and only through AppleScript `quit`, so `applicationShouldTerminate` saves a recording and drains exports; never `kill`/`pkill` (the SIGTERM handler skips that). It waits `MACSHOT_QUIT_TIMEOUT` (120 s), then installs and reopens. The build is copied into the install folder before anything is quit, so a folder it can't write stops the install with the app still running; a copy quit for an install that then fails is reopened, and a previous copy it can't remove never blocks a later run. Termination never calls `windowShouldClose`, so an image editor's unsaved capture is lost on quit: a copy with a window open (`lsappinfo` type `Foreground`, i.e. in the Dock, where every open editor keeps it, minimized or not: see Dock presence above) is asked about again right before quitting, even with `--quit`, and is never quit without a terminal. So is a copy out of the Dock whose Info.plist lacks `MacshotDockShowsOpenEditors`: an older build can hide a minimized editor that way. `verify_bundle` requires the key. A take stopped by the quit stays in the recordings folder (`terminatingAfterRecording` skips delivery).
  - After installing it unregisters stale same-id copies from LaunchServices (the build product, this repository's worktrees, `~/Developer/worktrees/<repo>`, DerivedData, temporary folders; never `/Applications` or anything else) and re-registers the installed app.
- `scripts/create-local-signing-identity.sh` creates a self-signed "macshot Local Signing" code-signing identity once. TCC keys ad hoc grants to the cdhash, which changes with every build; a certificate-based designated requirement keeps Screen Recording and the other grants across rebuilds. It changes the user's keychain, so only `build-local.sh --setup` runs it, after saying what changes; never run it implicitly.
- `BuildOrigin.isDistributedRelease` gates Sparkle: a release needs a Developer ID signature and an `SUFeedURL`. Any other build never starts the updater and shows no "Check for Updates", because the feed ships the upstream release, which would replace the local build. `BuildOrigin.buildDescription(of:)` is what About shows: the build number, plus the source revision for a build made from source. The About panel takes it as `.version`, the build slot (`aboutPanelOptions(of:)`); `.applicationVersion` is the marketing version and stays unset.
- Command-line package resolution uses `-scmProvider system -packageAuthorizationProvider netrc`: Xcode's built-in Git client can block indefinitely on a keychain prompt while checking out the public packages.
- `scripts/sync-upstream.sh` merges upstream into `production-ready` on a tested `sync/upstream-<DD-MM-YY>` branch and fast-forwards the `main` mirror (git only; never rebases `production-ready`). It talks to GitHub, so agents don't run it.
- Only the installed `/Applications` copy should run under the production bundle ids: launching a DerivedData or build-folder copy (Cmd+R included) makes it compete for the installed app's permission grants (see docs/fork.md); the probe scripts use their own ids. Don't accept Xcode's "Update to recommended settings" either: it rewrites the project and conflicts with every upstream sync.

## Releasing

### Workflow: `.github/workflows/build-release.yml`

CI triggers on tag push (`v*.*.*` or `v*.*.*-beta.*`) or manual `workflow_dispatch`. The workflow builds, signs, notarizes, creates a DMG, updates Sparkle appcast, creates a GitHub Release, and (for stable only) updates Homebrew.

### Stable release

1. **Add a CHANGELOG.md entry** for the new version — CI extracts it for GitHub Release notes.
2. **Tag and push:** `git tag v3.8.0 && git push origin main --tags`
3. CI handles the rest: DMG, GitHub Release, appcast update (replaces all items with just the new stable), website version bump, Homebrew cask update.
4. Make sure tool version in the website page is updated too.

### Beta release

1. **Add a CHANGELOG.md entry** (e.g. `## [3.8.0-beta.3] - 2026-04-06`).
2. **Tag with `-beta.N` suffix:** `git tag v3.8.0-beta.3 && git push origin v3.8.0-beta.3`
3. CI auto-detects beta from the tag and:
   - Adds `<sparkle:channel>beta</sparkle:channel>` to the appcast item (invisible to stable users)
   - Preserves the existing stable item in the appcast
   - Marks the GitHub Release as **pre-release**
   - **Skips** Homebrew tap and cask updates
   - **Skips** website version update

Beta users opt in via Preferences > "Check for beta updates". This sets `allowedChannels(for:)` to `["beta"]` in `SPUUpdaterDelegate`.

### Sparkle versioning

- `sparkle:version` (what Sparkle compares) = `github.run_number` — a monotonically increasing integer per CI build. This avoids all semver/pre-release comparison issues.
- `sparkle:shortVersionString` (what the user sees) = the human-readable version from the tag (e.g. `3.8.0-beta.3`).
- `MARKETING_VERSION` = tag version (display). `CURRENT_PROJECT_VERSION` = run number (build number).
- The stable appcast item from older builds still uses the old version string (e.g. `3.7.0`) for `sparkle:version`. Sparkle's comparator parses `3.7.0` as `3` when compared to a plain integer, so any run number > 3 is seen as newer. This works.

### Appcast safety

- CI validates the generated appcast XML with `python3 ET.parse()` before committing. If invalid, the build fails and the broken XML never reaches users.
- Appcast is served from `https://raw.githubusercontent.com/sw33tLie/macshot/main/appcast.xml` (CDN-cached, ~5 min TTL).
- Stable item extraction uses `python3 xml.etree.ElementTree` with `ET.register_namespace('sparkle', ...)` to preserve the `sparkle:` prefix.

### Manual trigger (fallback)

If tag push doesn't trigger CI (e.g. after rapid tag create/delete), use:
```
gh workflow run build-release.yml --ref main -f tag=v3.8.0-beta.3
```
This dispatches from main (which has `workflow_dispatch` support) and reads the tag from the input parameter. The tag must already exist on the remote.

### Notes

- `MARKETING_VERSION` in `project.pbxproj` is only used for local dev builds. CI always overrides it.
- Never rapidly create/delete tags — GitHub throttles tag push events and may suppress triggers for 15-30 minutes.
- The workflow was renamed from `release.yml` to `build-release.yml`.
