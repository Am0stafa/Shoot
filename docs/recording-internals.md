# How recording works inside

What a take leaves out, its format and sound, a disk that fills up, the speaker notes, and the library
of finished takes: the rules behind them, for whoever changes this code. The pipeline itself, its durable
folders and its controls are described in the project notes at the root of the repository. How to use all
of it is in the [user guide](USER_GUIDE.md#recording-the-screen).

## What a take leaves out

`Capture/RecordingExclusions.swift` keeps the ScreenCaptureKit filter of one take in line with
the user's choices (`CleanRecordingOptions`), from its start to its end.
`RecordingContentFilterPlan` is the pure part: which apps and windows the filter has to name.

- **One plan decides.** The first filter of a take, the one after a camera failure and each one
  after an app or a window came are all made from `RecordingContentFilterPlan(content:rules:)`.
  Never build an `SCContentFilter` for a take anywhere else, and never patch the one in place:
  what an earlier filter left out would come back.
- **How ScreenCaptureKit reads `excludingApplications:exceptingWindows:`.** A window is recorded
  when its app is excluded *and* it is named as an exception, or when neither is the case. So
  naming a window *hides* it if its app isn't excluded, and *shows* it if its app is. The
  wallpaper and the Dock are in every display filter.
- **Every window of macshot's says once what it is to a take.** `NSWindow.takeRole` is set where
  the window is made: `.never` for controls and whatever only the presenter should see,
  `.previewOrPin` for previews and pins, nothing for all others, which are recorded. Popovers and
  child windows inherit it. The overlays that are part of the picture (clicks, keystrokes, webcam)
  are the exception: `beginRecording` decides for each take whether the editor redraws them.
- **A filter can only name windows that exist.** One with a role that can open *during* a take
  goes through `AppDelegate.showOutsideTake`: it stays invisible until the filter names it, and
  opens after the take if that fails.
- **What the user hid never gets in silently.** When ScreenCaptureKit doesn't answer, macshot asks
  again, then for what is on screen only; no answer at all fails the take. macOS lists an app only
  once it has a window, so a never-recorded app that no filter names is watched by
  `RecordingFrameGate`: no frame and no system audio gets into the movie while one of its windows
  is in the recorded area. After 3 s the take pauses with a message, or ends if nothing was
  recorded yet. A sound that can't be kept out is said in the bar and after the take.
- The gate looks at the window list for every frame, which takes about 1 ms, and only while such a
  process runs. Don't watch processes that a filter names.
- App names appear in the recording bar only: never in the menu bar, which a recording can show,
  and never in the log.
- **What is typed into a hidden window is hidden too.** `KeystrokeOverlay.isPrivate` asks for each
  key about the speaker notes and the never-recorded app in front. Such a key reaches neither the
  pill nor the record, not even as timing. Both compare with the time of the event: the tap hears
  of a key after the window it went to, and that can be gone by then. An app that takes the
  keyboard without coming to the front isn't recognised.
- **A press on something the take leaves out is no click.** `CursorTelemetryRecorder` asks 15
  times a second where macshot's own left-out windows are and drops presses in them, with their
  release. The pointer's way there stays, and so does a drag that starts elsewhere and ends there.

## Codec and size

- **An HEVC take is a take like any other.** `MP4WriterSession` asks the encoder before it makes
  the input (`AVAssetWriterInput` raises an exception that nothing can catch for a setting its
  encoder doesn't know), also needs a hardware encoder, and falls back to H.264. HEVC is encoded
  at a constant quality (0.75) with a key frame every 4 s. A data rate limit would make the
  encoder ignore the quality, and from 0.78 on moving pictures take as much room as with H.264.
  Studio renders such a take for every MP4 export and shows no size estimate, as for any codec
  but H.264.
- **A 1x take only changes the pixels.** `RecordingVideoFormat.pixelsPerPoint` replaces the
  display's backing scale wherever a take needs one: the captured area is snapped to whole pixels
  of the *movie*, and `RecordingOutput.pixelsPerPoint` sizes the GIF. Pointer data and camera
  placement are relative to the recorded area and don't change.

## Sound

- **A gap in a sound is written as silence.** AVFoundation writes a track's samples end to end,
  whatever their times say (macOS 27.2); only the time before a track's first sample is kept. A
  source that leaves out a quiet stretch would have everything after it play too early for the rest of
  the take. `MP4WriterSession.silenceTarget` therefore fills every gap of 20 ms or more
  (`AudioBoundaryPolicy.continuityTolerance`) before the next buffer, for both tracks, in buffers of at
  most 4,800 frames and a bounded number per turn. `RecordingAudioGapTests` reads the finished files.
- A quiet system track follows the picture one second behind once it lags by more than two, but only
  when no system sound has arrived for several turns: a heartbeat can run before sound that was
  captured earlier. A source that never had a sound gets no track. The microphone gets no silence
  while nothing waits behind it.
- **A slow clock is caught up with.** Gaps of a fraction of a frame are closed by AVFoundation too: at
  50 parts per million the sound of an hour ended 180 ms early. A stream more than 5 ms behind
  (`slowClockTolerance`) writes one frame of each buffer twice. A fast clock loses whole frames of
  overlap (`AudioBoundaryPolicy.decision`).
- If silence can't be made in a source's format, its sound is written without: sound that comes back
  too early is better than no take.
- **Mixing two tracks keeps their levels.** `AudioTrackMixer` (merged takes) reads through
  `AudioMixdown`, which adds the sounds up at the volumes that were set and limits only what would
  clip, so nothing is turned down to make room. Don't mix with an `AVAudioMix` instead: AVFoundation's
  own mixer can hang once one of the tracks changes speed.
- **A finished take doesn't take the clipboard back.** Mixing takes a while. If something else was
  copied since the recording was stopped (`ClipboardMoment`), the recording isn't copied, and a toast
  offers to.

## Space on the disk

`RecordingDiskGuard` looks every two seconds and ends the take while 256 MB are left: that is room to
finish the movie. What was recorded is kept and delivered, with a message that says why it ended.
Every look asks a new URL (`FreeDiskSpace`). A URL keeps the first answer it gets, on a queue for good,
so with the same one only the space at the start of a take would ever count.

## Speaker notes

- **They take the keyboard only after a click into their text.** `SpeakerNotesPanel.canBecomeKey`
  is false until then. Esc, ⌘W, Play and Close give it back by leaving the screen and coming back
  in the same turn. The app being shown stays active all the time.
- **Nothing about them gets into a take or a screenshot.** The window is `.never` for a take and
  hidden while macshot takes a screenshot. It opens no other window (menu, completion, Look Up,
  tooltip, drag image): macOS would draw that in a window of its own, which a take shows.
- The text is in no exported settings and no diagnostics report (`speakerNotesText`).

## The library

`Services/Recordings/` reads and cleans up the folder every take is kept in, and
`UI/Windows/Recordings/` shows it (menu bar › Recordings...).

- **The list is what the folders say.** `RecordingLibraryScan` reads manifests and file names and
  opens no movie; a folder that can't be read is listed as such. `TakeFactsLoader` reads length, size
  and picture of what is on screen, two at a time.
- **A movie that took macshot down isn't opened again on its own.** Every movie macshot opens without
  being asked to is noted on disk first (`TakeReadingJournal.noting`), and only when
  `Manifest.mayOpenMovie` allows it. Whoever lists takes calls `TakeReadingJournal.settle` first. The
  user may open any take; a doubtful one is asked about.
- **Change a manifest only through `RecordingSessionStore`** (`update`, `setStatus`, `setName`,
  `setPlayable`). They read it, set their own fields and write it back under one lock. Never write a
  whole one.
- **`TakeRemoval.moveToTrash` is the only way out of the library** (Discard, during a take, has its
  own: `RecordingTrash`). It refuses while a take is recorded, open in Studio, read by an export (the
  lock on `Editor Sources/<id>/.readers`) or held by a `ScratchHold`. Code that reads a take's files
  outside Studio holds one for as long as it does.
- **The clean-up decides in `RecordingCleanup.due` and nowhere else.** It is off by default, leaves
  named, edited, unfinished and used takes alone, looks at each one again right before it moves it,
  and only ever uses the Trash. It writes `cleanedUpAt` into the manifest before the move and never
  takes such a take again: whoever puts a recording back from the Trash wants to keep it. Its settings
  are never exported or imported.
- **Two copies of macshot can work in this folder at once.** "Restart macshot" starts the next one
  before the last one is gone, and that one may still end a take, read movies or finish an export for
  minutes. Ask `RecordingSessionStore.isBeingRecorded`, never the manifest's status alone: a take of
  this process is an `OpenRecording`, one of another copy names its `process`, and after a full disk or
  a crash the status can say "recording" for good. The journal is a list per process
  (`recordings-being-read-<pid>.plist`), so no copy writes another's. What has to wait for the other
  copy (kept pins, the notice about recordings that were cut off) waits without a limit
  (`RunningCopies.waitForExit`).
- **Only a movie that was opened and failed counts as unreadable.** A picture that couldn't be made
  for any other reason, such as a full disk, is just missing (`TakeFactsLoader.NotOpened`) and made
  when the window comes forward again.

## Joining takes

`Capture/TakeJoin/` makes one take out of several that Studio can still edit.

- **One clock.** `TakeJoinClock` adds up the exact lengths of the pictures. Everything else (sound,
  webcam, pointer, markers) moves by the start of its take. What a take doesn't have leaves a gap,
  never a shift.
- **Each part keeps its own pointer.** The header of `cursor.mstl` lists the `parts`, because takes can
  disagree about a hidden pointer, separate overlays and the scale. Ask `CursorRecording.stretches`,
  `CursorTrack.track(at:)` and `VideoCursorLayer.layer(at:)`, never the header's own flags, or the
  pointer is drawn twice or not at all. `KeystrokeTimeline.labels(of:shortcutsOnly:)` alone knows whose
  keys may be drawn. No zoom goes over a join.
- **Frames are copied when all takes have the same size and format,** and drawn into the first one's
  picture otherwise. Sound is always encoded again. A copied (compressed) sample keeps the time it had
  in its own file: place it by its output time.
- **An encoder can't write a gap in a video track.** A break in a joined webcam file is made by
  composing finished files and copying them.
- A joined take is built in a scratch folder and moved into the library as a whole. What can be refused
  (an unreadable take, too little space, too many takes) is refused before the movie is written.
