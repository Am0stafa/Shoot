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
| Accessibility | Auto Scroll in a scroll capture, and snapping to buttons and other parts of a window. macOS 27 calls it **Device Control and Data Access** | the first time you use either |
| Speech Recognition | captions and removing pauses in Studio, on this Mac only. Not needed from macOS 26 on, except for a few languages | the first time you use either |

**Settings › Permissions** shows which of them macshot has. The button beside
each asks macOS, or opens its page in System Settings when only you can turn it
on there. Only Screen Recording is needed; the others can stay off.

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

Double-clicking the selection copies it. To make it do what Return does, choose
**Same as Enter** in **Settings › Capture › Double-click action**.

A new capture starts with the color, sizes and styles you used last, also when
you picked them in an editor window.

A capture delay (3, 5, 10 or 30 seconds) is in the menu bar menu. Your app
stays in front while it counts down, so you can open a menu or hover over
something for the screenshot. It is in the picture then, also when you click the
window it belongs to. **Esc** calls it off from any app.

### Capturing a window

A click on a window captures just that window, as you see it on the frozen screen. A
menu, popover or tooltip that was open is in the picture where it lies on the window,
although it closes when the overlay appears. Other apps' windows are never in it, the
rounded corners stay transparent, and the window keeps its macOS shadow. To leave the
shadow out, turn off **Settings › Capture › Include shadow in window captures**.

- A window that something covers is captured whole. macshot takes that picture just after
  your click, so a video in it may have moved on.
- A JPEG can't be transparent: there the shadow lies on white.
- A see-through window shows what you saw through it, or stays see-through when something
  covered it. What you redact in it can't be read in either.
- With **Capture mouse cursor in screenshot** on, the pointer is in the picture when it was
  on the window. When something covered the window, it isn't.
- A window that hangs off the screen, or lies on two displays, is captured
  whole, although the overlay shows only the part on its display. Check the
  rest with **Open in Editor Window** before you share it. The automatic
  redactions search the whole window.

### Capturing without selecting

**Capture Active Window** (menu bar menu) takes the window you are working in,
with its sheet or popover if one is open. **Capture Full Screen Instantly**
takes the display the pointer is on. Both finish at once, without dimming the
screen, and do what you chose in **Settings › Capture › Enter / Quick Capture**.
A capture delay applies to them too.

Give them a shortcut in **Settings › Shortcuts**; none is set. With links
turned on (Settings › General), `open -g macshot://capture-window` captures the
active window too. The `-g` keeps your app in front; without it macOS activates
macshot first, and the window is captured in its inactive look.

### The magnifier: exact pixels and colors

Tap **Option** while capturing: a magnifier shows the pixels around the pointer,
their color and the position. Tap Option again, or press **Esc**, to close it.
Holding Option for something else doesn't open it.

- **C** copies the color. If nothing is selected yet, that ends the capture.
- **Shift** (a tap) changes the format: hex, `rgb(…)`, `hsl(…)` or `hsv(…)`.
  macshot remembers it.
- The **arrow keys** move by one pixel, with Shift by ten. A click then starts
  the selection exactly there.

**Settings › Capture › Color picker magnifier** turns it off or keeps it open
all the time. If you gave C to a tool, C picks that tool once something is
selected.

### Several displays

The display under the pointer is captured first, and each display's overlay
appears as soon as it is ready.

To dim only the display under the pointer, turn on **Show capture overlay
only on the display under the pointer** in Settings › Capture. The others stay
usable, and an app you click there keeps the keyboard. Click the dimmed
display to give the keys, **Esc** included, back to the capture. When the
capture ends, the app you clicked is still the one in front.

If a display is unplugged, moved or changes its resolution while nothing is
selected yet, the capture ends; start it again. A selection you already made
stays.

## Annotating

Pick a tool from the toolbar or press its key once a region is selected:

| Key | Tool | Key | Tool |
|---|---|---|---|
| V | Select & Move | S | Auto-Adjust Selection |
| A | Arrow | L | Line |
| P | Pencil | M | Marker |
| R | Rectangle | O | Ellipse |
| T | Text | N | Number |
| B | Censor (solid, erase, scramble, transparent, pixelate, blur) | H | Highlight (spotlight) |
| I | Color Sampler | G | Stamp / Emoji |
| E | Open in Editor | F | Pin |
| U | Upload | | |

The keys follow your keyboard layout and can be changed in Settings ›
Shortcuts. Useful habits:

- **Shift** while drawing makes straight lines and perfect shapes; **Space**
  moves the shape you are drawing.
- With **Select & Move**, click an annotation to edit its color, width or
  style, drag it, resize or rotate it; drag on empty space to select several.
  Arrow keys nudge the selection by 1 point (10 with Shift). **Esc** during a
  drag puts everything back.
- Right-click a line or arrow to add a bend point.
- **Measure** can be calibrated to real units with **Set Scale**.
- A new text label starts with the style you picked last: font, size, bold, alignment,
  background and outline. Opening an older label doesn't change that. With several
  labels selected, only what you click changes; each keeps the rest of its style.
- Hold **Option** while you drag selected annotations to drag a copy of them; the
  originals stay. Let go of the mouse button before the key. With a drawing tool, press
  Option after the drag has begun: pressed before, it draws over what is there.
