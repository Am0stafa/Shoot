# Studio internals

For whoever changes the video editor. [CLAUDE.md](../CLAUDE.md) has the rules
for the whole app; this file has the map of Studio and the rules behind it.
Each rule is here because breaking it caused, or would cause, a bug that is
hard to see.

- [Files](#files)
- [What is drawn, and in which order](#what-is-drawn-and-in-which-order)
- [Clocks](#clocks)
- [Inserts: clips, pictures and title cards](#inserts-clips-pictures-and-title-cards)
- [Sound](#sound)
- [Voiceover](#voiceover)
- [Webcam layouts, placement and background](#webcam-layouts-placement-and-background)
- [Looks](#looks)
- [Export](#export)
- [Panels and timeline](#panels-and-timeline)
- [What is stored](#what-is-stored)
- [Tests and probes](#tests-and-probes)

## Files

`macshot/Model/`: what a project holds, all of it decoded leniently

| File | |
|---|---|
| `VideoProject.swift` | One video: timeline edits and `VideoLook` |
| `VideoAnnotationSegment(+Style).swift`, `VideoOverlaySegment.swift`, `VideoKeyframes.swift` | Timed drawings, overlays, and their animation |
| `VideoInsertSegment.swift`, `VideoInsertPlan.swift` | Inserts; pure: where they play and which recorded frame is held under them |
| `VideoAudioClip.swift`, `VideoAudioClip+Editing.swift`, `VideoSoundEffectsStyle.swift` | Added sounds, volumes (`VideoAudioSettings`), click and key sounds |
| `VideoCameraLayoutSegment.swift` | Webcam layouts |
| `VideoMarker.swift` | Timeline markers |
| `VideoOutputClock.swift` | Source time to finished-video time, and captions on that clock |
| `VideoLookPresets.swift`, `VideoLookFile.swift` | Saved looks and the `.shootlook` format |
| `VideoCustomGradient.swift`, `VideoFramePadding.swift`, `VideoColorAdjustment.swift` | Parts of a look or project, with their limits |

`macshot/Capture/`: rendering, sound and files, without windows

| File | |
|---|---|
| `VideoCompositionBuilder.swift` (`+Inserts`) | The timeline as an AVFoundation composition |
| `VideoTimelineMapping.swift` (`+Inserts`) | Source time ↔ composition time |
| `VideoSceneGeometry.swift`, `VideoSceneLayout+Placement.swift` | Canvas and frame layout; where something new starts |
| `VideoSceneRenderer.swift` (`+Camera`), `VideoSceneBuilder.swift` | Draws a frame; builds the snapshot it is drawn from |
| `VideoAnnotationMotion.swift`, `VideoAnnotationRasterizer.swift` | Entrances and pixels of drawings |
| `VideoInsertRenderer.swift`, `VideoInsertCardText.swift` | The insert that is playing; a card's text |
| `VideoEditFade.swift` | Fade of the whole edit |
| `CameraLayoutPath.swift`, `CameraStage.swift` | Pure: which look the webcam has at a moment, and where recording and webcam are in it |
| `CameraMatte.swift` | The person in the webcam's picture: segmentation, steadying, blur and cut-out |
| `VolumeCurve.swift`, `VideoAudioMix.swift` | How loud every sound is at every moment |
| `AudioMixdown.swift`, `SoundReader.swift`, `SoundResampler.swift`, `PeakLimiter.swift`, `AudioTail.swift` | Mixing for exports; reading each sound at its own rate; the limiter; silence up to the end of the picture |
| `VideoSoundPlacement.swift` | When an added sound starts and ends, and its tracks |
| `SoundLevels.swift`, `SpeechDetector.swift` | Levels of a sound; where someone speaks |
| `MicrophoneCleanup.swift`, `VoiceIsolation.swift`, `VoiceLeveler.swift` | Clean up audio |
| `VoiceoverTiming.swift`, `VoiceoverWriter.swift` | Where a voiceover belongs; writing it while it is spoken |
| `SoundEffect.swift`, `SoundEffectsFile.swift` | Click and key sounds |
| `MediaExportPump.swift`, `VideoTranscoder.swift` | Reader to writer: one queue per track, watchdog, cancel |
| `VideoExportJob.swift`, `VideoExportCheck.swift` | One export: write, check, try once more when over a size limit |
| `VideoExportFormat.swift`, `VideoExportFrameRate.swift`, `VideoExportSizePlan.swift` | Formats, rates, and what fits under a number of bytes |
| `VideoFrameGrab.swift` | One frame of the edited video as a picture |
| `VideoColor.swift` | What a frame's color values mean, from its tags: for the compositor, GIFs and pictures of a frame |
| `GIFExporter.swift`, `GIFEncoder.swift`, `GIFFile.swift` | GIFs, and reading a finished one |
| `VideoMediaInfo.swift` | What an imported file is |

`macshot/UI/Editor/`: `VideoEditorWindowController` and its extensions
(`+Export`, `+Frame`, `+Import`, `+Audio`, `+Voiceover`, `+Inserts`, `+Drops`,
`+CameraLayouts`, `+Markers`, and the probe commands `+LooksProbe`,
`+CameraProbe`, `+InsertsProbe`).

`macshot/UI/Editor/Video/`

| File | |
|---|---|
| `VideoEditorDocument.swift` (`+Looks`) | The project being edited, undo, autosave; applying looks |
| `VideoEditorPlayback.swift`, `VideoRenderPlanner.swift` | The preview's player; every composition, for preview and exports |
| `VideoStageView.swift` (`+Drops`), `VideoStageOverlay…`, `VideoCameraBubbleView.swift`, `VideoCameraBubbleEditing.swift` | The preview and the handles on it |
| `VideoTimelineView.swift` (`+Inserts`, `+Drops`), `VideoTimeline+Sounds.swift`, `TimelineThumbnails.swift` | The timeline |
| `VideoInspectorView.swift`, `VideoInspector+….swift`, `VideoLookControls.swift`, `VideoGradientEditorView.swift` | The panels |
| `VideoInsertLibrary.swift`, `VideoSoundLibrary.swift` (`+Effects`), `VideoMicrophoneCleaner.swift` | Media of a project, cached |
| `VideoSoundClock.swift` | Recording's clock ↔ edit's clock for added sounds |
| `VoiceoverSession.swift`, `VoiceoverOverlayView.swift`, `VoiceoverNote.swift` | Recording a voiceover; what a crash leaves behind |
| `VideoEditorExporter.swift` (`+Inserts`), `VideoExportPanel.swift`, `VideoExportPresets.swift`, `VideoExportForecast.swift`, `VideoExportCanvas.swift` | Exports and their panel |
| `VideoDroppedFiles.swift` | Sorts dropped files by what they can become |
| `CameraLayoutArt.swift` | Background, shadow and border of pictures a layout moves |

## What is drawn, and in which order

There is one render path. `VideoRenderPlanner` builds every composition and
`EffectsVideoCompositor` renders `VideoSceneSnapshot` through
`VideoSceneRenderer`; the preview only lowers the scale. An effect added to one
path only is a bug.

Order, from the bottom: color of the recording → censors → place the recording
on the canvas → camera (zooms) → texts → overlays → drawings → clicks and
pointer → webcam → texts, overlays and drawings that lie on it → keystrokes,
captions → inserts → fade of the whole edit.

- A text, overlay or drawing that *starts* while the webcam fills the picture lies
  on the webcam, and no zoom moves it (`VideoSceneSnapshot.liesOnWebcam(startingAt:)`).
  The start decides for its whole length, so nothing changes sides halfway. Anything
  else would be hidden there without a word.
- Timed effects are half-open: the frame at an item's end belongs to what comes
  next (1 µs tolerance). Censors alone still cover that frame.
- Texts and drawings are rasterized for the closest zoom they appear in
  (`VideoRenderPlanner.rasterScale`), or they get soft in it.
- What is glued to the recording is drawn through
  `VideoSceneSnapshot.recordingCamera(at:laidOut:)`. Something new on the
  recording must ask it, not `camera.state(at:)`, or it stays behind when a
  webcam layout moves the recording aside.
- Read `VideoSceneLayout.videoRect`, never `frame.padding`: only
  `VideoSceneGeometry.layout` turns the padding (one value, or four in
  `activePaddingSides`) into rectangles. `layout.fillsEdges` says that the
  recording touches or leaves an edge of the canvas; rounding and background must
  not show a seam there. Clamp a picture before scaling it when it touches the
  canvas's edge: scaling blends its border with what lies outside.
- Whatever is added at a usual place takes it through
  `VideoSceneLayout.startingRect`, or it can land where a recording runs off the
  canvas and nobody sees it.
- The color correction is skipped when it is neutral
  (`VideoColorAdjustment.isNeutral`), so an untouched project renders exactly as
  before. In general a missing field means what older builds drew, pixel for
  pixel; tests compare.
- What an editor shows for placing something is the picture that thing will lie on:
  a drawing is drawn over the untouched recording frame, or over the webcam where
  that fills the picture (`VideoEditorExporter.webcamPicture(at:)`).
- `VideoEditFade` is measured on the finished video: the first and the last
  frame are fully black. Everything added to `renderScene` goes before it.
- The old click effects tint in linear light and look darker than their color;
  that stays, or old projects would change. New effects use `filledSprite`, which
  shows the exact color.
- The scene is drawn in the color space of the recording's frame. AVFoundation
  converts a movie whose colors aren't Rec. 709 (Display P3, Rec. 2020, HDR)
  before the compositor gets its frames, and those have no color space attached,
  only tags: `EffectsVideoCompositor` asks `VideoColor.space(of:)` before it falls
  back to sRGB, or grays come out ten steps lighter.

## Clocks

- **Source time** is the recording's. Timeline items are stored on it, so an
  edit elsewhere doesn't move them.
- **Composition time** is the player item's, with cuts, speed changes, freezes
  and inserts. The preview's composition covers the whole recording, an export's
  only the trimmed part.
- **Output time** is the finished video's (`VideoOutputClock`): what lengths and
  captions show.

While a freeze or an insert plays, the source time stands still, so a source
time doesn't name a place in the edit. Use `playback.currentCompositionTime`,
`currentInsert`, `currentOutputTime` (display), `editRange` (where the edit
starts and ends, intro and outro included), `seek(toComposition:)`,
`reveal(insert:offset:)`, and `seek(toRecordingAt:)` to show the recording at an
insert's own moment.

Everything that walks the edit takes `VideoRenderPlanner.pieces(project:from:to:)`,
which contains the inserts. Never add lengths on the side.
`VideoSpeeds.Piece.holdsSource` (freeze or insert) means "uses no recording
time"; check `kind == .freeze` only where an insert must behave differently.

The player item is swapped only when `topologyKey` or `soundTopologyKey`
changes. Volumes, fades, colors, looks and transitions never swap it.

`AVAssetImageGenerator` with a tolerance fails when no frame *starts* within it.
With zero tolerance it returns the frame that shows at that time.

## Inserts: clips, pictures and title cards

- **Where they play** (`VideoInsertPlan`): exactly at the trim start is an intro
  and plays first, exactly at the trim end an outro and plays last, inside a cut
  it plays at the seam, outside the trim it isn't played. Several at one moment
  play in the order of `project.inserts`, after a freeze of that moment.
  Whatever moves a trim edge takes the inserts on it along (`inserts(at:in:)`,
  `move(_:to:in:)`).
- At the seam of a cut an insert has two time-map entries with the same
  `insertID`: it starts over the last frame before the cut and ends over the
  first one after it (`heldTime`), so nothing that was cut shows through a
  dissolve. Use `VideoTimelineMapping.range(ofInsert:)`, never a single entry.
- Sounds at an insert's moment start with the insert; overlays start after it
  (`compositionTime(forSource:timeMap:afterInserts:)`), because it would hide
  them.
- All inserted clips share at most two video tracks, however many recordings are
  joined; a clip's last frame is held under the next insert for its dissolve.
  Each clip's sound has a track of its own (`SoundTrack` source `.insert(id)`).
  An export must open `Result.insertTracks`.
- Nothing about an insert may fail a build or an export. No readable file means
  no track and no layer, and the recording's held frame shows.
  `VideoInsertLibrary` also refuses a file that is shorter than its index says:
  an interrupted copy opens normally and then fails the export that reads it.
- `VideoInsertRenderer.cover` draws last. Once an insert is all there its result
  doesn't refer to the scene, so the recording under it isn't rendered. A
  dissolve mixes the two pictures instead of laying one over the other: an insert
  can be see-through, and the recording has to fade there too.
- A fitted insert uses the recording's own frame settings. A clip of the
  recording's shape takes its place exactly (`fittedRect`), so joined recordings
  line up. Its shadow is blended on gamma-encoded values like the recording's.
- The player item ends at an outro's last picture (`forwardPlaybackEndTime`),
  because the preview's composition also holds the footage behind the trim.

## Sound

- **One place decides how loud things are**: `VideoAudioMix.ramps`. The preview
  and exports use its mix. Muting is a volume of 0 for `.recording` sounds; never
  set `player.isMuted` from the project (only a running voiceover mutes the
  player). "Mute the recording" is about the recording: the builder's
  `insertAudio` is separate from `includeAudio`.
- **Never give AVFoundation more than one sound of an edited timeline to mix
  offline** (`AVAssetReaderAudioMixOutput` with several tracks, or an export
  session over a composition with several audio tracks). Its mixer deadlocks in
  about 2% of exports once one of the tracks changes speed: 35 of 1,400 reads and
  11 of 600 sessions hung, against 0 of 2,400 with one track each. `AudioMixdown`
  reads each sound on its own and adds them up.
- **Read every sound at its own sample rate** (`SoundReader`), and resample it
  afterwards. A reader that resamples miscounts empty stretches: music at 44.1 kHz
  came out 1.3 ms early for every second of silence before it, 76 ms after a minute.
- AVFoundation honors volumes above 1, but slows any change down to full scale in
  25 ms. Set ramps from the last to the first: it searches all later ones for
  each, which takes seconds in a long talk. A new `audioMix` on a playing item is
  heard about 0.2 s later without a gap, as long as it carries the item's own
  limiter tap; another tap interrupts the sound.
- The preview matches exports only with `audioTimePitchAlgorithm = .spectral` and
  `allowedAudioSpatializationFormats = []`.
- Added tracks keep their file's sample rate as `naturalTimeScale` and never reach
  past the picture. Loops are inserted back to back in that scale, so they have no
  seam.
- A sound whose start was cut or trimmed away starts at the next kept moment, from
  its own beginning, unless it would be over by then.
- Exports wait for what the preview starts without (speech for ducking, the
  cleaned-up microphone): `VideoExportJob(after:)` holds a copy of the project from
  the click. A sound file that is missing is left out, never an error.
- `MicrophoneCleanup` subtracts the delay of each filter, so its file has the
  recording's clock to the sample. Raise its `version` when the chain changes: the
  name of the file is made of it and the recording's content.
  `AUSoundIsolation`'s parameters must be set before `AudioUnitInitialize`; set
  later they shift the output in time.
- Click and key sounds are one silent file with the sounds in it, not a piece per
  click: 1,500 short pieces make a timeline 6 to 22 s slower to read. The
  composition owns the file. Never read a key's text or code for them.

## Voiceover

- Its place is worked out from the item's timebase and the host's clock, read while
  both run. Nothing may swap the player item meanwhile
  (`VideoEditorPlayback.keepsItem`).
- The file is written while it is spoken. `voiceover-*.json` beside it says where it
  belongs, and stays only after a crash; the editor restores it from there.

## Webcam layouts, placement and background

- Layouts live on the source clock, like zooms, but their moves are timed on the
  recording without its cuts (`CameraLayoutPath`): a layout whose start was cut out
  moves in right after the seam, and two layouts that a cut brings together flow
  into each other.
- A pose is a plain linear blend of two poses. Both ends are functions of the same
  moment (zoom, bubble), so nothing can jump where a move begins or ends. Add to
  `CameraPose`, never a special case beside it.
- `VideoSceneRenderer.drawCamera` is the only place that draws the webcam. A layout
  that has just begun looks exactly like the bubble it leaves.
- A side by side recording is drawn from the frame's own pixels with the frame's
  shadow and border (`CameraLayoutArt` goes through `VideoSceneArtCache`): whatever a
  frame can look like, a moved recording looks the same.
- A webcam track that starts late has an empty edit in front, so its `timeRange`
  lies; only `segments` tell where its pictures are (`CameraEnds`). With a layout in
  the project the first and last picture are held to the ends of the take.
  That is the only thing about layouts that rebuilds the player item (`|cam+` in the
  topology key).
- A person without a room is cut off by the canvas and the recording, never by the edge
  of a side by side tile, which nobody can see (`CameraPose.reach`).
- Artwork for moving pictures leaves out the shape that casts the shadow
  (`VideoSceneArtCache(hidesCaster: true)`): on its way into a tile a picture is rounder
  than the tile, and the shape would show at its corners. Background and shadows are
  drawn once a frame; only the recording is drawn again for every sample of motion blur.
- The mask of a camera frame depends on that frame and the five before it in the
  recording, never on how playback got there, so the preview settles on what the
  export writes. Frames are told apart by a hash of their content
  (`CameraMatte.key`): a composition repeats and skips frames and doesn't say which
  one it hands out.
- One reused `.balanced` request: its masks are the same every time. `.fast` keeps
  state from picture to picture, `.accurate` takes three times as long.
- The preview never waits longer than most of a frame for a mask. It shows the
  nearest one it has, blurs everything while there is none (the room must never
  show), and draws a paused frame again when its own mask is there. An export waits
  for every frame's own mask and fails rather than writing the room.
- An export loads the model before it reads anything (`needed(by:)?.warmUp()`): the
  first time on a Mac the model is compiled for about a minute, and a reader that
  waits that long is stopped by `MediaExportPump.stallLimit`. One frame may take 30 s
  (`CameraSegmenting.patience`), which has to stay below that limit.
- The stage's camera handles lie under `VideoStageOverlay`: the handles of a selected
  item win.

## Looks

- A look never holds what belongs to one take: crop, trim, timeline items, volumes,
  `color` and the fades stay on `VideoProject`. A preset stores the whole
  `VideoLook`, so whatever is added there is saved and applied with it. Applying one
  never turns "Shortcuts only" off, or a look saved from another video could show what
  was typed in this one.
- Pictures are copied, never referenced: into the look's own file in `VideoLooks/`
  when it is saved, into the project folder when it is applied. `VideoLooks/Last/`
  holds the picture of the look used last, for the next new take.
- A `.shootlook` file may come from anyone. `VideoLookFile` refuses files over 40 MB
  unread, checks an embedded picture's real type and pixel size before decoding,
  accepts a wallpaper only if it is a file directly in /System/Library/Desktop
  Pictures, and never keeps a path. Exported pictures are encoded anew, so a photo's
  place and camera don't travel.
- Zooms are placed on a take's first opening only (`takesFirstAutoZoom`): the project
  records it (`placedZoomsOnOpen`) and saves at once, so undoing or deleting them is
  final.

## Export

- No Studio export uses `AVAssetExportSession`. Every movie goes `VideoTranscoder` →
  `MediaExportPump` → writer. The session hung for good twice in about 4,000 exports,
  and its best preset halves the frame rate of 60 fps above 1080p. (Captions still use
  one to extract sound for speech recognition.)
- `MediaExportPump` reads every track on its own queue; never read two outputs of one
  reader on one queue. 60 s without a sample (`stallLimit`) fail the export, and a
  stuck read is left behind after 5 s. So anything slow must be ready before the pump
  starts.
- High is `VideoExportEncodingPlan` with quality `.high`: look-ahead 16, B-frames, a
  key frame every 2 s, minimum QP 18. Which properties apply is asked of the encoder
  when the export starts (`outputSettings(accepts:)`): an input raises an exception for
  one it doesn't know, and the software encoder (above 4096 px, virtual machines)
  knows fewer.
- Everything a movie's export needs from the editor is read when the button is clicked
  (`VideoEditorExporter.Order`). An export that has to wait first, for a sound that is
  being cleaned up or listened to, is a job of its own (`VideoExportJob(after:)`): it
  shows what it waits for, can be cancelled, and starts its progress over once it
  writes. What was edited meanwhile isn't in it.
- **Transparent files.** Only what is a picture is in them: the recording, clips,
  pictures and their shadows, texts, the webcam, a card with a color of its own. The
  background isn't, nor the black beside an unframed picture. The fade goes to nothing,
  by opacity. Laid over the edit's background, such a file gives the opaque export
  again; `VideoTransparentFileTests` does that.
- A movie's pixel values are not sRGB. Pictures of a frame and GIF frames are converted
  from the color space the frame's tags describe (`VideoColor.space(of:)`, then
  `inSRGB(_:)`); labelled sRGB as they are, they come out about ten steps darker.
- Extension, file type and content type come from `VideoExportFormat`; never hard-code
  `"mp4"` or `"gif"`. HEVC is written as `hvc1` so QuickTime and Safari open it.
- `VideoEditorExporter.needsRender(_:)` must know every setting: the source is copied
  as is only when a render would write the same.
  `VideoExportSettingsTests.testEverySettingDecidesWhetherTheSourceIsCopied` fails
  naming a setting that was forgotten.
- A finished file is checked against `VideoTranscoder.Request.checkPlan`, which is
  derived from the timeline the builder returned, never from the project. A mismatch
  throws, and `AtomicMediaSave` never publishes it. The rules must not refuse a good
  file: `VideoExportCheckTests` has the awkward edits.
- "Fit under" never publishes a file over its limit. There is one second try, with the
  ratio that was measured.
- What a limit takes away, in this order (`VideoExportSizePlan.ladder`): bitrate, down
  to what this picture needs to stay sharp (`readableShare`; more of it when a zoom,
  another video or the webcam moves over it, `addsMovement`), 60 to 30 fps, pixels,
  15 fps. The pixels small text needs (0.7 to a point of the recorded screen) go only
  after the frames, and the panel then warns.
- Read a file's size with `FileManager.currentSize(ofFileAt:)`. `URL.resourceValues`
  caches its answer in the URL object, and copies share it: the second try was judged
  by the size of the first.
- `MediaExportCoordinator.Job.statusText`, `paceText` and `timeLeftText` are the only
  texts about progress; observe a job with `observe(_:)`. Progress 1 means "everything
  is rendered", shown as "Finishing file…". Nothing ever says 100%.
- A picture of a frame goes through the export's own composition at the source's rate,
  on the preview's clock: a freeze is one source time but many moments.
- A preset is only what its format uses (`applied(to:)`); picking one never edits the
  video.

## Panels and timeline

- Every imported file goes through
  `importMedia(from:prefix:fallbackExtension:status:refusal:finish:)`, and a refused
  one leaves no copy. Imports run one at a time (`VideoImportQueue`): work that needs an
  import to be done first is added to the queue, never dropped.
- A field whose text is live in the picture (`liveTextField`) ends its undo step after
  0.8 s without a key. Undo and redo call `inspector.endTyping()` first; a field left
  open would write the old text back.
- A control that changes which rows a panel has calls `rebuildSoon()`; the panel keeps
  its scroll position.
- An insert's block has a size of its own (`VideoInsertBlocks`), so its rows depend on
  the timeline's zoom: `layoutInserts()` runs whenever the scale changes. Never use an
  insert item's `start` and `end` for its place on screen; use `itemRect`.
- `PopoverHelper.show(appearance:)` fixes a popover's look; without it, a change of the
  toolbar's appearance repaints it.

## What is stored

In a take's folder, beside the movie: `<take>.project.json`, `cursor.mstl`,
`markers.json`, `camera.*`. For other files the project is in
`Application Support/…/VideoProjects/`. The project's folder also holds `sound-*`
(imported), `voiceover-*.caf`, `voiceover-*.json` (only while one is recorded, or after a
crash) and `clean-<hash>.m4a`. Saved looks' pictures are in
`Application Support/…/VideoLooks/`.

UserDefaults, all exported with the settings:

- Looks: `videoEditorLook` (the look used last), `videoLookPresets` (JSON),
  `videoDefaultLookPreset` (id; missing or deleted = the look used last),
  `videoAutoZoomNewRecordings` (missing = off). A look's background picture is not
  exported with the settings: on another Mac such a look shows its gradient. A
  `.shootlook` file takes the picture along.
- Export: `videoEditorExportFormat` (mp4, hevc, prores422, prores4444, gif, audio; one
  this Mac can't encode falls back to mp4), `videoExportFrameRate` (missing = the
  source's), `videoExportSizeLimit` (MB, missing = none),
  `videoExportTransparentBackground`, `gifExportLoop` (forever, once, threeTimes),
  `videoExportCustomPresets` (JSON).

## Tests and probes

- `VideoStudioTogetherTests` puts everything into one edit and checks the finished files
  frame by frame. Extend it whenever something new can be in a video.
- `VideoInsertFixture.swift` makes movies and pictures whose every frame carries its
  file's color and its own number. `StudioAudioFixture.swift` makes takes with tones,
  clicks and keys, and measures levels, onsets and drift in what was exported.
  `CameraTakeFixture.swift` makes takes with a webcam; `CameraMatteTests` has a stub for
  the person model, which no test loads (`VideoRenderPlanner.cameraSegmenter`).
- `scripts/probe-video-editor.sh` builds the whole app from a private copy under an id of
  its own and drives a real Studio window with the commands in
  `VideoEditorWindowController.probe(_:)`. `--build-only` keeps the app, `--app PATH` uses
  it again.
