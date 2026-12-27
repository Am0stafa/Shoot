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
- [Moved areas](#moved-areas)
- [Pins and previews](#pins-and-previews)
- [The toolbars](#the-toolbars)
- [Editors and history](#editors-and-history)
- [Scroll capture](#scroll-capture)
- [Text recognition: Join lines](#text-recognition-join-lines)
- [Temporary files](#temporary-files)

## Window captures

A click on a window captures that window by itself
(`ScreenCaptureManager.captureWindow`), with its macOS shadow unless
`windowCaptureIncludesShadow` is off. `SnappedWindowCompositor` makes the picture from
that capture and the frozen screen.

- **A window snap has a picture of its own, everywhere.** While `exportsSnappedWindow`,
  every output renders from `snappedWindowImage` (`renderSnappedWindow`), never from
  `screenshotImage`, and annotations are placed relative to
  `capturedRegionRect.origin`, not to the selection's. The overlay shows the same
  pixels: where the picture isn't what the frozen screen shows, `adoptSnappedWindow`
  puts it into `screenshotImage`, so censors, loupes, OCR and the Color Sampler read
  what is exported.
- **What was seen is what comes out.** A window's own capture is taken after the click,
  when popovers have closed and videos have moved on. If nothing covered the window at
  the freeze and it lies wholly on the display, its content comes from the frozen
  screen, pixel for pixel (`FrozenContent`); its own capture adds only the clear
  corners, their smooth edge and the shadow. In every other case its own capture is
  used as a whole, with the sheets, popovers and menus of the freeze on it. Don't mix
  the two any further: they show different moments.
- The window list is read when a capture starts, before an overlay takes the keyboard
  and popovers close, and again when a display's picture arrives: a notification that
  came in between is on it (`FrozenWindow.windowsOnScreen(since:)`). The list belongs to
  the capture; `reset()` drops it.
- **A window in front covers another one only where the pixels say so**
  (`FrozenWindow.covers`). Apps keep clear windows on top of everything, some as large
  as the display. What can't be compared, such as a window that lies entirely under a
  sheet, counts as a cover.
- **Other apps' windows never get into the picture.** Sheets, popovers and menus are cut
  out of the frozen screen with 80 points around them for their shadow, but without the
  windows that cover the captured one and the room their shadows take
  (`FrozenWindow.attachedAreas`).
- **A capture is checked before it is used.** With its shadow, the window must have its
  size in it (`isolateWindow`). Without, it must not be mostly empty (`isFilled`):
  ScreenCaptureKit never scales a window up, so one with the pixels of a 1x display
  fills a quarter of a 2x picture. If no way gives a usable capture, the frozen screen's
  crop is used. The toolbar of a full-screen app is a window of its own; the clear strip
  it leaves in the capture is filled from the frozen screen.
- **A redaction is opaque in the picture of a see-through window.** Inside the window
  (`WindowOutline`) a cover replaces the alpha of what it covers. Drawn source-atop, as
  everything around the window still is, it kept the window's alpha, and the text under
  it could be read on any other background.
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
- Capture Active Window goes the same way as a click. With a sheet, popover or menu open
  it takes the display first, while they are up. Without one, the window's own capture is
  the whole picture: a display takes about four times as long. Nobody sees anything before
  it is saved, so a window that can't be captured ends in "Could not capture the window."
  and not in a crop of the screen.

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
- **Every plain class that goes with an overlay has a `deinit {}`.** The project makes classes
  main-actor-isolated, and the deinitializer the compiler then writes asks the Swift runtime for the main
  actor, which can crash on macOS 15 when a capture ends (swiftlang/swift#88036). An empty one of our own
  doesn't ask. `OverlayTeardownTests` finds classes without it.

## Redaction

- **A redaction gives nothing back.** Two captures that differ only in what Solid, Erase or
  Scramble covers give the same output, bit for bit (`CensorSecrecyTests`,
  `CensorNeighborTests`, `RedactedLoupeTests`, `RedactedWindowSnapTests`,
  `ProjectRedactionsTests`), and so do two screens that differ only outside the selection, with
  any style (`CensorSelectionEdgeTests`). A new style either keeps that promise or says in its
  tooltip (`CensorMode.explanation`) that something can be read from it. Covers are made only
  from selected pixels that no redaction touches (`CensorFill`, `Annotation.coverSurroundings`),
  drawn on whole pixels without smoothing, and replace what is under them.
- **One drawing order.** Whatever renders annotations calls `sealCensors()` first, then draws
  `annotations.underDim`, the spotlight dim and `annotations.overDim`. A single annotation is
  drawn through `annotations.asDrawn(_:)`. Loupes magnify the original image, and these are what
  puts the redactions into their lenses. `sealCensors` needs all annotations of the canvas, because
  a cover depends on the redactions beside it and on where the selection ends.
- **What changes the canvas image calls `remakeCovers()`**: a crop, a flip, an inversion, another size, a
  snapped window's picture that comes or goes. A cover made from the earlier picture can show what is
  hidden in the new one. A quarter turn turns the covers instead.
- **A picture is resampled with its covers on** (`OverlayView.resizePicture`). Resampling mixes a pixel with
  those around it, so what is hidden would come out into the open beside its cover.
- **Transparent leaves a hole, and only an output empties it.** A canvas can't show nothing, so
  `TransparentCover` draws gray and white squares there. Whatever renders an output does it in
  `TransparentCover.clearing`; one that forgets to has squares in the file, never the original.
  The hole is made after every other censor (`underDim`) and once more after the spotlight's dim.
  Resizing uses Erase in its place, or pixels beside it would be mixed with nothing.
- Every other style is opaque, also over a part of the picture that is see-through: letters may be
  all that isn't.
- **`Annotation.isRedaction` decides what history and projects may keep.** A new tool that can
  hide something belongs there: censors, the old blur tool, opaque filled shapes, and the hole of an
  area that was moved out from under one. History stores such a capture flattened
  (`RedactedCapturePolicy`), a project asks (`ProjectRedactions`). It also decides what a filled shape is
  painted with (`fillColor`): whatever counts as a redaction is opaque, also at 91 % opacity.
- **Outputs wait for redactions.** Everything that lets the image leave the overlay or the editor
  starts with `waitsForRedactions`. A held output runs only if every search has covered
  something. Nothing found, a search that failed or could read a part only roughly, or a changed
  selection drops it with a notice, because the user expected a redacted image. Failed is never treated
  as clean.
- **Round corners cover every pixel their shape touches.** `CGContext.clip(to:roundingCornersOf:by:)`
  puts the smooth edge past those pixels: one covered in part keeps part of the original. Draw every
  cover through `Annotation.drawCover`. Text that macshot finds itself always gets square corners.
- Text that is covered is never sent to the translation service.
- **Nothing hidden comes out as text.** A PDF holds what macOS can read in the finished picture, and
  that is a lot under Pixelate, Blur or a fill of 50 to 90 % opacity. `Annotation.faintCover` says
  where, and words there are left out (`PDFImage.words(of:outside:)`). A cover that is part of a picture
  already goes along as a note (`isFaintlyCovered`): with a history entry, a project, a combined picture,
  a frame of a video (`VideoProject.hasFaintCovers`), and from an overlay whose picture leaves without its
  annotations (`pictureIsFaintlyCovered`). Whatever passes on a finished picture passes on the note, or
  says true when it doesn't know: a pin and a preview without a history entry give a PDF that is only
  the picture. A picture from a file or the clipboard is taken as it is.
- **The text of a PDF is read in pieces** (`PDFText.swift`), like for automatic redaction. The pieces overlap
  so far that every word, and every character of a word longer than 200 points, is whole in one of them.
  Of what was read twice, the reading farther from its piece's edge counts, and lines are put together
  across the seams. What only the fast model could read stays out, and then a notice says that some of
  the text can't be selected.
- **What can't be seen is white in a PDF** (`whiteWhereNothingIsSeen`). The file keeps colors and alpha
  apart, and some readers mix the colors of neighboring pixels without asking for their alpha: black
  became a line around a hole.

## Automatic redaction

- Detection rules live only in `SensitiveTextDetector` (pure, for screenshots and video frames).
  The raw values of `Kind` are stored in settings: never rename one. Rules accept Vision's mistakes
  (lost letters, spaces after dots, split tokens) and err towards covering. URLs, host names and
  domains stay off by default.
- A password has no shape of its own. Only the words around it give it away: before it in a line
  (`PlainSecret`), or beside, above or at the head of its column (`SecretLabels`). The same words stand
  in front of types, states, test results and prose, so a rule there is worth as much as its test on
  ordinary text; both kinds are in `PlainSecretTests`. The names are English.
- `SecretLabels` needs the whole page, each line with its place. Given one line at a time it finds nothing,
  and nothing says so.
- `LookalikeLetters` puts back the Latin letters that Vision took for Cyrillic or Greek ones. Every UTF-16
  unit keeps its place, so a range in one text is a range in the other.
- What only several lines show (cards read in pieces, wrapped tokens, private keys) is in
  `PIIRedactionPlanner` and `SecretContinuation`.
- Never write a realistic token into a test: put it together at run time (`DetectorTestSupport`),
  or push protection blocks the push.
- Read large captures in pieces. Vision shrinks an image before it reads it: 11-point text is lost
  in a 3456-pixel-wide capture. `AutoRedactor.Region.pieces` cuts the original pixels.
- Only the accurate text model counts. The fast one misses small text and garbles tokens, so with one
  piece read by it the search is `incomplete`: the covers stay, and the user is asked to check. Every
  piece without text gets a second opinion, because that is also what a broken service answers.

## Moved areas

Move Area (`Services/MovedAreas.swift`, `OverlayView+MoveArea.swift`) cuts pixels out of the
screenshot and draws them somewhere else. It is ported from pull request `#535`; the rules about
redactions are this fork's.

- **A frame is not an annotation yet.** It is there only while it is selected
  (`dropFrames(except:)`) and nothing is cut until it moves (`liftAreas`). Undoing the first move
  takes it away.
- **Moved pixels belong to the picture.** They lie under every other annotation, only Select and
  Move Area pick them, and whatever reads the picture (covers, loupes, OCR, translation, the
  marker, automatic redaction) reads it with them moved: `pictureToRead`,
  `AnnotationCompositor.part(_:of:in:with:)`, never `screenshotImage`.
- **What was hidden stays hidden.** Pixels are cut as they look, with the covers over them
  (`cut(from:in:limit:under:)`), and take along what has covered them since (`keepCovered(by:)`).
  The image still has the original under the hole, so `isCutFromRedaction` makes the area a
  redaction for history and projects, and deleting it leaves an Erase censor there.
- **They stay sharp.** Places are rounded to whole pixels of the image (`movedPixelsRect`), a drag
  goes from pixel to pixel (`areaDragStep`), and drawing at their own size doesn't smooth.
- The pixels are `stampImage`, the filled hole is `bakedBlurNSImage`, the place they came from is
  `moveSourceRect`. An area that comes back from a file without its pixels or its hole is dropped,
  and the flattened picture is used, like for any annotation that can't be restored.

## Pins and previews

- **`PinBoard` alone puts a pin on the screen or takes it off.** `settle(_:)` decides from what the
  user chose (Hide All, Hide from Screenshots and Recordings) and from what macshot is doing
  (`captureStarts`/`captureEnded`). The two closures it is made with do it: a pin that appears
  during a take waits until the take's filter names it.
- **What a take leaves out is on the window.** `PinWindowController.applyOptions(to:)` sets
  `takeRole`: `.never` for a pin that is hidden from captures, `.previewOrPin` for the others. It is
  the one place where options reach a window.
- **A pin is never key** (`PinPanel.canBecomeKey`), so a click on it leaves the keyboard where it is,
  and Esc and ⌘Q never reach it. macOS sends pinches to the key window only, so pinching over a pin
  does nothing.
- **"Hide from Screenshots and Recordings" doesn't rely on macOS.** For a screenshot of macshot's the
  pin leaves the screen, also for the editor's Add Capture (`addCaptureStarts`). `sharingType = .none`
  is only for other apps, which can show such a window anyway since macOS 15.4. It works once per
  window (measured on macOS 27.2), so changing the option makes a new window.
- **A pin's options never change its picture.** Copy, Save and Open in Editor use `image`. Opacity is
  drawn by `PinView`.
- **100 % is the picture's own size, on whole points.** `PinGeometry` keeps place and scale apart from
  the window's frame, which is always in whole points: a zoom has many small steps, and rounding each
  one moves the pin. 40 points of a pin always stay on a display (`reach`). `home` is where the user
  put it, `geometry` where it is while that display is gone.
- **A kept pin is its visible picture and nothing else** (`PinStore`): no annotations and no original
  pixels, so nothing a redaction covers. The picture is written first and removed last, and what isn't
  a complete pin is cleared away at launch. A picture counts only when its PNG has an end (`IEND`),
  because ImageIO makes a picture of half a file without complaint. A second instance (Restart) reads
  the pins only after the first has exited.
- **A panel that must not be in a capture sets `animationBehavior = .none`,** and the caller flushes
  with `CATransaction.flush()`. With the usual animation a preview card stayed on the screen for about
  250 ms after `orderOut`. Their tooltips are windows of their own (`FloatingHintPanel`), because
  macOS's can't be taken off the screen.
- A preview card closes after a swipe of 15 % of its width, 24 to 48 points
  (`ThumbnailDismissMetrics`). While a take holds it off the screen its countdown doesn't run.
- A save panel that a preview or a pin opens borrows the keyboard: `AppDelegate.borrowFocus()` returns
  what gives it back.

## The toolbars

- **The options row exists for every tool.** A selected annotation shows its options there, also when the
  tool has none.
- **No button leaves the display.** `ToolbarStripView.maximumLength` is the room there is: the buttons move
  closer together before the last one is cut off. An editor window is at least 800 points wide, which is
  enough for 24 buttons without gaps. There are 23.
- **A moved toolbar is never saved.** `ToolbarMover` holds the corner with the grip for one capture or
  one editor window. Automatic placement stays in `OverlayView`, and is used for every strip that wasn't
  moved. Everything about edges, the notch and the side of the options row is in `ToolbarPlacement`.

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
  turns in `Annotation.turn(_:on:)`: a new property with a position goes into `Annotation.movePlaces(by:)`,
  which the flip uses too, and one with an angle or a size also into `turn`. Number badges keep their points
  and turn only their digits (`numberRotation`), because their handles drag the points directly. Use
  `boxOnCanvas`, not `boundingRect`, for the area an annotation covers.
- **A flip goes through `OverlayView.flipImage`** (`PictureFlip.swift`). It negates angles, mirrors added
  pictures, and makes covers and holes again (`remakeCovers()`). A translation is mirrored like the
  picture whose text it replaces: its `startPoint` and `endPoint` come out swapped, and
  `drawTranslateOverlay` goes by that. Typed words, numbers and emoji stay readable. But a label that a
  later shape covers in part is mirrored as a picture and loses its text, or the hidden part would move out
  from under the shape: a label without `attributedText` can't be edited.
- Every tool that draws needs a sample in `EditorRotationTests.samples()`
  (`PictureFlipTests.testThereIsASampleOfEveryToolThatDraws`): the turn, the flip and the resize are
  compared with the finished picture for each of them.
- **Another size is another number of pixels.** A pixel stays as large as it is in points, so the picture
  and everything on it get larger or smaller on the canvas, and a saved file keeps its resolution. What
  has a size of its own (a badge, an outline, a text's margins) takes `Annotation.drawScale` into account,
  or is drawn in its first size and scaled as a whole (`isDrawnResized`). Pixels go through
  `PictureResampler` (vImage): Core Graphics mixes the outermost ones with nothing, which leaves a dark or
  clear line along the edges. The size in a save panel (`SaveOptionsView`) is for that one file and changes
  nothing in the editor.
- **A change in the options row is one undo step, stored late.** The row changes the selected annotation at
  once and stores the step with the next thing that happens. Whatever pushes an undo entry of its own calls
  `commitOptionChange()` first, or both are undone in the wrong order. Another selection does it by itself.
  A color or an option from anywhere else says `ToolOptionsRowView.willChange(_:)` before it changes
  something.
- **Several selected labels keep their own styles.** Their options show those of the first one, and a click
  changes only what was clicked (`applyTextFormattingToSelectedAnnotations(_:)`).
- **Only additions belong to a group.** `groupID` makes one step of what was added together. Undo and Redo
  go on only while the next entry is an `.added` one: a later change of one of them is a step of its own.
  Copies get a group of their own.
- **Option turns a drag into one of copies** for as long as it is held (`dragCopies`). The annotations
  themselves go back to where they were, with their covers: a redaction that is copied never uncovers.
- **While annotations follow the pointer no key acts on them** (`isMovingAnnotations`). Escape calls the drag
  off: they go back, and copies are gone. Anything else would change what is under the hand and leave the
  drag's undo step wrong.
- **One fit.** ⌘1, the zoom menu, opening, turning and cropping a picture, and undoing those all go
  through `fitEditorCanvasToWindow` (`EditorFit.swift`). The scroll view's insets (what the toolbars
  cover) are screen points, the clip view's bounds count the document's: divide by the magnification.
- **A label keeps its lines when its letters change.** Whatever changes the font, size or style of a
  finished label does it in `Annotation.changeLetters`: the box becomes as wide as the lines need. A box
  that was dragged keeps its width while there is room. `reRenderTextImage` alone keeps the box and may
  wrap the text again; it is for a file that is loaded, which must look as it was saved. A color goes
  through `recolor(_:)`: the letters have theirs in the text.
- **A picture is a PNG when its format can't hold it** (`ImageEncoder.Format.holds`): WebP ends at 16,383
  pixels in one direction, JPEG at 65,535, and a scroll capture can be longer. A file for another app gets
  its ending from `encodeFile`, never from the setting.
- **A label's style is remembered as a whole, and only when somebody picks one**
  (`TextEditingController.rememberStyle()`). Selecting or opening an older label shows its style in the
  options row but doesn't pass it on, and neither does formatting a few of its words.
- **Combined captures are finished pictures.** `CombinableCapture` reads the history's file or what an
  open editor would copy, never what is under it, and the editor waits for its redactions first.
  `CombinedPicture` is pure and works in points: a Retina capture and one from another display are as
  large beside each other as they were on the screen, and the sharpest one decides how many pixels the
  picture has. One capture is decoded at a time.
- The double-click action runs only through `performDoubleClickAction()`, in the overlay and while
  `isDoubleClickToCopyEnabled`.
- The screenshot mark (`ScreenCaptureMetadata`) goes only on images the user saves or drags out, on
  the staged file before it is published. Not on history files, uploads, recordings or projects.

## Scroll capture

One `ScrollCaptureCoordinator` runs at a time. `ScrollCaptureController` follows the page,
`ScrollCaptureEngine` matches and stitches, and `ScrollCaptureEnvironment` is everything outside
macshot, so tests can scroll a drawn page.

**Matching and stitching**

- A frame that can't be placed is left out, never guessed at. `ScrollFrameMatcher.match` returns nil
  unless the rows on screen in both frames are found again to the last sample (`ScrollRowMatcher`),
  or most of what is visible lines up, or, beside a playing video, at least a whole line of text that
  was nowhere else is there again. The stitcher then keeps its reference and reports `isLost`, the
  bar asks the user to scroll back, and Auto Scroll takes a shorter step. Don't start over from the
  current frame: that glues two parts of the page together that don't belong next to each other.
- A mean difference can't tell the rows of a table apart: a whole row off costs less than the noise a
  mean has to allow for. That is what `ScrollRowMatcher` is for. In a list, where most rows are
  somewhere else as well, a place is refused when more rows speak against it than there are rows that
  fit only there. A few may, because the row under the pointer often has a color of its own.
- Rows are compared in groups of columns, and no group may reach from a sidebar into the page: it
  would follow neither. `ScrollFrameMatcher.withMargins` says which columns are the page's.
- A side is left out, and filled with its background, only if it is there again at another place
  (`movesOnItsOwn`): a sidebar that scrolls at its own rate or comes to a stop. A video at the side
  of the page doesn't follow the scroll either, but nothing of it is there again.
- A strip goes on where the image ends, or above what has changed at the lower edge since the last
  frame: a bar that lets the page shine through, a picture that has only now loaded, a video on its
  way in. In one pair of frames they look the same, so nothing is held back on suspicion;
  `ScrollStitcher.changedRow` goes up from the lower edge until the pixels are the same again.
- Rows of the last scroll that are too few for a strip (a 24th of the window) wait for the next one,
  the end, or the page turning back: fewer seams, and sidebars are judged on more rows. So
  `status.pixelSize` can be a few rows behind while the page rests; the finished image never is.
- Sidebars that go a way of their own are found first, column by column (`ScrollRowMatcher.sides`), and
  the page is placed without them: they are there again as completely as the page, so a dense sidebar
  outvotes a page with little on it. Nothing is taken for a side where no piece stands out, where many
  columns fit more than one way (most of a list does), or where the page's own rows don't settle it.

**Following the page**

- Scroll events say that the page moves. Every half a second the page is looked at without one, because
  keys and the scroller send none (`lookAtThePage`). `hasMoved` adds nothing to the image. What it can't
  place counts as a jump only when it looks the same twice: a video never does. Until the axis is known
  it looks up and down only, or a slide show would be captured sideways.
- What a page shows beyond its end is taken back once it rests (`dropOverscroll`), by Done as well. That
  is decided by the page being further up than the image ends, and so it is after somebody has scrolled
  back up. `wentBack` tells the two apart until something new is added.
- A page is watched from before its first frame. Once it is scrolled, the capture begins with the last look
  before that: on a page that never rests the wait would skip what goes by.

**Auto Scroll**

- Its speeds are 12, 20, 30 and 40 % of what scrolls, because the matcher places those exactly on
  every kind of page that was measured. `ScrollStepSizeTests` checks them: run it after a change to
  the matcher, and measure before making a step longer.
- A step without movement isn't the end of a page yet; three in a row are
  (`AutoScrollPlan.stillStepsAtTheEnd`), because a page can load more at its end, and only on a page
  that Auto Scroll has moved before. Otherwise the user is told that it can't be scrolled.
- It posts at `.cgSessionEventTap` and names a place on the page in each event; the pointer goes back
  right behind it. Mouse utilities rewrite wheel events at the HID tap (#186), and a pointer resting
  on the page hovers what scrolls under it.
- A page is at rest when two looks at least 35 ms apart are the same. Closer together they can show
  the same refresh of the display. The wait is bounded: a page with something playing never rests.

**What is on screen meanwhile**

- Frames show what is behind the overlay of the captured display, so nothing of macshot's may be
  below that overlay (257): the preview is at 258 and the bar at 259. The anchor is the overlay the
  capture was started from, never just any (#112).
- What covers a page is another app's ordinary window (layer 0) in front of the page's window and over
  the captured area, unless it was there at the start. Notifications, menus, panels, macshot's windows
  and the page's own app don't count. Frames count as covered for 0.3 s longer than the window list
  says: a window that is closing can still be seen.
- A hint in the bar is its own line of text (`RecordingHUDHintPanel`): macOS shows no tooltips for an
  app in the background.

**How it ends**

- Everything it takes from the Mac is in `ScrollCaptureControls` and given back by `stop()`. The
  overlay's `reset()` ends a running capture first (`endScrollCaptureWithTheSession`), so a change of
  Space and a display that goes both give the keys and the pointer back. Another display's Space may
  change: what counts is whether the page's window is still on the screen (`pageIsOnScreen`).
- Escape, ⌃⌥A and ⌃⌥Z are hotkeys only while it runs: the active app doesn't get them. Return, Space
  and ⌘C mean something in the page, so they count only while the overlay has the keyboard, and never
  when another window of macshot has it.
- The overlay often keeps the keyboard until somebody clicks the page. Its own shortcuts rest then: U
  would upload the first screen. No other capture begins meanwhile (`canStartCapture`).
- Escape and Quit throw it away; everything else keeps it. One that loses its overlay delivers what it
  has beyond the first frame (`interruptSession`), after the capture that took its place.
- `OverlayViewDelegate` and `OverlayWindowControllerDelegate` methods with a default must be declared
  in the protocol too. Declared in the extension only, the default is called even when the delegate
  has its own: ⌘C in a scroll capture never copied because of that.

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