- **Radius** in the options of **Highlight** rounds the corners of the spotlight.
- ⌘Z and ⇧⌘Z undo and redo; the chords can be changed in Settings.
- **Move Area** drags a part of the screenshot somewhere else. Draw a frame,
  then drag what is in it or nudge it with the arrow keys. The gap is filled
  with the colors around it. What you had redacted there stays redacted.
- A toolbar is in the way? Drag it by the dots at its end; double-click them to
  put it back. The next capture starts with both toolbars in their usual places.

### Hiding something in a capture

Press **B** for the Censor tool and drag over it. The styles are in the options
row; point at one to read what it leaves of the original:

- **Solid** (the default), **Erase** (continues the colors around it) and
  **Scramble** (random tiles in those colors) leave nothing. Use one of them
  for passwords and names.
- **Transparent** cuts the area out: whatever you put the image on shows through,
  such as a slide or a web page. Gray and white squares stand for it while you
  edit, or the background when Beautify is on. A JPEG can't be see-through and
  gets white there; macshot says so.
- **Pixelate** and **Blur** look softer, but text under them can sometimes be
  read back.

An opaque filled rectangle or ellipse counts as a redaction too. **Radius** rounds
the corners of a censor; outside the curve the original stays visible, so leave it
at 0 where the text reaches into the corners.

macshot can find things by itself. In the Censor tool's options, next to
**Auto**, **PII** covers sensitive text (addresses, card and phone numbers,
passwords, keys and tokens), **All Text** every line, **Faces** and **People**
what they say. The arrow beside PII opens the list of what it looks for. URLs,
host names and domains are at its end, and off until you check them.
A password that looks like any other word is found by the English word before,
beside or above it, such as Password, PIN or API key.

- What is found gets the style chosen in **Settings › Tools › Automatic
  Redaction** (Solid unless you change it). One ⌘Z takes all of it back.
- You can press ⌘C or Save at once: macshot waits until the search is done.
  **Esc** cancels the search. If it finds nothing you are told, and the capture
  isn't copied; repeat the action to use it as it is.
- The first search after installing macshot or updating macOS can take a minute,
  because macOS prepares its text recognition first. If macshot could read some
  of the text only roughly, it keeps what it covered and asks you to check the
  result; nothing is copied or saved by itself.
- Always look at the result. It depends on what macOS can read, and it doesn't
  read pictures you added to a capture. Where nothing may slip through, use All
  Text or draw the censor yourself.

What stays on your Mac afterwards:

- **History** keeps a capture with a redaction as a finished picture, without
  the original underneath, so it can't be edited again from Recent Captures. If
  you would rather keep that, turn on **Settings › Capture › Keep redacted
  captures editable in history**. Captures from before stay as they are; delete
  them there if they hold something you have since covered.
- **Save Project** (⇧⌘S) asks when the project contains redactions. **Flatten
  Redactions** makes them part of the image, for a file you give away. **Keep
  Editable** keeps the original in the file: anyone who opens it can take the
  redactions off.

## Copy, save, pin and share

- **Copy** puts image data on the clipboard (PNG and TIFF, plus your chosen
  format if you turn that on). Retina captures are tagged 144 DPI, so they
  paste into Keynote, Pages, Word and Mail at their on-screen size.
- Text you are still typing is part of whatever you copy, save, pin or
  upload; there is no need to click away first.
- **Save** writes PNG, JPEG, HEIC, WebP or AVIF to your save folder. The
  file name template accepts tokens such as `{date}` and `{window}`, and a
  `/` creates subfolders inside the save folder. A long scroll capture can have
  more pixels than a format allows (WebP 16,383 in one direction, JPEG 65,535); it is
  saved as a PNG then.
