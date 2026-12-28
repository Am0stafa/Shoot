# Studio internals

For whoever changes the video editor. [CLAUDE.md](../CLAUDE.md) has the rules
for the whole app; this file has the map of Studio and the rules behind it.
Each rule is here because breaking it caused, or would cause, a bug that is
hard to see.

- [Files](#files)
- [What is drawn, and in which order](#what-is-drawn-and-in-which-order)
- [Covers that follow](#covers-that-follow)
- [Finding private text](#finding-private-text)
- [Filling the canvas](#filling-the-canvas)
- [Clocks](#clocks)
- [Inserts: clips, pictures and title cards](#inserts-clips-pictures-and-title-cards)
- [Overlays and drawings](#overlays-and-drawings)
- [Captions](#captions)
- [Sound](#sound)
- [Voiceover](#voiceover)
- [Webcam layouts, placement and background](#webcam-layouts-placement-and-background)
- [Looks](#looks)
- [Export](#export)
- [Reading an edited film](#reading-an-edited-film)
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
| `VideoCensorSegment.swift`, `VideoCensorPath.swift` | Covers, and where a cover is that follows what it hides |
| `VideoChapters.swift`, `VideoTimecode.swift` | Pure: markers into chapters for YouTube; a time somebody typed |
| `VideoOutputClock.swift` (`+Import`) | Source time to finished-video time, and back for imported subtitles |
| `VideoCaptionWord.swift`, `VideoCaptionEditing.swift`, `VideoCaptionLooks.swift` | When each word of a caption is said; correcting, splitting and joining captions without losing that; styles |
| `VideoLookPresets.swift`, `VideoLookFile.swift` | Saved looks and the `.shootlook` format |
| `VideoCustomGradient.swift`, `VideoFramePadding.swift`, `VideoColorAdjustment.swift` | Parts of a look or project, with their limits |

`macshot/Capture/`: rendering, sound and files, without windows

| File | |
|---|---|
| `VideoCompositionBuilder.swift` (`+Inserts`) | The timeline as an AVFoundation composition |
| `VideoTimelineMapping.swift` (`+Inserts`) | Source time ↔ composition time |
| `VideoSceneGeometry.swift`, `VideoSceneLayout+Placement.swift` | Canvas and frame layout; where something new starts |
| `VideoFillWindow.swift`, `VideoFollowPath.swift`, `VideoTextFit.swift` | Pure: the part of a recording that fills a canvas of another shape; where it is at every moment; a title's lines and size there |
| `DrawnTimes.swift` | Which frame of the recording is in the picture that shows |
| `DullPartFinder.swift`, `MarkerZoomPlanner.swift` | Pure: where a recording only waits, or somebody only types; a zoom for each marker, never across a cut or a join |
| `VideoSceneRenderer.swift` (`+Camera`), `VideoSceneBuilder.swift` | Draws a frame; builds the snapshot it is drawn from |
| `VideoAnnotationMotion.swift`, `VideoAnnotationRasterizer.swift` | Entrances and pixels of drawings |
| `CaptionClock.swift`, `CaptionSegmenter.swift` | Pure: when a caption shows and which word is lit; words into captions a reader can follow |
| `CaptionArtwork.swift`, `VideoSceneRenderer+Captions.swift` | Lines, pages, fonts and pixels of captions |
| `CaptionImport.swift`, `SubtitleFormat.swift` | SubRip and WebVTT files, in and out |
| `Transcription/SpeechEngine.swift`, `SpeechServices.swift` | Pure: which recognizer hears which language; everything taken from macOS, behind a protocol |
| `Transcription/AnalyzerSpeech.swift`, `SpeechHearing.swift` | `SpeechAnalyzer` of macOS 26: its models, its answers as they come; pure: phrases and guesses into words |
| `Transcription/SpeechSound.swift`, `SpeechAligner.swift` | A track read as one gapless channel; pure: words put where the voice is |
| `Transcription/SpeechTurns.swift` | Pure: what was said in each of a recording's sounds, put together as one conversation |
| `VideoCaptionTranscriber.swift` | `SFSpeechRecognizer`, for older systems and for languages the newer recognizers don't know |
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
| `WriterInputFeed.swift` | Fills a writer's input, for exports and the recorder, also when macOS never asks for more |
| `WatchedReads.swift` | Reads for everything that isn't a movie, which end when nothing comes any more |
| `VideoExportJob.swift`, `VideoExportCheck.swift` | One export: write, check, try once more when over a size limit |
| `VideoExportFormat.swift`, `VideoExportFrameRate.swift`, `VideoExportSizePlan.swift` | Formats, rates, and what fits under a number of bytes |
| `VideoFrameGrab.swift` | One frame of the edited video as a picture |
| `CMTime+Nearest.swift` | A moment on a frame as the tick it lies on, not the one before |
| `VideoColor.swift` | What a frame's color values mean, from its tags: for the compositor, GIFs and pictures of a frame |
| `VideoCensorPictures.swift` | Covers for the pictures along the timeline |
| `PrivateInfo/CoverFollowing.swift`, `ScreenFollower.swift` | A cover through the recording, both ways; a piece of the screen found again in the next frame |
| `PrivateInfo/MovieFrames.swift`, `LumaPlane.swift`, `PlaneHistory.swift` | A recording's frames one after the other, forwards or backwards, in a fixed amount of memory |
| `PrivateInfo/PrivateInfoSearch.swift`, `PrivateInfoFindings.swift` | The search for private text through a whole recording; when and where each text was in sight |
| `PrivateInfo/ReadMap.swift`, `ScreenText.swift`, `LookComparison.swift` | What of the screen has been read, while it moves; the text read so far, along with its page; whether two places look the same |
| `PrivateInfo/TextTrail.swift`, `StripComparison.swift` | A text followed while it is typed, deleted or cut off; thin strips of it |
| `GIFExporter.swift`, `GIFEncoder.swift`, `GIFFile.swift` | GIFs, and reading a finished one |
| `VideoMediaInfo.swift` | What an imported file is |

`macshot/UI/Editor/`: `VideoEditorWindowController` and its extensions
(`+Export`, `+Frame`, `+Import`, `+Audio`, `+Voiceover`, `+Inserts`, `+Drops`,
`+Drawing`, `+Captions`, `+Covers`, `+Privacy`, `+Transport`, `+QuickEditing`, `+Zooms`,
`+DullParts`, `+CameraLayouts`, `+Markers`, `+Take`, and the probe commands `+LooksProbe`,
`+CameraProbe`, `+InsertsProbe`, `+OverlaysProbe`, `+FillProbe`, `+CaptionsProbe`,
`+QuickEditingProbe`, `+PrivacyProbe`).

`macshot/UI/Editor/Video/`

| File | |
|---|---|
| `VideoEditorDocument.swift` (`+Looks`) | The project being edited, undo, autosave; applying looks |
| `VideoEditorPlayback.swift` (`+Shown`), `VideoRenderPlanner.swift` | The preview's player, and which frame it shows; every composition, for preview and exports |
| `VideoShuttle.swift` | Pure: what J, K and L do, where a run and a loop begin and end |
| `VideoStageView.swift` (`+Drops`), `VideoStageOverlay…`, `VideoCameraBubbleView.swift`, `VideoCameraBubbleEditing.swift` | The preview and the handles on it |
| `VideoTimelineView.swift` (`+Items`, `+Inserts`, `+Drops`, `+QuickEditing`), `VideoTimeline+Sounds.swift`, `TimelineThumbnails.swift` | The timeline |
| `VideoTimelineIndex.swift`, `VideoTimelineLabel.swift`, `VideoTimelineMapping+Items.swift` | Pure: which items are at an x; what fits into an item; the stretch of the edit an item fills |
| `VideoItemPlacement.swift`, `VideoItemCopies.swift` | Where copies and nudged items may go; duplicating an item of any kind |
| `VideoDullParts.swift` | Speed Up Idle Time and Typing: what macshot knows about activity, and what is left of it as speed segments |
| `VideoMarkerTools.swift`, `VideoMarkerList.swift`, `VideoZoomTools.swift` | Markers of a new project, zooms and chapters at them, their list; all zooms at once |
| `VideoFollowPaths.swift`, `VideoPicturePlaces.swift`, `VideoStageView+Fill.swift` | On a filled canvas: the cached path; texts and pictures kept at their place; the handles |
| `VideoShortcutsView.swift` | The popover with all keys |
| `VideoInspectorView.swift`, `VideoInspector+….swift`, `VideoLookControls.swift`, `VideoGradientEditorView.swift` | The panels, one file for each; `+Rows` has the rows they share, `+InUse` rebuilds a panel once nobody types in it |
| `VideoInsertLibrary.swift`, `VideoSoundLibrary.swift` (`+Effects`), `VideoMicrophoneCleaner.swift` | Media of a project, cached |
| `VideoSoundClock.swift` | Recording's clock ↔ edit's clock for added sounds |
| `VoiceoverSession.swift`, `VoiceoverOverlayView.swift`, `VoiceoverNote.swift` | Recording a voiceover; what a crash leaves behind |
| `VideoEditorExporter.swift` (`+Inserts`), `VideoExportPanel.swift`, `VideoExportPresets.swift`, `VideoExportForecast.swift`, `VideoExportCanvas.swift` | Exports and their panel |
| `VideoDroppedFiles.swift` | Sorts dropped files by what they can become |
| `VideoFrameAnnotator.swift`, `VideoFrameCanvas.swift`, `VideoEditorExporter+Drawing.swift` | The window for drawing on a frame, what it offers, and the picture that is drawn on |
| `VideoEditorPlayback+Overlays.swift` | An overlay's own time during freezes and inserts, and the way back |
| `VideoOverlayEditing.swift` | Pure: moving, scaling and timing overlays |
| `CaptionListView.swift` | The captions as a list to correct |
| `CaptionTranscription.swift` | The job behind Generate Captions and Remove Pauses: language, progress, what was heard |
| `VideoCoverFrames.swift` | Which frames of the recording a cover hides, and the covers for pictures of it |
| `VideoCoverFollower.swift`, `VideoUnfinishedCovers.swift` | The job behind Follow; what files wait for |
| `VideoPrivacySearch.swift`, `VideoInspector+Privacy.swift` | The job behind Find Private Information, and what of its list is to be hidden; the panel |
| `VideoInspector+Covers.swift`, `VideoStageView+Covers.swift`, `VideoTimelineView+Covers.swift` | A cover's panel, its box on the stage, its bars on the timeline |
| `VideoProjectFolder.swift` | Which files beside a movie are edits, and which copies none of them uses |
| `VideoJobProgressView.swift` | What a job in the background is doing, how far it is, and Cancel |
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
  else would be hidden there without a word. The exception is what hides something in a
  drawing: it always lies on the recording and moves with it, and is on the webcam's picture
  as well while that fills the canvas (`coversOnWebcam`), since either can be meant.
- Timed effects are half-open: the frame at an item's end belongs to what comes
  next (1 µs tolerance). Censors, and what hides something in a drawing, still cover
  that frame.
- A cover begins and ends with a whole frame of the recording (`VideoCoverFrames`), not in
  the middle of it: a file would show what it hides for a moment too short to notice. What
  everyone can see, because it is up for more than 0.1 s in the recording and in the edit,
  stays as it was put. Whatever hides something gets its times from
  `document.coverTimes(of:)`, never from the item itself.
- What hides something never fades. `Annotation.isRedaction` decides, not the tool:
  covers in a drawing, an opaque filled shape among them, are a layer of their own
  (`AnnotationLayerSnapshot.isCover`), there from the drawing's first frame to its last
  whatever entrance and exit it has.
- While the camera moves, those covers are also painted into the recording's frame before
  it is blurred (`covered(_:by:placed:…)`). A blur mixes each pixel with its neighbors, so
  what a cover hides would show beside it.
- Blur samples never share a transformed picture. Core Image can weight such a picture
  once for each sample that uses it, and the frame comes out too bright. Every sample
  goes from the recording to the canvas in one transform (`applyCamera(_:placed:…)`);
  `MotionBlurBrightnessTests` compares.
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
  a drawing is drawn over the recording's frame with everything that hides something in
  it and with its corrected colors (`VideoEditorExporter.recordingPicture(at:reopening:)`),
  or over the webcam where that fills the picture (`webcamPicture(at:reopening:)`).
  Loupes and blurs keep pieces of what they are drawn on: over a plain frame they would
  bring back what the video hides.
- A loupe in a drawing keeps the picture its lens had at Done. What something else hides
  there, now or later, is painted over in it (`VideoRenderPlanner.hiddenPlaces(in:of:)`), at
  the place it had when that picture was taken (`VideoAnnotationSegment.pictureTime`): the
  page may have scrolled since. Anything new that can hide a part of a video belongs there.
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

## Covers that follow

A cover (`VideoCensorSegment`: blurred, pixelated or solid) can go along with
what it hides when a page scrolls or a window moves. One mistake here publishes
somebody's password, so every rule leans to one side: too much covered, for too
long, rather than a single frame too little.

- `VideoCensorPath` says where the cover is at every moment of the recording. Its times
  belong to the recording, not to the item: moving the item's edges never shifts the path
  under it. A key holds until the next one. What a screen recording shows jumps from frame
  to frame, and a straight line between two places would be wrong in every frame but two.
- Two questions, two answers. `rect(at:)` is what gets covered: everywhere the path is
  within `margin` (0.034 s, about a frame) of the moment, because a frame's time reaches
  the renderer through several clocks. `spot(at:)` is the box on the stage that the user
  drags. Whatever paints asks the first, through `VideoCensorSnapshot` or `PictureCover`.
- `VideoCensorSegment.rect` is everywhere the path ever is. An older build, or a path that
  can't be read, then covers too much and never the wrong place.
- What isn't known is kept, not hidden. `lost` holds the stretches in which following had
  lost its target and the cover waits where it was last sure; `followed` how far anybody
  has looked. `unsure(in:)` joins them, and the timeline, the panel ("Show Me", "The Box Is
  Right") and exports all ask that.
- Dragging the box corrects the path from that frame on, up to the next place the user has
  set or to where following had lost its target. Before that frame nobody knows since when
  the old place was wrong, so there the cover lies on both.
- A path has at most 4,000 keys. Beyond that, neighbors become one key that is in both
  places. Stored values are rounded outwards.

Following (`CoverFollowing`, run by `VideoCoverFollower`) reads the recording once
forwards and once backwards from the frame on screen; ask
`playback.startOfFollowing(…)` for that frame, a paused preview can show the one before
the playhead's.

- `ScreenFollower` compares pixels and doesn't track an object: what moves on a screen is
  moved as it is, by whole pixels and by any distance. The piece is cut into blocks that
  vote, each by its shape, so a selection, a fade or a pointer over it doesn't fool it. What
  lies around the piece votes too. In a list that scrolls by whole rows the next row nearly
  passes for the piece: one letter that differs speaks against a place, and what is there now
  is looked up in the frame before.
- Out of sight isn't the end. While its page is there and says where it is, the cover goes
  along. When the page is gone too, the cover waits in its last place, larger. Either way all
  of the frame is searched every `searchEvery` seconds (another page can have the same
  toolbar), and what comes back is followed back to the frame it came in.
- "Follow While Visible" looks through the whole take, not until the target is first gone.
  The item then lasts from the first to the last time it was seen, and a little longer
  (`holdWhenHidden`, `holdWhenGone`): things fade, and the last rows of a line hold too
  little to be recognized.
- Never from one take of a joined recording into the next (`CoverFollowing.span`): what
  looks alike there is something else.
- `MovieFrames` has a reader of its own and hands on one frame at a time; `PlaneHistory` keeps
  the last ones as brightness only, within a fixed amount of memory. An hour-long take
  needs no more than a short one.

What is made while a cover is still being worked out waits for it:

- `VideoUnfinishedCovers` belongs to the document and knows the work that goes on.
  `VideoAfterCovers` takes the project at the click, waits for the work that concerns
  it, puts the result into that copy and only then builds the export. Every output that has
  a picture goes through it, or it shows the cover standing still.
- It doesn't go out when following was stopped, failed or was overtaken by a change of the
  box, nor when the box may be wrong in a part that the file shows: nobody has looked there yet.
- The work belongs to whoever needs it. Closing the editor doesn't stop it while an export
  waits, and it stops once nobody does.

The pictures along the timeline come straight from the recording and never see the
compositor. `PictureCover.paint` blackens what is covered in them, by a drawing too
(`document.pictureCovers()`) and whatever the style: a blur of a picture that small would
hide too little.

## Finding private text

**Find Private Information…** reads the text of a whole recording and lists what
`SensitiveTextDetector` takes for private. It covers nothing before somebody has chosen it.

- Reading a picture takes the better part of a second, and a recording has thousands of
  frames. `ReadMap` knows what of the screen has been read. It goes along with the picture:
  what was read counts as read for as long as it stays, wherever it moves, and when it comes
  back from under a pointer. What is new is read once it rests, and what begins to go is read
  before it is gone. Where something else comes in every frame, a film or a page that zooms
  in, it is read now and then, and always when it goes after it had rested.
- A text that dissolves into another one looks the same from one frame to the next. So each
  place is also compared with what it showed when it last counted as new or was read, a few
  times a second and only once it rests (`findSlowChanges`). In the middle of a dissolve it
  would be read too, and its cover would look for something half faded from then on.
- A password is known by the word beside it or above it, and the two are rarely read
  together. `ScreenText` keeps what was read along with its page: above and below what can be
  seen of it, and in its place while another page is there. The detector sees all of it.
- What was found is followed from the frame it was read in, forwards with the rest of the
  recording and back to where it came into sight (`TextTrail`). It is covered while any strip
  of it looks out, and while it is typed or deleted letter by letter. A text that comes and
  goes gets one cover for each time.
- A window that fades in is often read before it is all there, with the page under it shining
  through. Going back from that frame, the text gets weaker and the page stronger. So
  `ScreenFollower` knows how strong everything was at first: what is much stronger by now isn't
  the text, and what was fading when it went doesn't leave a rest to follow (`wasStrong`).
  Otherwise the cover would stay on the page for as long as that is there. Some of the page can
  be read with the text, too, and a rest without any of the text's letters is none (`firstInk`).
- **What couldn't be read is part of the result** (`Outcome.unread`, `isReaderFailing`). "No
  private information was found" is said only when `isComplete`. The fast text model doesn't
  count as reading. An animation of less than a second is worth a warning only when something
  private came or went with it (`isGlimpse`): it is on screen then, in other sizes and places.
- The picture can change its size in a movie that was joined from others. Nothing is in its
  place then, so another take begins.
- **What was read never leaves the memory.** The list and its small pictures go with the
  window. The project gets rectangles, times and the kind of text (`VideoCensorSegment.finding`,
  and `group` for the covers of one search). A log line, a label for VoiceOver or a probe's
  answer names the kind, never the text.
- Whether something is hidden is read off the covers in the project
  (`VideoPrivacySearch.hidden`) and never remembered, so Undo, a deleted cover and a second
  search agree with the list, and nothing is covered twice.
- A file that is saved while the search runs waits for it like for a box that is being
  followed. It isn't made when it would show something that was found, or a part that couldn't
  be read: somebody has to look at that first. A search that ends while a save panel is open
  is asked as well (`VideoUnfinishedCovers.questions`), or its answer would come behind the
  panel and nobody would see it. What counts is the part of the recording the file shows: a
  saved frame can be one that the trim leaves out.
- Every step of Undo holds the whole project. A page full of addresses that scrolls gives
  hundreds of thousands of places, so those of one search are limited together
  (`PrivateFinding.limited`). With fewer of them each is larger, never smaller.
- The last frames are kept to look back in them, up to 200 MB (`PlaneHistory`). A text that has
  gone keeps none of the frames it was followed through (`Past`): one of a 5K display is 15 MB.
- The text model comes in parts, and macOS prepares each of them when a picture first needs it:
  half a minute more, long after the first answer, and minutes on a busy Mac. A search waits
  for that (`OCRServiceClient.Timing.hardDeadline`), and a service that follows one that was
  too slow gets longer than that one.
- In a real recording no two frames are quite the same, because it is compressed. The test films
  aren't, so equal frames are skipped there. What is to be done once must not wait for two
  equal frames: a text behind a window was looked for again in every frame that way, and a
  recording of 14 seconds took four minutes. Try changes on a compressed recording too.
- Captions, keystrokes, the webcam and added clips aren't searched, and the panel says so.

## Filling the canvas

Where the canvas has another shape than the recording, the recording can fill it
(`VideoFrameStyle.fillsCanvas`), and a window over it follows the pointer.

- **A filled canvas is a camera, not another layout per frame.** `scene.layout` is constant:
  the scene with the window in the middle of its ways (`VideoFillWindow.layout`), and
  the recording reaches past the canvas in it (`layout.reachRect`). `CameraState.placement`
  is one transform for where the window is and how close a zoom is. So whatever asks
  `recordingCamera(at:of:laidOut:)`, as everything on the recording must, moves with
  it. Never compute the window's place anywhere else.
- `layout.fill` says that the recording fills the canvas. `layout.crop` is then the window
  at rest; the user's crop is `layout.reach`.
- What is on the recording (censors, drawings, pointer, clicks, zooms) uses the camera.
  Texts, overlays, captions, keystrokes and the webcam are on the picture: they use
  `scene.layout` with a camera that stands still (`CameraMoment.still(on:)`).
- **What lies on a filled recording ends where its picture ends.** That is the canvas's
  edge, except in a file of another shape (an exact export size): the picture is in the
  middle of that one, with background beside it (`layout.hasSurround`). Everything on the
  recording goes on a clear layer there and is cut at `layout.videoRect`; side by side
  cuts at the recording's tile. Draw what belongs to the recording before that cut, and
  what belongs to the canvas after it. The preview can't show a mistake here: it never has
  another shape than the canvas.
- The camera is applied before the recording is cut off at the canvas and before the
  background, or the picture would have an edge. Motion blur never reaches back over a
  cut: `state(at:of:)` takes the frame it is for.
- The path runs on the edited clock at 60 samples a second and is read by source time. It
  takes its time in a sped-up part and stands still in a freeze or an insert. Every part
  that plays without a jump (`VideoFollowPaths.runs`: between cuts, each take of a joined
  recording) starts with the window settled; after a cut it stays where it was if the
  pointer is still near its middle.
- The window looks 0.3 s ahead (`lead`), rests while the pointer stays within the dead zone
  of following zooms for 1 s (`stay`), and waits while the pointer is where it can't go.
  At rest its edges are between whole pixels: that picture is the recording's own. A
  following zoom and the window are one movement.
- **Texts and overlays are stored on the recording, but keep their place in the picture.**
  `VideoEditorDocument.edit` puts them there after every edit that changes what the picture
  shows, through `VideoPicturePlaces`, inside the same undo step. Code that changes the
  project past `edit` must do the same.
- **`clampedRect` only keeps damaged values out** (0.002 of the recording). What is small on
  a recording is a very small part of it in a narrow window, and `VideoPicturePlaces` maps
  through it: a larger limit makes things grow when the recording fills the canvas, and
  they stay like that. How small somebody can make one by hand is measured in what the
  picture shows (`VideoEditorDocument.scaled(_:by:)`, `VideoStageView.smallestSide`).
- Automatic zooms are gentler, because the recording is enlarged already. `zoomLevel` keeps
  what was planned: read a level through `shownLevel(in:)` and set it through
  `set(level:in:)`.
- A text's size is measured by the canvas's short side (`layout.textReference`).
  `VideoTextFit` breaks its lines at one fixed size, so they are the same in the preview and
  in every export, and makes it smaller until it fits.
- While a zoom is selected the stage holds the window (`Options.heldWindow`): the zoom's
  frame decides where the window goes, so it would run away from the mouse.
- An inserted clip of the canvas's shape fills it, any other one is fitted on the
  background: cutting its sides off could hide what it is about.
- Known limits: the window for drawing on a frame shows the whole recording, as with a
  crop, and a filled 9:16 canvas at 1080 × 1920 enlarges a 1080p recording 1.8 times.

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

**The preview can show the frame before the playhead's.** Its clock and the recording's
frames have grids of their own: with frames 12 ms off the preview's grid, 13 of 30 pauses
did. Whatever starts from "the frame on screen", such as a cover that follows, asks
`playback.shownSourceTime`, which knows from the compositor (`DrawnTimes`) what it drew
last. And a moment that may lie on a frame becomes a `CMTime` through
`CMTime.nearest(_:timescale:)`: `CMTime(seconds:preferredTimescale:)` cuts off, so 22/30 s
becomes a hair before that frame and the one before it is read. Presses of an arrow key
add up to such times.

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

## Overlays and drawings

- An overlay runs on output time. Get and set its own time through
  `playback.localTime(of:)` and `playback.seek(to:of:)`; the source time stands still
  during a freeze or an insert, and keyframes set there would land on each other.
- An export begins at the trim start. An overlay that began earlier and is still on
  screen has a start below 0 (`OverlayInput.earlierStart`, `Result.overlaysUnderWay`),
  never none, or the file lacks what the preview shows. Everything laid over the picture
  ends with it: a composition is as long as its longest track, and exports write all of it.
- `VideoOverlaySegment.clampedRect` is the only clamp for an overlay's place, with one
  factor for both sides. `VideoProject.normalizedRect` cuts the sides one by one and is
  only for regions without a shape of their own.
- Shorten an item with keyframes only through `VideoKeyframes.trimmed`, from the
  keyframes it had at mouse-down. It keeps the value and the rest of the easing at the
  cut (`easedFrom`, `easedTo`). The decoder does the same, so the preview and an export,
  which works on a decoded copy, agree.
- The Annotate window's canvas has the drawing's own size (`canvasSize`) and never grows
  or shifts, or a cover would no longer lie on what it hides. `VideoFrameCanvas`
  overrides what `OverlayView` offers (`offers(_:)`, `canvasGrows`,
  `placeForAddedImage(of:)`). Whatever ends an edit there goes through `complete()`,
  which waits for a running redaction.

## Captions

- They live on the recording's clock as a `CaptionMoment`: a source time, plus how long a
  freeze or an insert has held it. Never turn a caption's `startTime` into a time of the
  video: ask `CaptionClock` (picture, list) or `VideoOutputClock` (files). A caption
  without `startHeld` is from before moments were known and keeps its old timing.
- Words point at characters (UTF-16) of the caption's text. Change both together with
  `VideoCaptionSegment.set(_:words:)`; corrections go through `VideoCaptionEditing`, which
  keeps the words that stayed and with them their times.
- Two captions never overlap: the timeline and the list keep them apart.
- `VideoCaptionStyle.isPlain` captions take the drawing path they always had, pixel for
  pixel. A new field of the style must count there. The one exception is a caption with
  known moments that would not fit the canvas: it is wrapped like the other styles, where
  an old project's keeps running off the edge.
- Lines are laid out once, on a canvas whose short side is 1080, never at the preview's
  size: fonts are spaced differently at other sizes, and an export would break its lines
  elsewhere.
- **Nothing that is said leaves the Mac or reaches the log.** macOS downloads a language's
  model from Apple (`AssetInventory`), and only after Generate Captions; Remove Pauses
  never starts a download.
- `SpeechSupport.engines(for:)` decides which recognizer hears a language, best first, and
  the next one is tried when one fails. macOS's own `supportedLocale(equivalentTo:)` gives
  another region every time.
- The recognizers' times are up to half a second early, so every transcript goes through
  `SpeechAligner`: 84 to 92 % of the words start within 0.1 s then, before it 38 to 47 %.
- Captions listen to every track a player plays, or to the one `captionAudio` names, and to
  voice-overs. `CaptionTranscription.sources(in:)` decides: not to a track whose volume is 0
  or, from the second on, one that is silent. A voice-over's captions come first, then what
  is said around them.
- Several tracks become one conversation only in `SpeechTurns`. The microphone goes first;
  what somebody else says at the same time comes up to 0.6 s later, or is left out. What the
  microphone heard of a loudspeaker is dropped in favor of the Mac's own sound. It compares
  what is said, never how long captions stay up: an answer begins before the question's
  caption is gone.
- Remove Pauses listens to every track, whatever is picked for captions and however loud it
  is: a moment in which anybody speaks is no pause.
- While captions are being made their list can't be edited, and nothing is in the project
  until they are done: Cancel leaves everything as it was.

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
  heard about 0.2 s later without a gap.
- **No processing tap in the preview.** With one on the mix of all sounds the
  player's clock ran up to seconds ahead after a seek and then stood still until
  the sound was there (macOS 27, seen with AirPods, never with a Mac's own
  speakers). So the peak limiter is only in exports: a mix that is too loud
  crackles in the preview and not in the file.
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
  waits that long looks stuck. One frame may take 30 s (`CameraSegmenting.patience`), which
  has to stay below `MediaExportPump.stallLimit`.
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
  and its best preset halves the frame rate of 60 fps above 1080p.
- `MediaExportPump` reads every track on its own queue; never read two outputs of one
  reader on one queue. 30 s without a sample end the first try and 60 s the second
  (`stallLimits`), see [Reading an edited film](#reading-an-edited-film). So anything slow
  must be ready before the pump starts.
- Feed a writer's input with `AVAssetWriterInput.fillWhenReady`, never with
  `requestMediaDataWhenReady` alone. macOS 27.2 misses about one request in a thousand,
  more on a busy Mac: the input is ready, but its block is never called.
- High is `VideoExportEncodingPlan` with quality `.high`: look-ahead 16, B-frames, a
  key frame every 2 s, minimum QP 18. Which properties apply is asked of the encoder
  when the export starts (`outputSettings(accepts:)`): an input raises an exception for
  one it doesn't know, and the software encoder (above 4096 px, virtual machines)
  knows fewer.
- Everything an export needs from the editor is read when the button is clicked
  (`VideoEditorExporter.Order`). One that has to wait first, for a sound that is being
  cleaned up or listened to or for a box that is still being followed, is a job of its
  own (`VideoExportJob(after:)`, `VideoAfterCovers` for GIFs and pictures): it shows what
  it waits for, can be cancelled, and starts its progress over once it writes. What was
  edited meanwhile isn't in it, only what it waited for.
- **Transparent files.** Only what is a picture is in them: the recording, clips,
  pictures and their shadows, texts, the webcam, a card with a color of its own. The
  background isn't, nor the black beside an unframed picture. The fade goes to nothing,
  by opacity. Laid over the edit's background, such a file gives the opaque export
  again; `VideoTransparentFileTests` does that.
- A movie's pixel values are not sRGB. Pictures of a frame and GIF frames are converted
  from the color space a player would read from the frame's tags
  (`VideoColor.playerSpace(of:)`, where a movie without tags counts as Rec. 709, then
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

## Reading an edited film

AVFoundation has three faults with edited films. All were reproduced in small tools
without any of macshot's code (macOS 27.2), and nothing may rely on their absence.

- **A single frame can take forever.** A reader whose `timeRange` begins inside a
  stretched piece (a freeze, a still insert, some speeds) never delivers its first frame
  at certain moments, always the same ones: 21 of 60 in a freeze of 5 s. So one frame is
  read from a film that holds nothing but that frame (`VideoFrameGrab.moment(of:)`).
- **A whole film can stop halfway, forever**, about one in 700. Every loop over a reader
  goes through `MediaExportPump` or `WatchedReads`, which throw `.stalled` when nothing
  comes for a while. An export then starts over once, says so (`onRestart`), and has
  more patience in the second try.
- **A film with two video tracks can get a frame that is one too late**, about one in
  100,000. Nothing in the app can tell. The places of a cover that follows are wide enough
  in time for it (`VideoCensorPath.margin`), and a test that compares whole films makes one
  with only a few wrong frames a second time (`VideoStudioTogetherTests.lookTwice`).

**Never cancel a reader while it is being read from.** Apple's header forbids it, and the
app crashes. A read that hangs is left behind with its reader until the app quits; a dozen
of them did no harm to others. `AVAssetWriter.cancelWriting()` waits for the append that is
running and then deletes the file at its *path*, so nobody may start over into that path
before it is back: then the export ends with `.timedOut` instead.

A sample cursor counts on the clock of the file's samples, not on the track's. They differ
in a movie that was trimmed without being written again (Photos, QuickTime Player) and in
files with B-frames, macshot's own exports among them. Ask
`VideoCompositionBuilder.frameRange(at:in:fallbackDuration:)`, which knows both.

Where a frame of the recording starts at exactly the time of a frame of the file, in a part
at another speed, AVFoundation's rounding decides which of the two shows. Tests accept both
there and nowhere else.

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
- What finishes on its own must not take away the field somebody types in: completions
  call `inspector.rebuildWhenFree()` instead of `rebuild()`, and `selectImported(_:)`
  instead of `select(_:)`.
- Everything that changes a value bit by bit is one step to undo. Sliders, colors
  (`ColorPickerView.onDrag`) and typing are gestures; keys pressed in a row go through
  `document.extendRun(of:pause:)`, the only place that knows about runs. Any other edit
  ends the run. Undo keeps 200 steps.
- What nobody is doing right now, such as a file that is there at last, a box that has been
  followed or captions that are ready, is edited inside `document.meanwhile { … }`. It can
  come while the user drags something, and is an undo step of its own then.
- An insert's block has a size of its own (`VideoInsertBlocks`), so its rows depend on
  the timeline's zoom: `layoutInserts()` runs whenever the scale changes. Never use an
  insert item's `start` and `end` for its place on screen; use `itemRect`.
- `PopoverHelper.show(appearance:)` fixes a popover's look; without it, a change of the
  toolbar's appearance repaints it.
- The timeline finds items through `itemIndices(near:)` and `itemIndices(from:to:)`. Never
  walk all of `items` for a mouse move or a redraw: an hour-long take has hundreds. For the
  same reason, what a panel shows for every frame that plays goes through
  `whenProjectChanges(_:)`, and takes the finished video's layout from
  `playback.finishedPieces`, never from `VideoRenderPlanner.pieces`.
- J, K, L, looping and the end of playback go through `VideoShuttle`, in composition time
  (`editRange`), so inserts at both ends play. Fast rates are the player's alone;
  `previewRate` stays the user's.
- **What macshot placed is marked, and anything the user changes becomes theirs.**
  `isAutomatic` of a zoom and `automatic` of a speed segment say who placed it. A new run
  replaces only its own kind; dragging, duplicating or choosing a value takes the mark off.
- **What isn't known never passes for stillness.** Speed Up ends with an error when a sound
  track or the picture can't be read. Sound counts as heard in two ways: speech in a
  microphone, which stands out of the noise, and anything audible in the Mac's own sound. A
  single stereo track can be either, so both are asked.
- What must not play faster is listed in `VideoDullParts.placed(in:for:)`. A new kind of
  item belongs there, or in `editRanges(in:)` when pause cuts must leave it whole as well.
  Censors are left out on purpose: they stay on what they cover at any speed.
- A new project takes `markers.json` before its first save, so the import isn't an undo step
  and happens once: markers deleted later stay deleted.
- A clock problem in the preview shows only with sound: a player that is muted, or whose
  volume is 0, keeps time by itself. Check with the volume at 1 %.

## What is stored

In a take's folder, beside the movie: `<take>.project.json`, `cursor.mstl`,
`markers.json`, `camera.*`. For other files the project is in
`Application Support/…/VideoProjects/`. The project's folder also holds `sound-*`
(imported), `voiceover-*.caf`, `voiceover-*.json` (only while one is recorded, or after a
crash) and `clean-<hash>.m4a`. Saved looks' pictures are in
`Application Support/…/VideoLooks/`.

Files that Studio copies in are called `overlay-`, `insert-`, `sound-`, `background-` or
`look-` and eight hex digits. `VideoProjectFolder.removeUnusedCopies` deletes exactly
those, and only when the editor has saved and closed, no edit in the folder names them,
every edit there can be read, and no export, import or other editor of the take is
running. A new kind of file that must stay needs another name, and whatever names such
files has to be a `*.project*.json` in the same folder.

An edit that can't be used, damaged or for a video of another length, is renamed to
`<movie>.project.old.json`, `.old 2.json` and so on before the first save.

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
- Panels: `captionLanguage` (missing = the Mac's first language), `captionAudio` (all,
  microphone, system; missing = all), `videoSpeedUpFactor`
  (Speed Up Idle Time and Typing, missing = 4).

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
