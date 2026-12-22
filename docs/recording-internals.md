# How recording works inside

What a take leaves out, its format, and the speaker notes: the rules behind them, for whoever
changes this code. The pipeline itself, its durable folders and its controls are described in the
project notes at the root of the repository. How to use all of it is in the
[user guide](USER_GUIDE.md#recording-the-screen).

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

## Speaker notes

- **They take the keyboard only after a click into their text.** `SpeakerNotesPanel.canBecomeKey`
  is false until then. Esc, ⌘W, Play and Close give it back by leaving the screen and coming back
  in the same turn. The app being shown stays active all the time.
- **Nothing about them gets into a take or a screenshot.** The window is `.never` for a take and
  hidden while macshot takes a screenshot. It opens no other window (menu, completion, Look Up,
  tooltip, drag image): macOS would draw that in a window of its own, which a take shows.
- The text is in no exported settings and no diagnostics report (`speakerNotesText`).