- **Pin** keeps the capture on screen above all other windows (see
  [Pins](#pins)).
- **Upload** sends it to imgbb, Google Drive or an S3-compatible bucket (not
  in macshot Offline).
- **Beautify** adds a window frame, shadow and gradient background; **Adjust**
  applies non-destructive brightness, contrast and color presets.
- After a capture, a preview card offers Copy, Save, Pin, Edit and Upload. Rest
  the pointer on a button to read what it does. Swipe the card towards the edge
  of the screen to close it; swipe back before you let go if you change your
  mind. Its
  **Open With** and **Share** menus show app icons on macOS 27.

### Pins

A pin stays above every other window. Drag it with the first click, whatever app
you are in: it never takes the keyboard. Drag an edge or a corner to resize it,
or scroll over it to zoom. The percentage compares it with its own size; click
it for 100 %, where it is sharpest.

Right-click a pin for Copy, Save, **Open in Editor** and:

- **Opacity**, to see what is behind it.
- **Lock (click-through)**: clicks and scrolling go to the app behind it. To
  unlock it, choose menu bar › **Pins › Unlock All Pins**. During a recording
  that menu is at the end of the recording's own.
- **Hide from Screenshots and Recordings**: for notes that only you should see.
  macshot never has such a pin in a screenshot or a recording.

**Other apps can show a hidden pin.** macshot asks macOS to keep it out of what
they capture, but since macOS 15.4 some show it anyway. In a video call share
one window instead of the whole screen, or put the pin on another display. The
same goes for ⇧⌘5, QuickTime and OBS.

Menu bar › **Pins** also hides, shows or closes all of them. **Settings › Capture ›
Keep pins after restart** brings them back where you left them. It is off at
first, because their pictures are then stored on this Mac until you close them.

## The editor window and projects

Press **E** during a capture, or **Edit** on a preview card or history entry,
to open the editor window. **Edit Last Capture** in the menu bar menu opens the
newest capture, with its arrows and labels still editable; you can give it a
shortcut in Settings › Shortcuts. Opening a capture that is already open brings
its window forward, so no two windows save over each other.

The editor adds crop, rotate, flip, zoom (0.1×–8×), **Add Capture** to combine
several regions, and **⌘V** to paste an image as a layer. **Rotate Left** and
**Rotate Right** turn the picture and everything drawn on it. A **flip** mirrors the
picture and what is drawn on it. Words, numbers and emoji you added stay readable. If a
shape covers a part of some words, they are mirrored like the picture, so that what you
covered stays covered; you can't edit them then, but ⌘Z brings them back. After a crop the
tool you had before is active again; **Esc** cancels the crop.

The size in the top bar, such as 2880 × 1800, is a button: it makes the picture
smaller or larger, with everything drawn on it.

Every save panel for a picture has a **Format** and a **Size** for that one file: 100 %,
50 % or a width of your own. It shows how large the file will be. In a **PDF** the text of
the picture can be selected, copied and searched for, except what a redaction hides.
macshot reads that text while the panel is open; if some of it isn't ready in time it says
so, and you can save again. A pin, and a preview while the history is off, give a PDF that is
only the picture, because macshot doesn't know any more what was covered in them.

**⇧⌘S** saves an editable `.macshot` project (the image plus every annotation);
**⌥⇧⌘S** is Save Project As. Double-clicking a `.macshot` file opens it again
with all annotations editable. macshot never makes itself the default app for
ordinary images or videos.

### Several captures in one picture

Press ⌃⇧⌘H for Recent Captures and ⌘-click the captures that belong together
(⇧-click takes everything in between). They are numbered in the order they will
have. Then press **Return** or the button at the top left. From an open editor,
right-click **Add Capture** or choose **File › Combine with Recent Captures...**;
its own picture comes first.

- **Layout** puts them **Side by Side**, **Stacked** or in a **Grid**. With **Same
  height** or **Same width** they line up.
- **Spacing** and **Background** decide what is between and around them: nothing, a
  color, or your Beautify background.
- Drag a capture onto another one to swap them.
- **Open in Editor** makes a new capture of it. The ones it is made of stay as they
  are. Each goes in as you would copy it, so what a redaction hides stays hidden.

## Scroll capture, OCR and history

### Scroll capture

Select the part of the window that scrolls, click **Scroll Capture**, then
scroll. Everything you scroll past becomes one image. Scrolling back up is fine:
nothing is added twice, and headers, sidebars and banners appear once. Wide
content works the same way: scroll sideways and the image grows to the right.

The bar shows how long the image is, and beside the page you see its newest part.

- **Done** (Return) keeps the image. **⌘C** copies it. **Esc** throws it away,
  also from another app.
- **Undo last part** (⌃⌥Z, or the arrow in the bar) takes back what the last
  scroll added. Scroll on from there, or press it again.
- Scrolled too far at once? The bar asks you to scroll back a little. When
  macshot can place the page again it goes on by itself.
- When another app's window covers the page, the capture waits until the page is
  back. Notifications and menus don't matter.
- You can scroll with the arrow keys or the scroller too; click the page first. Page Down
  goes too far at once.
- Changing the Space ends it and keeps what it has. No other capture starts meanwhile.

**Auto Scroll** in the bar, or ⌃⌥A in any app, scrolls to the end of the page by
itself and stops there. Press it again to take over. The first time, macOS asks
to allow macshot under **Accessibility** (macOS 27: **Device Control and Data
Access**). Scrolling yourself needs no permission. Pause a video that fills the
whole selection: while it plays, nothing shows how far the page has moved.
If it stops earlier, the bar says why, and you go on by scrolling yourself.

**Settings › Recording** has its speed, whether it starts by itself, and the longest
image you want. The bar warns you before that length is reached; then the capture
ends and you get everything up to there, which can be a little more.

### Text recognition

- **OCR**: ⌃⇧⌘T, select, and the text is copied. The result window can
  translate it; QR codes and barcodes are detected with Open and Copy actions.
- **Join lines**, at the bottom left of that window, puts every paragraph on
  one line. Lists, headings, tables, code and terminal output keep their lines;
  if macshot can't tell whether a break belongs to the text, it leaves it. The
  choice is remembered, also for text copied without the window (**Settings ›
  Capture › Join lines of the same paragraph**). With a translation open it
  translates whole paragraphs again, which usually reads better.

### History

- **History**: ⌃⇧⌘H opens the history panel. **Recent Captures** in the menu
  bar lists the newest 20, and **Show History Panel** at its end shows all. Several of them
  can become [one picture](#several-captures-in-one-picture).
  Reopening a capture keeps its annotations editable, unless it has a redaction
  (see [Hiding something in a capture](#hiding-something-in-a-capture)).
- Saved images are marked as screenshots, as macOS marks its own. In Spotlight
  or a Finder search, type `kind:screenshot`. To turn it off: **Settings ›
  Capture › Mark saved images as screenshots**.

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
  nothing and the recording goes on. To get a recording back, drag its folder,
  the one with the long name, from the Trash into the recordings folder (menu
  bar › **Show Recordings in Finder**). Then the Recordings window lists it
  again, and Studio can still edit its pointer, clicks and webcam.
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

### What a recording leaves out

**Settings › Recording › Clean recording.** A change counts from the next
recording on. The wallpaper, the Dock and the menu bar always stay.

- **Hide desktop icons and widgets**: off at first.
- **Hide notification banners**: on. You still see them, and a recording with
  system audio still has their sounds. Turn on a Focus to silence those too.
- **Hide macshot previews and pins**: on. Preview cards wait until the recording
  ends. Pins stay on your screen but not in the video. Turn it off if a pinned
  screenshot is part of what you show.
- **Never record these apps**: click **Add…** and choose, for example, your
  password manager, mail and chat. Their windows and their sound stay out of
  every recording, also when you open one in the middle of it. What was behind
  the window is recorded instead. Keys typed into them aren't shown either. The
  app's icon in the Dock, and its menu bar while it is in front, can be seen.

The crossed-out eye in the recording bar shows how many of these apps are open.
Point at it to read which. If macOS doesn't let macshot leave one out, nothing
is recorded while its window is in the area: after 3 seconds the recording
pauses, beeps and names the app. Hide it (⌘H) or move it away, then click Resume.

### Speaker notes

Menu bar › **Speaker Notes**, or the note button in the recording bar, opens a
window for your text. It stays above everything, and no recording or screenshot
made with macshot shows it.

- Click into the text to type or paste. **Esc** gives the keyboard back to the app
  you are showing. Until you click into the text, the notes never take it.
- The play button scrolls the text, the slider with the hare sets the speed. The
  text waits while the pointer is over it, and for a moment after you scrolled it
  yourself. The two letters change its size, the last slider the background.
- Drag the strip at the top to move the window, the lower right corner to resize
  it. ⌘W closes it. Text, size and place are remembered on this Mac and are never
  part of exported settings.
- **Other apps can show them.** macshot asks macOS to keep the window out of what
  other apps capture, but recent versions don't always do that. In a video call
  share one window instead of the whole screen, or keep the notes on another
  display. The same goes for ⇧⌘5, QuickTime and OBS.

### Smaller recordings

- **Settings › Recording › Video codec › HEVC (smaller files)**: the original that
  macshot keeps takes much less room and looks the same. Studio opens it as usual
  and still exports H.264. Some browsers and apps can't play the original itself:
  choose H.264 if you send that. A Mac without a hardware encoder for HEVC keeps
  recording H.264.
- **Record Retina displays at 1x**: half the width and height, for long recordings
  that nobody zooms into. Leave it off for videos with zooms.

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
- Keys typed into the speaker notes or into an app you never record are not
  stored with the take, and a press on the recording's own controls is no click.
- Every take is kept in its own folder (menu bar › **Show Recordings in
  Finder**). A take that ends with a problem but still plays is kept and
  opened as usual. When only 256 MB are left on the disk, a take ends by itself
  and is kept. If macshot or the Mac crashes during a take, the next launch
  offers to open what was recorded. Nothing is deleted automatically, unless
  you turn on the clean-up described below.

### All your recordings

Menu bar › **Recordings...** shows everything you recorded, newest first, also
what you saved or copied somewhere else.

- Type in the search field (⌘F) to find a recording by name or date: "checkout",
  "yesterday", "22 december".
- Double-click one, or press Return, to open it in Studio. **Space** shows it in
  Quick Look. The small icons say what it has: edits, a webcam, an editable
  pointer, marked moments.
- **Rename...** (F2) gives it a name, which macshot suggests when you export. The
  files keep theirs.
- **Move to Trash** moves the whole recording with its edits. macshot asks first
  when it is more than one plain recording, and refuses while one is in use.

**Joining recordings.** Select two or more and choose **Join into One...**, drag
them into the order you want and press **Join**. Studio edits the result like any
other recording: pointer, clicks, keystrokes, webcam and marked moments are where
they were in each part. It has the size of the first one. Edits made before are
not carried over, so join first, then edit. The recordings it is made from stay.

**Cleaning up.** **Settings › Recording › Move old recordings to the Trash** looks
once a day for recordings older than you choose (30 days at first). It is off
until you turn it on. What you named, didn't finish or have open always stays, and
what you edited stays unless you tick **Also move recordings with edits**.
macshot asks first when recordings would go at once, and says what it moved. You can
put a recording back from the Trash, and then it stays.

## Editing a recording in Studio

Turn on **Settings › Recording › Editable pointer, clicks and keystrokes**
before recording. macshot then records the pointer, clicks and keys
separately, and Studio (the video editor) can restyle them instead of having
them baked into the pixels. Studio opens other movies too (**Open Video...** in
the menu bar menu); they only lack the pointer, clicks and keys.

The panels on the left set how the whole video looks. What happens at a
moment is a block on the timeline: **Add**, under the video, puts one at the
playhead. Drag a block to move it, drag its ends to change its length, click it
for its own panel. Edits are saved automatically next to the recording, and
every change can be undone.

The basics:

- trim, cut, speed up or freeze parts of the timeline;
- remove pauses and filler words in one click (below);
- play the preview at 1×, 1.5× or 2× to review a long take. Exports keep
  their own speed;
- add zooms by hand or let auto zoom follow your clicks;
- smooth the pointer, change its size and its clicks. The smoothed pointer
  still lands exactly on each clicked control;
- frame the video with padding, rounded corners, shadow and a background;
- style the keystroke overlay, the webcam and captions generated on-device
  from your narration;
- export from the **Export** panel (below).

When the timeline is zoomed in, it follows the playhead until you scroll it
sideways. Play, or a click on the ruler, makes it follow again.

### Getting through a recording quickly

The timeline has the keys of other video editors. The keyboard button at the
right end of the bar under the video lists all of them.

| Key | What it does |
|---|---|
| Space | Play or pause |
| L | Play; again for 2× and 4× |
| J | Back one second; twice quickly plays backwards, again for 2× and 4× |
| K | Stop |
| ← → | One frame; with ⇧ one second |
| ↑ ↓ | Previous or next edit |
| ⌘L | Loop the selected item, or the whole video |
| I, O | Start or end the video here |
| X | Cut: press it where the cut starts and again where it ends. Esc cancels |
| M, Z, T, C, A | Add a marker, a zoom, a text, a cut of a second; draw |
| ⌘D | Duplicate the selected item |
| ⌥← ⌥→ | Move the selected item one frame; with ⇧ ten |

With a picture or drawing selected on the preview, the arrow keys move it by one
pixel of the recording, with ⇧ by ten.

Select a zoom and use the arrows at the top of its panel to go from one to the next.
**Use This Level for All Zooms** and **Use This Speed for All Zooms** copy its settings
to the others. **Remove Automatic Zooms** and **Remove All Zooms** are in the **Zoom**
panel.

### Removing pauses

**Captions › Remove Pauses & Filler Words** cuts silences longer than 0.7 s
and hesitations such as "um", using speech recognition on this Mac:

- It keeps every moment where something moves or changes on screen, and your
  texts, zooms and freeze frames stay whole.
- "Silence" means no speech. A sound the app plays over a still screen can be
  cut, so listen to the result.
- The cuts are marked **Auto** on the timeline. One undo or **Restore Removed
  Pauses** brings everything back.

### Speeding up the parts where nothing happens

Open **Speed & Markers** (the last icon on the left) and click **Speed Up Idle Time**. macshot
looks for stretches of three seconds or more in which the pointer rests, nothing is
clicked or typed, nothing moves on the screen, nobody speaks and the Mac plays no
sound, and plays them faster. In a long recording the search takes a while; the line at
the top says that it is still looking, and you can go on editing.

- **Speed** sets how much faster: 2, 3, 4, 6 or 8 times. It also changes the ones that
  are there.
- **Speed Up Typing** does the same for stretches in which you only type. It needs a
  recording made with Show Keystrokes.
- What you placed yourself (texts, zooms, markers, captions, voiceovers, your own speed
  changes) keeps its pace. Place it first, or run the search again afterwards.
- One undo takes everything back, and **Remove Automatic Speed-Ups** does so later. To
  keep one, change its speed or drag its edge: it is yours then.

### Markers and chapters

Click the flag in the recording bar, or press the **Mark Moment** shortcut, whenever
something worth showing happens. When the recording opens in Studio, the **Speed &
Markers** panel shows those moments, and they are flags on the ruler.

- **Add Zooms at Markers** places a zoom at every marker that has none yet, looking where
  the pointer was.
- **M** adds a marker at the playhead, also while the video plays.
- Click a marker in the list to go there. Its panel has a name, the time (type another one
  to move it), **Zoom Here** and **Delete**.
- **Copy Chapters** copies one line per marker, such as `1:23 Set up the project`, for the
  description of a YouTube video, in the times of the finished video. YouTube shows
  chapters only when there are at least three and each lasts ten seconds; the panel says
  so when that isn't the case.

### Drawings and pictures over the video

**Add › Annotate** draws an arrow, a box, a number, a highlight or text on the
frame at the playhead. It appears and disappears with its block, with an
entrance of your choice. **Add › Overlay…** lays a movie, also one with
transparency, or a picture over the recording. Move, scale and rotate both on
the preview. To animate one, choose **Add Keyframe** in its panel at one moment,
move the playhead, and change position, size, rotation or opacity there.

- The window for drawing shows the frame as the video has it, with what is blurred or
  covered there. **⌘V** pastes a picture into its middle, and **Return** or **Done** adds
  the drawing. **Edit Drawing…** opens it again.
- What a drawing covers with a solid box, a blur or pixels is covered from the first
  frame to the last. Entrance and exit are for everything else in it.
- A magnifier shows its spot as it was when you drew it, as a still picture. In older
  projects magnifiers are empty until you choose **Edit Drawing…** and **Done** once.
- Made shorter, an animated item keeps moving as before up to its new end.

### Hiding something in a video

**Add › Blur** puts a box over a part of the recording, for as long as its block on the
timeline. Text under a blur or pixels can sometimes be guessed back, so choose **Solid** in
its panel for real secrets.

What you hide often moves: a page scrolls, somebody drags the window. Put the box over it at a
moment when all of it can be seen, and choose

- **Follow**: the box goes along for as long as its block lasts;
- **Follow While Visible**: macshot also finds out when it appears and disappears, and
  sets the ends of the block.

Where it couldn't be followed, the panel says from when to when. **Show Me** goes there: drag
the box to the right place, or choose **The Box Is Right**.

**Add › Find Private Information…** reads the text of the whole recording and lists the e-mail
addresses, card and phone numbers, passwords, keys and other private text in it, each with
a small picture. A click on one goes to its moment. Nothing is hidden before you
say so: check what you want to hide, pick a style and choose **Hide Selected**. Every text
gets boxes that go along with it, also while it is typed. They are blocks on the timeline
like any other.

- All of it happens on your Mac. What was read is neither saved nor logged.
- When some text couldn't be read, the panel says where, and **Show Me** goes there. Look at
  that yourself. Often it is the moment in which a window with something private opens: it
  is on the screen already while the window grows.
- Small, blurred or cut-off text can be missed, and captions, keystrokes, the webcam and
  added clips aren't searched. Watch the video once before you share it.
- You can go on editing meanwhile. A video or a frame that you save, copy or upload waits for
  the box and for the search. When the search finds something that isn't hidden yet, that file
  isn't made, and macshot tells you why: choose what to hide, then export again.

### Clips, pictures and title cards in between

Put the playhead where it should play and choose **Add › Clip or Picture…** or
**Add › Title Card**. The recording stops there, the insert plays, and the
recording goes on; the video gets longer by its length.

- At the very start it is an intro, at the very end an outro (right-click ›
  **Move to Start**, **Move to End**). Both stay at the ends when you trim the
  recording. Where you cut something out, an insert plays at the cut.
- The thin line under the block shows how far it has played. Click or drag
  there to look at any moment of it.
- **Fit** puts it into your video's frame, **Fill** covers the whole picture and
  cuts off what doesn't fit. **Transition** dissolves it in and out.
- For a clip, choose the part that plays with **Clip start** and **Clip end**,
  or select it, move the playhead inside it and press **I** (start here) or
  **O** (end here). Its volume is its own; muting the recording doesn't mute it.
- If a file is missing, the block shows a warning sign and the recording's
  picture stays up for that time. **Replace…** swaps the file and keeps the
  rest.

To join recordings, choose several files at once, or drag them onto the
timeline together. They play in name order ("Step 2" before "Step 10"). A
recording joined this way is a finished movie: restyle its pointer and webcam
in its own Studio window first, and export it from there.

Files can be dropped from Finder. On the timeline, movies and pictures play at
that moment and sounds start there. On the preview, movies and pictures lie over
the recording where you drop them, and sounds start at the playhead.

Studio keeps its own copy of every file you add, next to the video's project. What you
have removed from the video is deleted when you close the editor; until then undo brings
it back.

### Sound

The **Audio** panel (the loudspeaker) has a volume for each sound of the
recording, from 0 to 200%, which you can change while the video plays. **Mute
the recording** silences the recording, but nothing you added.

- **Clean up audio** takes the noise from behind your voice and evens it out.
  macshot works on it once, for a few seconds per minute of recording; you can
  go on editing. Only the microphone is cleaned up, and turning it off brings
  the original back. It works best on macOS 13 or later.
- **Music**: **Add › Sound…** starts a sound at the playhead. Its panel has
  volume, fades, **Skip at the start**, **Loop** and **Lower while speaking**,
  which makes way while someone speaks. How far it goes down is **Lower music
  while speaking** in the Audio panel. A sound plays at its own speed, also over
  cuts and speed changes.
- **Voiceover**: put the playhead where you want to start and choose **Add ›
  Voiceover…**. After 3-2-1 the video plays and you speak. **Space** or
  **Return** stops, **Esc** throws it away. The video is silent meanwhile; tick
  **Hear the video** if you wear headphones.
- **Click and key sounds** adds a soft sound to each click, each key press, or
  both. Key presses are there only if Show Keystrokes was on while recording.

### The webcam

For a take recorded with the camera on. Pause, point at the webcam in the
preview and drag it; drag a corner to resize it. It catches on the edges, the
margins and the middle, and Command turns that off. Double-click it to start
over. If you moved it while recording, those moves are shown until you place it
yourself; **Original** in the Camera panel brings them back.

- **Add › Camera Layout** changes the webcam for a while: **Full Screen** for a
  greeting, **Side by Side** next to the recording, or **Hidden**. It glides from
  one to the next. With **Show camera** off it appears only in its layouts.
- A text, picture or drawing that starts while the webcam fills the picture lies on
  the webcam: that is how you put your name under yourself. **Annotate** then shows
  the webcam to draw on. One that starts before it stays behind the webcam.
- **Zoom**, **Horizontal** and **Vertical** in the Camera panel choose the part
  of its picture that shows. Or hold Option and drag the picture.
- **Background › Blur** softens the room behind you, **Remove** takes it away so
  you stand in front of the recording. You are found on this Mac, nothing is
  uploaded. The first time can take up to a minute while macOS prepares this.
- **Border** sets its width and color. Off keeps the thin light rim.

### Captions

Open the **Captions** panel, pick the **Language** that is spoken and click **Generate
Captions**. The words appear while macshot listens; an hour of speech takes a minute or
two on a Mac with Apple silicon. Everything happens on your Mac. For a language it has no
speech model for yet, macOS 26 and later download one from Apple first; the panel says so
before you click.

Everyone gets captions: you, from the microphone, and whoever else is heard in the Mac's
sound, such as the others in a call. Where two speak at once, you go first. If you want
only one of them, pick **Microphone** or **System audio** under **Audio**, which is there
when the recording has both. A sound you turned down to 0% in the Audio panel gets no
captions. Where a voiceover speaks, its words count, not those under it.

- **Correct them** in the list. Click a caption to go there; click it again, or press
  **Return**, to change its words. **Tab** goes to the next one, **Esc** puts the old words
  back. Words you don't touch keep the moment they are said at. The buttons above the list
  split a caption, join it with the next one and delete it. **Find** and **Replace with**
  correct a misheard name everywhere at once.
- **Style them** with **Clean**, **Bold social**, **Karaoke** or **Minimal**, and change
  what you like: font, weight, size, color, outline, letter case, background, and where
  they stand. **Spoken word** colors the word that is being said, or puts it on a pill.
- **Subtitle files**: **Export Subtitles** saves SubRip (.srt), WebVTT (.vtt) or plain
  text with the times of the finished video. **Import Subtitles…** reads .srt and .vtt
  files in place of the captions you have. If you have cut or sped up the video, choose
  whether the file was made for the edited video or for the original recording.

### Looks, background and color

Set a video up as you like and save it as a look: **Background**, at the top,
**… › Save as New Look…**. It keeps the background, frame, pointer, clicks, zoom
style, keystrokes, webcam and captions, never your cuts, zooms, texts, music or
volumes. Pick it from the **Look** menu in any other video.

- After a change the menu says "(changed)". Pick the look again to go back to
  it, or choose **Update** with its name to keep the change. Videos that already use
  it stay as they are.
- **New recordings** chooses what the next recordings open with: the look used
  last, or one of yours. **Auto Zoom new recordings** places zooms on your clicks
  the first time a recording opens. Both are in Settings › Recording too.
- **… › Export** writes a `.shootlook` file, with the background picture inside,
  for another Mac or a colleague. **… › Import Look…** adds one.

The same panel makes a gradient of your own (click the swatch beside **Custom
gradient**), sets the padding for each side (below 0% the recording runs off
that edge), the width and color of the edge highlight, the brightness, contrast
and saturation of the recording, and the seconds the finished video takes to
fade in from black and out to black.

### Vertical and square videos

Above the preview, choose the shape, for example **9:16** for a phone or **1:1**. In the
menu beside it, **Fill and follow pointer** makes the recording fill the picture, and what
shows glides after your pointer. **Fit on background** shows the whole recording, small.
Export with the preset **Social vertical** for 1080 × 1920.

- The picture rests while you work in one area and moves on before you click somewhere
  else. It follows the pointer, not what you type: leave the pointer near the field you
  are typing in.
- To choose the part that shows yourself, turn off **Follow pointer** in the Background
  panel, then drag the picture in the preview or use **Position**. A video without pointer
  data works this way from the start.
- Censors, drawings and clicks stay on what they belong to. Titles, added pictures,
  captions and the webcam keep their place in the picture. Long titles wrap and get
  smaller until they fit.
- Automatic zooms are gentler here, because the recording is enlarged already. To get
  closer, set the zoom's level yourself.

### Exporting

- **Preset** sets everything for a destination: YouTube 1080p or 4K, Social
  vertical, Slack or email, GitHub, Docs GIF, Final Cut. **Save as Preset…**
  keeps your own settings under a name.
- **Format**: MP4 (H.264) plays everywhere. HEVC files are smaller, but older
  apps and browsers may not play them. ProRes 422 and 4444 are large files for
  Final Cut and other editing apps; 4444 can leave the canvas around the
  recording transparent. GIF plays by itself in documents and chats. **Audio
  only** saves the sound.
- **Resolution** is exactly what Save, Save As, Copy and Upload write. It is
  remembered as a choice (Original or a fixed long edge such as 1920), not as
  pixels, so it means the same thing for the next take. **Custom** takes an exact
  width and height: the video is fitted, never stretched, and your background
  fills the rest.
- **Frame rate**: the recording's own, or 60, 30, 25 or 24.
- **File size**: under 10, 25 or 50 MB, or a number you type. macshot gives up
  quality first, then frame rate and resolution. The line at the bottom says
  what you will get, and warns when small text may be hard to read or the video
  is too long for the limit.
- While it exports, the panel and the progress window show frames per second
  and the time left.
- The photo button above the preview saves, copies or opens the frame under the
  playhead.

Good to know:

- Every finished file is compared with the edit before it replaces an earlier
  one. If something is missing, the export fails and the earlier file stays.
- GIFs default to the on-screen size, at most 1280 px on the long edge (a
  video only slightly larger, up to 1306 px, keeps its own size), and
  remember their own size.
- MP4 exports put all sound in one track, so Slack, Chrome, Discord and GitHub
  play it.
- You can close Studio during an export. The result still arrives: "Saved
  to …" with **Show in Finder**, the clipboard for Copy, or the link for
  Upload. Failures show an error.
- **Esc** in Studio never cancels an export. Use **Cancel** in the progress
  panel, which stays in front of the editor.

## Recording a product demo, step by step

1. **Prepare the screen.** Close unrelated windows and size the app window to
   the shape you want (for example 1920×1080 for a 16:9 video). Put chat, mail
   and your password manager on **Never record these apps** once.
2. **Set up once.** In Settings › Recording turn on **Editable pointer,
   clicks and keystrokes**. Set Show Keystrokes to **Shortcuts Only** unless
   the typing is part of the demo, and choose 30 or 60 fps.
3. **Audio.** Turn on the microphone for narration and system audio if the
   app makes sounds. The meter in the recording bar shows that the microphone
   hears you. If you follow a script, put it into the **Speaker Notes**.
4. **Record.** ⌃⇧⌘R, click the window to snap to it, start. Move the pointer
   deliberately and pause before each click. Use pause rather than stopping
   between sections, **Restart** after a false start, and **Mark Moment** where
   something important happens.
5. **Edit in Studio.** Start in **Speed & Markers**: **Add Zooms at Markers**, then
   **Speed Up Idle Time**. **Remove Pauses & Filler Words** cuts the rest of the dead
   time. Let auto zoom follow the clicks where you marked nothing, and adjust the zooms
   that matter. Pick your saved look, or add a background and padding and save them as
   one. Turn on **Clean up audio**, open with a title card or the webcam in full screen,
   and generate captions if the video will play muted.
6. **Export.** Pick the preset for where it goes. By hand: MP4 at 1920 for
   Slack, docs and presentations; GIF (1280 or smaller) for READMEs and pull
   requests. **Copy** pastes the file into Slack or Mail directly. For YouTube, **Copy
   Chapters** writes the chapters for the description.

For screenshots in the same demo, set the beautify style once so every image
matches. Use the Number tool for numbered steps and Highlight to spotlight the
feature being shown.

## Privacy checklist

- Keep Show Keystrokes on **Shortcuts Only** for anything involving logins.
- Censor secrets in screenshots before sharing, with Solid, Erase or Scramble.
- In videos, let Studio look for them (**Add › Find Private Information…**) and hide them
  with Solid.
  Automatic redaction finds a lot, but check the result.
- `macshot://` links (for Raycast, Alfred or Shortcuts) are off by default,
  because any app or a web page you allow could trigger a capture. Turn them on
  only if you use them: **Settings › General**.
- In recordings, put apps with private content on **Never record these apps**.
  Notification banners are left out by default.
- Uploads go only where you configure them. macshot Offline has none.
- Take a test screenshot after hiding notification banners and the menu bar
  extras you don't want shown.

## Settings worth knowing

- **General**: Launch at login (it shows whether macOS will really open
  macshot at login, with an **Open Login Items** button when approval is
  pending), the menu bar icon, toolbar appearance (Dark, Light or Follow
  System) and `macshot://` links.
- **Capture**: output format and quality, save folder and file name template,
  window shadows, the magnifier, what Return and a double-click do, and what
  history keeps of a redacted capture.
- **Tools**: which tools the toolbar shows and their options, and the style of
  automatic redactions.
- **Recording**: frame rate, audio, keystrokes, the editable pointer, the
  recordings folder, the clean-up and what happens after recording.
- **Shortcuts**: global hotkeys, tool keys, undo and redo chords.
- **Uploads**: imgbb, Google Drive and S3 accounts (not in macshot Offline). Some S3
  services want the bucket's name in the host: set **Addressing** to **Virtual host**.
- **Permissions**: what macshot may use, and a button to change it.
- **About**: the build's version and commit, and **Copy Diagnostics** for bug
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
| Studio says "The saved edits couldn't be used. A copy is kept." | The project file is damaged, or the video has another length than before. The old edits are next to the recording, with `.old` in the name. |
| Click highlights or keystrokes are missing | Grant Input Monitoring in System Settings › Privacy & Security, then record again. |
| Something else is wrong | See [Reporting a problem](#reporting-a-problem). |

### Reporting a problem

1. Look at **Settings › Permissions** first. Is macshot on in System Settings but
   "not allowed" here? Remove it there with the minus button and allow it again.
   This can happen after a build that is signed differently.
2. **Settings › About › Copy Diagnostics**, then paste the text into your message.
   It takes a few seconds. It has macshot's version, how the last run ended, your
   Mac's model, macOS and displays, the permissions, your shortcuts, the settings
   that matter and macshot's last log lines. Your name, file names, folders, links
   and keys are left out, and so is everything you typed or captured. Read it
   before you send it anyway.
3. After a crash, add the report macOS wrote: [fork.md](fork.md#crash-reports).

Do captures appear slowly? Quit macshot and run this in Terminal, open macshot and
capture a few times:

```bash
defaults write com.sw33tlie.macshot.macshot debugTimingTrace -bool true
```

The times are in `~/Library/Containers/com.sw33tlie.macshot.macshot/Data/Library/Application Support/macshot/timing.log`.
Turn it off again with `defaults delete com.sw33tlie.macshot.macshot debugTimingTrace`.
