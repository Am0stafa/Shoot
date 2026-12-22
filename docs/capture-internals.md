# Screenshot internals

For whoever changes how screenshots are taken, redacted, edited or kept.
[CLAUDE.md](../CLAUDE.md) has the rules for the whole app; this file has the
longer reasons. Each rule is here because breaking it caused, or would cause, a
bug that is hard to see.

- [Window captures](#window-captures)
- [Captures without an overlay](#captures-without-an-overlay)
- [The magnifier](#the-magnifier)
- [Pooled overlays and displays](#pooled-overlays-and-displays)
- [Redaction](#redaction)
- [Automatic redaction](#automatic-redaction)
- [Editors and history](#editors-and-history)
- [Text recognition: Join lines](#text-recognition-join-lines)
- [Temporary files](#temporary-files)

## Window captures

A click on a window captures that window by itself
(`ScreenCaptureManager.captureWindow`), with its macOS shadow unless
`windowCaptureIncludesShadow` is off.

- **A window snap is its own capture, everywhere.** While `exportsSnappedWindow`,
  every output renders from `snappedWindowImage` (`renderSnappedWindow`), never from
  the frozen screen, and annotations are placed relative to
  `capturedRegionRect.origin`, not to the selection's. The overlay shows the same
  pixels: `adoptSnappedWindow` puts them into `screenshotImage`, so censors, loupes,
  OCR and the Color Sampler read what is exported.
- The outputs can hold more than the overlay shows: a window that hangs off the
  display is exported whole. Whatever searches a capture for things to hide reads
  `redactionSource`, which covers all of it.
- `renderSnappedWindow` and `drawShadowedWindowBeautifyPreview` draw the annotations
  themselves. A change to their order, or to what must be finished before an output,
  belongs there too.
- Whatever makes the selection something else sets `selectionIsWindowSnap = false`; its
  `didSet` puts the frozen screen back.
- **Never wait for ScreenCaptureKit without a deadline.** `captureWindow` may never
  return. The overlay waits `windowCaptureDeadline` (2 s), then goes on with the frozen
  screen. Meanwhile Escape cancels, and a double-click or keys are held and replayed
  (`waitsForSnappedWindow`).
- **A window's shadow belongs to its picture.** `WindowShadowGeometry.shape(of:)`
  recognizes such an image by its pixels, so an editor, a pin or a reopened capture needs
  no flag. Pins and Beautify add no second shadow, frame or title bar to it.
- **Beautify renders into a bitmap** at the capture's own pixels and in its color space,
  never into a drawing-handler `NSImage`. Core Graphics shadows are in pixels there, so
  scale them. Padding is whole points; a fraction would resample the capture.

## Captures without an overlay

Capture Active Window and Capture Full Screen Instantly (`InstantCapture`).

- They render on a pooled overlay that is never shown and not in `overlayControllers`,
  finish through Quick Capture's output, and never become Last Area (`finishesUnseen`).
  They must not activate macshot or take the keyboard.
- Their deadline is 5 s: with nothing on screen to cancel, a capture that never answers
  would refuse every later one until macshot is relaunched.
- The active window is one of the frontmost app. `FrontmostWindowSelection` never falls
  back to another app's window, except below macshot itself when a link made macshot the
  active app (`openedByLink`).

## The magnifier

- It belongs to the capture, not to an overlay. An overlay joins in `showOverlay()` and
  leaves in `reset()`. The one event monitor exists only in between, so a pooled overlay
  takes no keys.
- The overlay's own keys come first: a tool that uses C once something is selected, arrows
  for selected annotations (and in Always mode for any selection), Escape during a drag or
  a running redaction. Modifiers count only as a `ModifierTap`: pressed alone, for at most
  0.4 s, with nothing in between.
- Read pixels under the pointer through `CapturePixelGrid`. AppKit's y names the pixel below
  it, so the top row is at `maxY`; hand-written flips were off by one.
- "Copied #…" is on top of the overlay, so it doesn't take turns with the other toasts.
  `updateToastVisibility()` dismisses it when a capture or a take starts; scroll capture and
  Add Capture, which start without it, dismiss it themselves.

## Pooled overlays and displays

Overlays are made once per display and reused (`OverlayPool`).

- One is used only while its window is exactly where its display is. `OverlayPool` compares
  frames, never `NSScreen` objects: AppKit keeps some through a change and replaces others
  though nothing changed. A change during a capture, a take or its countdown sets
  `capturePathIsOutdated`; whatever ends one calls `refreshOutdatedCapturePath()`.
- They reread the remembered settings: `reset()` and `prepareForSession()` call
  `reloadSavedSettings()`. A new remembered drawing setting must be read there and be listed
  in `PooledOverlayDrawingSettingsTests.otherSettings`, or it stays as it was at launch and is
  handed to the next editor, which stores it over the user's newer choice.
- **Nothing read from one image reaches the next.** A new `screenshotImage` calls
  `forgetPreviousImage()`: running searches, translations and the marker's text end there. Any
  new async work on the capture belongs there too.

## Redaction

- **A redaction gives nothing back.** Two captures that differ only in what Solid, Erase or
  Scramble covers give the same output, bit for bit (`CensorSecrecyTests`,
  `RedactedLoupeTests`, `RedactedWindowSnapTests`, `ProjectRedactionsTests`). A new style either
  keeps that promise or says in its tooltip (`CensorMode.explanation`) that something can be read
  from it. Covers are made only from pixels outside every pixel the censor touches
  (`CensorFill`), drawn on whole pixels without smoothing, and replace what is under them.
- **One drawing order.** Whatever renders annotations calls `sealCensors()` first, then draws
  `annotations.underDim`, the spotlight dim and `annotations.overDim`. A single annotation is
  drawn through `annotations.asDrawn(_:)`. Loupes magnify the original image, and these are what
  puts the redactions into their lenses.
- **`Annotation.isRedaction` decides what history and projects may keep.** A new tool that can
  hide something belongs there: censors, the old blur tool, opaque filled shapes. History stores
  such a capture flattened (`RedactedCapturePolicy`), a project asks (`ProjectRedactions`).
- **Outputs wait for redactions.** Everything that lets the image leave the overlay or the editor
  starts with `waitsForRedactions`. A held output runs only if every search has covered
  something. Nothing found, a failed search or a changed selection drops it with a notice, because
  the user expected a redacted image. Failed is never treated as clean.
- Text that is covered is never sent to the translation service.

## Automatic redaction

- Detection rules live only in `SensitiveTextDetector` (pure, for screenshots and video frames).
  The raw values of `Kind` are stored in settings: never rename one. Rules accept Vision's mistakes
  (lost letters, spaces after dots, split tokens) and err towards covering. URLs, host names and
  domains stay off by default.
- What only several lines show (cards read in pieces, wrapped tokens, private keys) is in
  `PIIRedactionPlanner` and `SecretContinuation`.
- Never write a realistic token into a test: put it together at run time (`DetectorTestSupport`),
  or push protection blocks the push.
- Read large captures in pieces. Vision shrinks an image before it reads it: 11-point text is lost
  in a 3456-pixel-wide capture. `AutoRedactor.Region.pieces` cuts the original pixels.

## Editors and history

- **One editor per file.** `DetachedEditorWindowController.open` and
  `VideoEditorWindowController.open` return the window that already shows the history entry or the
  video file. Every way to open an editor goes through them; a second window would save over the
  first one's edits. An editor opened with Open in Editor gets its history id when the picture is
  first copied or saved.
- **History rows carry ids.** Recent Captures and the history panel's menu store the entry's id and
  look it up when used. An index is wrong as soon as a capture finishes saving while the menu is
  open.
- **The open menu bar menu owns the shortcuts.** Carbon hotkeys never fire while a menu is open, so
  `StatusMenuHotkeys` suspends them and the menu's own key equivalents run instead. An action whose
  item the user removed gets a hidden one; the shortcuts of a running take are left out. Only the
  menu that suspended the hotkeys resumes them.
- **Editor windows activate macshot before they become key** (`NSWindow.bringEditorForward()`): in an
  app that was never active the first window doesn't become key reliably, and trackpad pinches go
  only to the key window.
- **Crop is a mode.** Entering it notes the tool in use; applying or cancelling goes back to it. In
  the overlay and the editor Escape ends a running redaction first, then the crop, then closes.
  Crop stays the first of `EditorTopBarView.toolButtons`.
- **A quarter turn goes through `OverlayView.rotateImage`.** Pixels move one to one. Each annotation
  turns in `Annotation.turn(_:on:)`: a new property with a position or a size must be turned there,
  and the tests compare every tool with the turned flattened picture. Number badges keep their points
  and turn only their digits (`numberRotation`), because their handles drag the points directly. Use
  `boxOnCanvas`, not `boundingRect`, for the area an annotation covers.
- The double-click action runs only through `performDoubleClickAction()`, in the overlay and while
  `isDoubleClickToCopyEnabled`.
- The screenshot mark (`ScreenCaptureMetadata`) goes only on images the user saves or drags out, on
  the staged file before it is published. Not on history files, uploads, recordings or projects.

## Text recognition: Join lines

- `OCRLineJoiner` only replaces line breaks. It changes nothing else, not even the order, and keeps a
  break that could be either: a list on one line is worse than a paragraph on several. That a line is
  full proves nothing, because the widest line of a menu is always full; joining also needs signs of
  running text. Its tests have pages with boxes as inexact as the ones Vision returns, and each rule
  has a page that needs it.
- The window, the copied text and Settings share `RecognizedText` and `ocrJoinLines`. Never build the
  text for the clipboard another way.

## Temporary files

- Files for other apps are written with `TmpScratchDirectory.makeURL` and stay for a day. One that is
  needed longer has a `ScratchHold`; a file behind the clipboard is handed to `ClipboardFile.keep`.
- `LaunchCleanup` sweeps at launch and every hour, and skips its turn while `MediaExportCoordinator`
  has active jobs. Long work on temporary files is registered there or holds its folder.
- There is no network cache on disk, and `NSSupportsSuddenTermination` is false: macOS must ask
  macshot to quit, so a recording can be saved.
