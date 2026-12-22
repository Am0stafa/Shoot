# macshot user guide

How to use this fork of macshot on a Mac every day: screenshots, annotations,
screen recordings and product demos. Building, installing, updating and
signing are covered in [fork.md](fork.md); what the fork changes is in
[FORK-CHANGES.md](../FORK-CHANGES.md).

## Contents

- [Install and first launch](#install-and-first-launch)
- [Permissions](#permissions)
- [Global shortcuts](#global-shortcuts)
- [Taking a screenshot](#taking-a-screenshot)
- [Annotating](#annotating)
- [Copy, save, pin and share](#copy-save-pin-and-share)
- [The editor window and projects](#the-editor-window-and-projects)
- [Scroll capture, OCR and history](#scroll-capture-ocr-and-history)
- [Recording the screen](#recording-the-screen)
- [Editing a recording in Studio](#editing-a-recording-in-studio)
- [Recording a product demo, step by step](#recording-a-product-demo-step-by-step)
- [Privacy checklist](#privacy-checklist)
- [Settings worth knowing](#settings-worth-knowing)
- [Troubleshooting](#troubleshooting)

## Install and first launch

You need Xcode 26 or later. From the repository folder:

```bash
scripts/build-local.sh --setup
```

`--setup` checks Xcode and disk space, offers to create a local signing
identity, builds a Release copy, installs it as `/Applications/macshot.app`
and opens it. Accept the signing identity: macOS ties Screen Recording and the
other permissions to the app's signature, and with the identity they survive
rebuilds. After a `git pull`, update with:

```bash
scripts/build-local.sh
```

It asks before quitting a running macshot (and asks again if an editor is
open), installs the new build and reopens it. `scripts/build-local.sh --help`
lists the options: `--offline` builds **macshot Offline**, which has no upload
or cloud features at all; `--universal` adds Intel; `--build-only` skips the
install; `--uninstall` removes it. A build from source never updates itself
from upstream's releases, and **Settings › About** shows the branch and commit
it was built from.

macshot lives in the menu bar (no Dock icon). It shows a Dock icon only while
an editor window is open, minimized ones included.

## Permissions

| Permission | Needed for | When it is asked |
|---|---|---|
| Screen Recording | every capture and recording | first capture |
| Microphone | narration in recordings | first recording with the microphone on |
| Camera | the webcam bubble | first recording with the camera on |
| Input Monitoring | click highlights and keystroke overlays while recording | first recording that uses them |
| Speech Recognition | captions and removing pauses in Studio, on this Mac only | the first time you use either |

If a capture would only show a gray screen or your wallpaper, macshot
stops and opens a window that explains how to turn Screen Recording back on:
switch macshot on in **System Settings › Privacy & Security › Screen &
System Audio Recording**, then quit and reopen macshot. If it is already on
but captures still fail (this happens after a build signed differently),
remove macshot from that list with the minus button and add it again.
Until you open System Settings from that window, pressing the capture
shortcut brings the window forward instead of asking macOS again. After
that, the next capture tries once more, and the window comes back if macOS
still refuses.

## Global shortcuts

| Shortcut | Action |
|---|---|
| ⇧⌘X | Capture Area |
| ⌃⇧⌘F | Capture Full Screen |
| ⌃⇧⌘S | Quick Capture (select, then save or copy at once) |
| ⌃⇧⌘T | Capture OCR (select, then copy the text) |
| ⌃⇧⌘R | Record Area |
| ⌃⇧⌘H | History panel |

Change them in **Settings › Shortcuts**. Apart from Capture Area, the defaults
use ⌃⇧⌘ so that ⇧⌘S, ⇧⌘R, ⇧⌘T, ⇧⌘F and ⇧⌘H keep working in other apps
(Chrome's hard reload no longer stops a recording, for example). If macOS
refuses a shortcut, macshot says so once, shows it in red in Settings ›
Shortcuts and leaves it out of the menu bar menu. macOS doesn't tell macshot
when another app uses the same shortcut; if one does nothing or also triggers
something else, pick a different one.

## Taking a screenshot

1. Press ⇧⌘X (or click the menu bar icon › **Capture Screen**).
2. Drag a selection. To capture a window, hover it and click; **Tab** turns
   window snapping on and off, **F** takes the full screen.
3. Adjust the selection with its handles, the width and height fields, or an
   aspect preset. Edges snap to strong lines; hold **Option** to stop that.
4. Annotate (below), then press **⌘C** to copy, **⌘S** to save, or **Return**
   for your default action. **Esc** cancels, even after you have switched apps
   with ⌘Tab in the middle of a capture.

A capture delay (3, 5, 10 or 30 seconds) is in the menu bar menu. Your app
stays in front while it counts down, so you can open a menu or hover over
something for the screenshot. **Esc** calls it off from any app.

With several displays, the one under the pointer is captured first and each
display's overlay appears as soon as it is ready.

To dim only the display under the pointer, turn on **Show capture overlay
only on the display under the pointer** in Settings › Capture. The others stay
usable, and an app you click there keeps the keyboard. Click the dimmed
display to give the keys, **Esc** included, back to the capture. When the
capture ends, the app you clicked is still the one in front.

## Annotating

Pick a tool from the toolbar or press its key once a region is selected:

| Key | Tool | Key | Tool |
|---|---|---|---|
| V | Select & Move | S | Auto-Adjust Selection |
| A | Arrow | L | Line |
| P | Pencil | M | Marker |
| R | Rectangle | O | Ellipse |
| T | Text | N | Number |
| B | Censor (pixelate, blur, solid, erase) | H | Highlight (spotlight) |
| I | Color Sampler | G | Stamp / Emoji |
| E | Open in Editor | F | Pin |
| U | Upload | | |

The keys follow your keyboard layout and can be changed in Settings ›
Shortcuts. Useful habits:

- **Shift** while drawing makes straight lines and perfect shapes; **Space**
  moves the shape you are drawing.
- With **Select & Move**, click an annotation to edit its color, width or
  style, drag it, resize or rotate it; drag on empty space to select several.
  Arrow keys nudge the selection by 1 point (10 with Shift).
- Right-click a line or arrow to add a bend point.
- The **Censor** tool can auto-redact emails, phone numbers, card numbers,
  API keys and similar text, and detect faces.
- **Measure** can be calibrated to real units with **Set Scale**.
- ⌘Z and ⇧⌘Z undo and redo; the chords can be changed in Settings.

## Copy, save, pin and share

- **Copy** puts image data on the clipboard (PNG and TIFF, plus your chosen
  format if you turn that on). Retina captures are tagged 144 DPI, so they
  paste into Keynote, Pages, Word and Mail at their on-screen size.
- Text you are still typing is part of whatever you copy, save, pin or
  upload; there is no need to click away first.
- **Save** writes PNG, JPEG, HEIC, WebP or AVIF to your save folder. The
  file name template accepts tokens such as `{date}` and `{window}`, and a
  `/` creates subfolders inside the save folder.
- **Pin** keeps the capture on screen in an always-on-top window.
- **Upload** sends it to imgbb, Google Drive or an S3-compatible bucket (not
  in macshot Offline).
- **Beautify** adds a window frame, shadow and gradient background; **Adjust**
  applies non-destructive brightness, contrast and color presets.
- After a capture, a preview card offers Copy, Save, Pin, Edit and Upload. Its
  **Open With** and **Share** menus show app icons on macOS 27.

## The editor window and projects

Press **E** during a capture, or **Edit** on a preview card or history entry,
to open the editor window. It adds crop, flip, zoom (0.1×–8×), **Add Capture**
to combine several regions, and **⌘V** to paste an image as a layer.

**⇧⌘S** saves an editable `.macshot` project (the image plus every annotation);
**⌥⇧⌘S** is Save Project As. Double-clicking a `.macshot` file opens it again
with all annotations editable. macshot never makes itself the default app for
ordinary images or videos.

## Scroll capture, OCR and history

- **Scroll Capture**: select the scrolling area, click the Scroll Capture
  button, then scroll at a steady pace. macshot stitches the frames, keeps
  headers and sidebars once, and shows a live preview; click stop when done.
- **OCR**: ⌃⇧⌘T, select, and the text is copied. The result window can
  translate it; QR codes and barcodes are detected with Open and Copy actions.
- **History**: ⌃⇧⌘H opens the history panel and the menu bar has **Recent
  Captures**. Reopening a capture keeps its annotations editable.

## Recording the screen

1. Press ⌃⇧⌘R (or use the menu bar), then select an area or a window. The
   screen stays live meanwhile, so you can frame a video while it plays.
2. In the recording popover choose the frame rate, system audio, microphone,
   camera, click highlights and Show Keystrokes, and what happens after
   recording.
3. Start. A border shows the recorded area and the rest of the screen is
   dimmed. Neither is in the video, nor are the control HUD and, when Studio
   redraws them (see below), the click and keystroke overlays. With **Hide
   recording controls** on, only the border stays.
4. With a capture delay set, the take counts down first. **Esc** from any
   app, a click on the countdown or ⌃⇧⌘R again calls it off.
5. "Starting…" in the bar means nothing is recorded yet; begin when the time
   runs. Stop from the bar, with a click on the menu bar icon or with ⌃⇧⌘R.

### The recording bar

The bar sits next to the recorded area and is never in the video. Point at a
button and a line next to the bar says what it does.

- **Pause** and **Stop**. The menu bar shows the elapsed time: click it to
  stop, right-click it for everything the bar can do.
- **Restart** (circular arrow) moves the recording to the Trash and records
  the same area again with the same choices. **Discard** (trash can) stops and
  moves it to the Trash. During the first 30 seconds one click is enough.
  After that the bar asks: click the red button again within 4 seconds, or do
  nothing and the recording goes on. To get a recording back, open the Trash
  and drag the movie out of its folder, the one with the long name.
- **Mark Moment** (flag) remembers an important moment for the editor. In a
  full-screen recording use a shortcut instead: the bar isn't in the video,
  but the pointer on its way to it is.
- **Microphone**: the small meter moves when you speak. An orange, crossed-out
  microphone means nothing was heard for 6 seconds at the start, or for 20
  seconds later on. The recording goes on, so check the mute switch and the
  input, or restart. If the microphone you chose isn't connected, macshot asks
  before it records: use the Mac's current one, record without, or cancel.

With **Hide recording controls** on, the menu bar is where macshot asks and
warns. It is part of a full-screen recording.

**Settings › Shortcuts** has pause, restart, discard and mark moment at the end
of the list. None is set. They work only while recording and don't appear in
recorded keystrokes; the rest of the time the keys belong to the app in front.
Raycast, Alfred, Shortcuts or a Stream Deck can open `macshot://` followed by
`pause-recording`, `resume-recording`, `toggle-pause-recording`,
`restart-recording`, `discard-recording`, `mark-moment` or `stop-recording`.

### Microphone and system audio together

Most players and websites play only the first audio track of a movie. A
recording that doesn't open in the editor therefore gets one track with both,
in a file named "… (mixed)". **Settings › Recording › Audio tracks** sets the
two volumes, asks each time instead, or keeps the tracks separate. The original
with both tracks stays in the recordings folder, and in the editor both are
always there.

### What this fork guarantees while recording

- Area recordings are pixel-exact, so text stays sharp even for odd sizes.
- The display doesn't dim, sleep or lock while a take records. It can while
  the take is paused.
- Trackpad taps (one- and two-finger) count as clicks for highlights and
  auto zoom.
- With **Show Keystrokes › Shortcuts Only**, ordinary typing such as
  passwords, tokens or e-mail addresses is never stored with the take. Only
  key combinations and special keys are. Choose **All Keystrokes** before
  recording if you want typing shown.
- Microphone narration has no clicks or buzzing.
- Preview cards from earlier screenshots stay hidden until the take ends, so
  they are never in the video.
- Every take is kept in its own folder (menu bar › **Show Recordings in
  Finder**). A take that ends with a problem but still plays is kept and
  opened as usual. If macshot or the Mac crashes during a take, the next launch
  offers to open what was recorded. Nothing is deleted automatically.

## Editing a recording in Studio

Turn on **Settings › Recording › Editable pointer, clicks and keystrokes**
before recording. macshot then records the pointer, clicks and keys
separately, and Studio (the video editor) can restyle them instead of having
them baked into the pixels.

In Studio you can:

- trim, cut, speed up or freeze parts of the timeline;
- remove pauses and filler words in one click (below);
- play the preview at 1×, 1.5× or 2× to review a long take. Exports keep
  their own speed;
- add zooms by hand or let auto zoom follow your clicks;
- smooth the pointer, change its size and click ripple. The smoothed pointer
  still lands exactly on each clicked control;
- frame the video with padding, rounded corners, shadow and a background;
- style the keystroke overlay, the webcam bubble and captions generated
  on-device from your narration;
- export from the **Export** panel: MP4 at High, Medium or Low quality
  (Medium and Low show a size estimate), or GIF.

**Captions › Remove Pauses & Filler Words** cuts silences longer than 0.7 s
and hesitations such as "um", using speech recognition on this Mac:

- It keeps every moment where something moves or changes on screen, and your
  texts, zooms and freeze frames stay whole.
- "Silence" means no speech. A sound the app plays over a still screen can be
  cut, so listen to the result.
- The cuts are marked **Auto** on the timeline. One undo or **Restore Removed
  Pauses** brings everything back.

When the timeline is zoomed in, it follows the playhead until you scroll it
sideways. Play, or a click on the ruler, makes it follow again.

Export notes:

- **Resolution** is exactly what Save, Save As, Copy and Upload write. It is
  remembered as a choice (Original or a fixed long edge such as 1920), not as
  pixels, so it means the same thing for the next take.
- GIFs default to the on-screen size, at most 1280 px on the long edge (a
  video only slightly larger, up to 1306 px, keeps its own size), and
  remember their own size.
- MP4 exports put microphone and system audio in one track, so Slack,
  Chrome, Discord and GitHub play both.
- You can close Studio during an export. The result still arrives: "Saved
  to …" with **Show in Finder**, the clipboard for Copy, or the link for
  Upload. Failures show an error.
- **Esc** in Studio never cancels an export. Use **Cancel** in the progress
  panel, which stays in front of the editor.
- Edits are saved automatically next to the recording.

## Recording a product demo, step by step

1. **Prepare the screen.** Turn on a Focus mode so notifications don't
   appear, close unrelated windows, and size the app window to the shape you
   want (for example 1920×1080 for a 16:9 video).
2. **Set up once.** In Settings › Recording turn on **Editable pointer,
   clicks and keystrokes**. Set Show Keystrokes to **Shortcuts Only** unless
   the typing is part of the demo, and choose 30 or 60 fps.
3. **Audio.** Turn on the microphone for narration and system audio if the
   app makes sounds. The meter in the recording bar shows that the microphone
   hears you.
4. **Record.** ⌃⇧⌘R, click the window to snap to it, start. Move the pointer
   deliberately and pause before each click. Use pause rather than stopping
   between sections, **Restart** after a false start, and **Mark Moment** where
   something important happens.
5. **Edit in Studio.** Cut the dead time (**Remove Pauses & Filler Words**
   does most of it), let auto zoom follow the clicks and adjust the zooms that
   matter, add a background and padding, and generate captions if the video
   will play muted.
6. **Export.** MP4 at 1920 for Slack, docs and presentations; GIF (1280 or
   smaller) for READMEs and pull requests. **Copy** pastes the file into
   Slack or Mail directly.

For screenshots in the same demo, set the beautify style once so every image
matches. Use the Number tool for numbered steps and Highlight to spotlight the
feature being shown.

## Privacy checklist

- Keep Show Keystrokes on **Shortcuts Only** for anything involving logins.
- Censor secrets in screenshots before sharing. Auto-redact finds common
  patterns, but check the result.
- `macshot://` links (for Raycast, Alfred or Shortcuts) are off by default,
  because any app or a web page you allow could trigger a capture. Turn them on
  only if you use them: **Settings › General**.
- Uploads go only where you configure them. macshot Offline has none.
- Take a test screenshot after hiding notification banners and the menu bar
  extras you don't want shown.

## Settings worth knowing

- **General**: Launch at login (it shows whether macOS will really open
  macshot at login, with an **Open Login Items** button when approval is
  pending), the menu bar icon, toolbar appearance (Dark, Light or Follow
  System) and `macshot://` links.
- **Capture**: output format and quality, save folder and file name template.
- **Tools**: which tools the toolbar shows and their options.
- **Recording**: frame rate, audio, keystrokes, the editable pointer, the
  recordings folder and what happens after recording.
- **Shortcuts**: global hotkeys, tool keys, undo and redo chords.
- **Uploads**: imgbb, Google Drive and S3 accounts (not in macshot Offline).
- **About**: the build's version and commit, and **Copy Screen Info** for bug
  reports.

**⌘,** opens Settings from the menu bar app and from editor windows (not
while a capture overlay is up).

## Troubleshooting

| Symptom | Fix |
|---|---|
| A capture shows only gray or the wallpaper | Follow the permission window: switch Screen Recording on, or remove and re-add macshot, then quit and reopen it. |
| Permissions are asked again after every rebuild | Create the signing identity: `scripts/create-local-signing-identity.sh`, then rebuild ([fork.md](fork.md#signing-identity)). |
| A shortcut does nothing | Check Settings › Shortcuts; a red shortcut was refused by macOS. Choose another. |
| Videos open in macshot when double-clicked | Finder › Get Info on a video › Open with › choose your player › **Change All**. |
| Launch at login doesn't stick | Settings › General shows the real state. Approve macshot in System Settings › General › Login Items. |
| A recording seems lost after a crash | Relaunch macshot and use **Open** in the recovery notice, or menu bar › **Show Recordings in Finder**. |
| Click highlights or keystrokes are missing | Grant Input Monitoring in System Settings › Privacy & Security, then record again. |
| Something else is wrong | Settings › About › **Copy Screen Info**, plus [fork.md](fork.md#crash-reports) for crash logs. |
