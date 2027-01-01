# Changes in this fork

This repository, [Am0stafa/Shoot](https://github.com/Am0stafa/Shoot),
is a modified version of [macshot](https://github.com/sw33tLie/macshot) by
sw33tLie. It is licensed, like the original, under the GNU General Public
License v3.0 (see [LICENSE](LICENSE)). It is an unofficial fork, not
affiliated with or endorsed by the upstream author. As section 5(a) of the
license requires, this file states that the program was modified and when.

The complete record of the modifications is the commit history of the
`production-ready` branch since upstream's `main`:
`git log --no-merges upstream/main..production-ready`, or on GitHub,
[main...production-ready](https://github.com/Am0stafa/Shoot/compare/main...production-ready).
How the fork is built, installed and kept in sync is in
[docs/fork.md](docs/fork.md).

Add a dated line here when a change lands on `production-ready`. Fork notes
never go in `CHANGELOG.md`, which follows upstream.

## 2026-12-28

### Second round: Studio, recording and screenshots

A second look at the forks of macshot, and at what people ask of
[Recordly](https://github.com/webadderallorg/Recordly), an open source screen
recorder. Recordly is under the AGPL, so only ideas and reported problems were
taken from it, never code.

#### Studio, the video editor

- **Drawings and overlays.** Arrows, boxes, numbers, highlights and text
  appear and disappear when you choose, with animated entrances. Movies with
  transparency and pictures lie over the recording. Move, scale and rotate
  them on the preview, and animate position, size, rotation and opacity with
  keyframes (ported from dixmcmillan's fork and reworked).
- What a drawing hides under a censor, a blur or a solid shape stays hidden from
  its first frame to its last, whatever entrance it has, also while a zoom
  blurs the picture and where the webcam comes and goes. A magnifier shows what
  it magnifies, never what is hidden there.
- **Clips, pictures and title cards** play between two moments of a
  recording, before it as an intro or after it as an outro. The recording
  waits and is silent meanwhile; music and voiceover go on. Several recordings
  can be joined, and files can be dropped from Finder on the timeline or on
  the preview.
- **Sound.** Add music and other sounds, with volume, fades, loop and a
  waveform. Music gets quieter by itself while someone speaks. Record a
  voiceover while the video plays; what you said is kept if macshot crashes.
  Clean up audio takes the noise from behind the voice and evens it out (the
  one-click idea comes from mrimpossible1's fork, bd299e08 and 5eb76eca).
  Microphone and system audio have volumes of their own, from 0 to 200%. Soft
  click and key sounds can be added to what was clicked and typed.
- "Mute the recording" silences only the recording. Music, voiceovers and
  inserted clips keep playing, in the preview and in every export.
- **Webcam layouts** on the timeline: full screen, beside the recording, or
  hidden, gliding from one to the next. Drag the webcam anywhere on the
  preview, zoom into its picture, blur the room behind the person or remove
  it (on this Mac, nothing is uploaded), and give it a border.
- **Looks.** Save how a video looks under a name and use it for any other
  video, or pass it on as a `.shootlook` file. New recordings can open with
  one of them, and with zooms already placed (off by default; both started
  from mrimpossible1's fork, 2936b2cc).
- Gradients of your own, padding for each side, shadow size, border width and
  color, click size, opacity and duration, a color for right clicks, a Pulse
  click effect, a pointer that keeps its size in a zoom, brightness, contrast
  and saturation of the recording, and a fade from and to black.
- **Vertical and square videos from a screen recording.** The recording can
  fill a 9:16, 1:1 or 4:5 canvas, and the window it is seen through follows
  the pointer calmly, or stays where you drag it. Texts, captions and the
  webcam keep their place, and zooms go on top. It exports at up to
  1080 × 1920. Until now such a video had the whole recording small in the
  middle.
- **Captions from speech** use the recognizers of macOS 26 where they are there:
  46 languages, on this Mac only, without a permission, an hour of speech in a
  minute or two. macOS downloads the model for a language from Apple once, only
  after you ask for captions in it. Both sides of a recorded call get captions,
  in the order they speak, and so do voiceovers. Older systems keep the
  recognizer they had (which recognizer for which language follows
  dixmcmillan's 16a1a16f, without its part that sends sound to a server).
- **Captions break where a reader would**, at sentences and pauses, and know
  when each word is said: the spoken word can change its color or stand on a
  pill. They have fonts, weights, colors, outlines, letter case, a free height
  and four ready-made styles. A list shows them as text to edit, split, join,
  delete, and to find and replace in. SubRip and WebVTT files can be imported,
  for the recording or for the edited video, and both and plain text exported
  (the reader for such files is ported from the same commit).
- Remove Pauses hears everybody in a recorded call, not only your microphone.
- **Quicker editing.** J, K and L play backwards, stop and play, faster with
  each press. ⌘L plays a selected item over and over, ⌘D duplicates it, Option
  with the arrow keys moves it by a frame, and X marks where a cut starts and
  ends. The keyboard button lists every key.
- **Speed & Markers** finds the stretches where nothing happens (no pointer,
  keys, speech, sound or movement on the screen) or where someone only types,
  and plays them 2 to 8 times faster. It lists all markers with their times,
  makes a zoom at each, and copies them as chapters for YouTube. Moments marked
  while recording are there from the start.
- Zooms have arrows from one to the next, a level and a speed for all of them,
  and can be removed at once. One you moved is kept by the next Auto Zoom.
- An hour-long recording with hundreds of zooms stays quick to work with, and its
  timeline pictures appear from the start of what you see. They used to come
  slowly, or not at all.
- **A cover follows what it hides.** Put a blur, a pixelation or a solid box
  over a name or an address and choose Follow: the box goes along when the page
  scrolls or the window moves, forwards and backwards, until it is out of
  sight. Dragging the box corrects it from that frame on. Where macshot loses
  what is under it, the box waits there, larger, and the place is marked for
  you to check (upstream issue #409). The small pictures along the timeline
  and the frame you draw on show nothing of what is covered. A video that you save
  while a box is still being followed waits for it.
- **Find Private Information…** reads the text of a whole recording and lists the e-mail
  addresses, card numbers, passwords, keys and other private text it finds, each with a
  small picture and the time it is in sight. You choose what to hide, and every one gets a
  cover that goes along with it, each time it is in sight. macshot says where it couldn't
  read the screen, also for the moment in which something private comes or goes with an
  animation. All of it happens on this Mac, and what was read is never stored.
- **Exports** as H.264 or HEVC MP4, ProRes 422 or 4444 (also with a
  transparent background), GIF, or the sound alone. Choose the frame rate, an
  exact size, or a file size such as "under 10 MB", and save it all as a
  preset (presets after dixmcmillan's fork). Progress shows frames per second
  and the time left. Any frame can be saved or copied as a picture.
- Every finished file is compared with the edit (length, frames, size, codec,
  sound) before it replaces the one at the destination. If something is
  missing the export fails and says so, and the earlier file stays.
- Fixed: exporting a take with microphone and system audio and a speed change
  could hang at "Exporting…" now and then. An export that gets stuck inside macOS
  starts over once by itself now and says so. If that doesn't help it ends with an
  error, and Cancel always works, also for a GIF.
- Fixed: a freeze in a movie that was trimmed in Photos or QuickTime Player showed
  another frame for a part of its length.
- Fixed: a blur or box that begins or ends between two frames of the recording came late
  or left early, and what it hides showed for that long.
- Fixed: High exports of 60 fps takes above 1080p had only 30 frames per
  second. High is sharper than before; such a take makes a clearly larger
  file now, because all its frames are in it.
- Fixed: movies with wide or HDR colors came out paler, and GIFs darker, than
  the video. Texts were soft inside a zoom.
- Fixed: a trim to a tenth of a second could export the whole recording, and
  texts and effects stayed one frame longer than set.
- Fixed: choosing a color with the mouse was dozens of steps to undo. When
  captions or a pause search finished while you typed, the next letters cut the
  video or added zooms.
- Fixed: a saved GIF or a copied recording in a shared folder couldn't be opened
  by anyone else. A background picture wasn't kept for the next recording.
- Fixed: one damaged record in the pointer data could give a recording a
  pointer that never ends, or none.
- Saved edits that can't be used, for example after the file was replaced by
  another video, are kept beside it, and the editor says so. They used to be
  overwritten. A file you added to a video and removed again is deleted from the
  project's folder when the editor closes.

#### Recording

- The recording bar has Restart and Discard. Both move the recording to the
  Trash, and ask first once 30 seconds are recorded.
- Shortcuts for pause/resume, restart, discard and mark moment (Settings ›
  Shortcuts, unassigned), held only while a recording runs, and links for
  automation such as `macshot://pause-recording`. A link can't throw away a
  recording longer than 30 seconds.
- Mark Moment flags an important moment while recording, for the editor.
- The menu bar shows the elapsed time. A click still stops the recording; a
  right-click opens a menu.
- Recordings with microphone and system audio get one mixed audio track
  without a question, because most players and websites play only the first
  track. Settings › Recording › Audio tracks changes that. The original stays
  in the recordings folder, and recordings that open in Studio keep both.
- The bar shows the microphone's level and warns when nothing is heard. When
  the chosen microphone isn't connected, macshot asks before it records; such
  a recording used to fail after its countdown.
- Clean recordings (Settings › Recording): leave out desktop icons and widgets
  (off at first), notification banners, macshot's own previews and pins, and
  any app you list, its sound included. An app on the list stays out even when
  it is opened in the middle of a recording; if macOS doesn't allow that, the
  recording pauses, beeps and says which app is in the way. Keys typed into
  such an app are never stored (desktop icons after andresguibarra/garabatapp,
  the rest after ideas in the forks of iTvX and lifedever).
- Pins can stay on screen while you record: you see them, the video doesn't.
- Speaker notes: a window for your text that stays above everything and is in
  no recording and no screenshot made with macshot. It scrolls at a speed you
  choose.
- Recordings can be written in HEVC, which makes the original of a page that is
  read, typed into and scrolled about eight times smaller, and Retina displays
  can be recorded at 1x (both off by default).
- **A Recordings window** (menu bar › Recordings...) shows everything you
  recorded: search by name or date, look at one with Space, open it in Studio,
  name it, or move it to the Trash. One that is in use can't be thrown away by
  accident, and one you put back from the Trash is there again.
- **Join into One** makes one recording out of several that Studio can still
  edit, with its pointer, clicks, keystrokes, webcam and marked moments.
- Old recordings can go to the Trash by themselves (Settings › Recording, off
  by default). Named, edited and unfinished ones stay, and macshot says what it
  moved.
- Fixed: now and then a finished recording waited 15 seconds and was then
  reported as unfinished, because macOS never asked for its last frame. It was
  only offered again at the next launch.
- Fixed: after a quiet stretch in the Mac's sound or a pause in the
  microphone's, everything after it could play too early for the rest of the
  recording, and a microphone with a slow clock ended early.
- Fixed: when the disk fills up during a recording, it ends by itself while 256 MB
  are still free, and is kept whole. macshot used to see the free space of the
  start only.
- Fixed: merged microphone and system sound was only half as loud as the
  original.
- Fixed: a recording that finished later replaced what you had copied in the
  meantime. A message offers to copy it now.
- Fixed: a click on the recording bar counted as a click in the video, and the
  editor zoomed in on it.
- Fixed: after "Restart macshot", a recording that was cut off is offered even if
  the old copy took more than a minute to quit.

#### Screenshots

- Clicking a window captures that window as you see it, with an open menu or
  popover: transparent corners, nothing of what lies behind or in front of it,
  and its macOS shadow (Settings › Capture turns the shadow off; ported from
  Saafo's upstream PR #540). When it is partly covered, or hangs off the
  display, macshot captures it on its own, whole. A window in full screen has its
  toolbar in the picture.
- Capture Active Window and Capture Full Screen Instantly take the picture at
  once, without the overlay (choosing the window is adapted from Joel
  Gullo's upstream PR #420).
- Tap Option while capturing for a magnifier with the color under the
  pointer. C copies it, Shift changes the format, the arrow keys move by one
  pixel (ported from Terry Yao's upstream PR #565).
- Move Area drags a part of a screenshot somewhere else and fills the gap with
  the colors around it. What was redacted stays redacted (ported from alozs's
  upstream PR #535).
- Hold Option while dragging annotations to drag a copy of them (upstream issue
  #531). Esc puts back what you are dragging.
- Censors and spotlights can have round corners (upstream issue #407).
- A new censor style, Transparent, cuts an area out: PNG, WebP, HEIC and AVIF
  files, the clipboard and pins are see-through there (upstream issue #519).
- **Resize a picture** in the editor: its size in the top bar is a button now.
  Type a width, a height or a percentage; everything drawn on it goes along, and
  it is one step to undo. Every save panel offers a size for that one file too,
  and says how large the file gets (upstream issue #288).
- **Several captures in one picture.** Mark them in Recent Captures with ⌘-clicks, or
  choose Combine with Recent Captures... in the editor, and put them side by side, one
  below the other or in a grid (upstream issue #548).
- Every save panel has PDF among its formats. The text in the picture can be selected and
  searched for there, also in a long scroll capture, except what is hidden (upstream issue
  #396).
- A new text label starts with the whole style you picked last, bold and alignment
  included, and a change of style is a step to undo (upstream issue #408).
- S3 uploads work with services that want the bucket's name in the host (Settings ›
  Uploads, upstream issue #549).
- In the editor, Fit shows the whole picture exactly between the toolbars, also
  after a crop, a turn and undo (ported from andresguibarra/garabatapp,
  4b9d5ff9).
- The editor rotates a picture with everything drawn on it, goes back to the
  tool you had after a crop, and zooms with the trackpad at once.
- Edit Last Capture opens the newest capture with its arrows and labels still
  editable. A capture or a recording opens in one editor window only: two
  windows could each save over the other's changes.
- While a ratio or a fixed size is on, the selection says which one, so a drag
  that doesn't follow the pointer no longer looks broken (the rest of upstream
  issue #581). On a narrow display every button of the toolbar can be reached.
- The toolbars of a capture can be moved out of the way by the dots at their
  end (ported from the fork of Jovines).
- Double-clicking a selection copies it, or does the same as Enter (Settings ›
  Capture).
- Join lines in the text recognition window puts each paragraph on one line.
  Lists, tables and code keep their lines.
- A floating preview closes only when you mean it: a short scroll moves it and
  lets it slide back, and swiping back cancels. It can be dragged from its
  buttons too, and each button says what it does (ported from the upstream PRs
  #555 by Artyom Lemelson and #564 by Anwarul Islam). A preview that is still
  on screen no longer gets into the next screenshot.
- Pins drag with the first click, whatever app is in front, and resize from
  their edges and corners with their size shown. 100% is the picture's own
  size. A pin stops zooming when your fingers leave the trackpad (ported from
  wangmiaozero's upstream PR #476), and at least a corner of it always stays
  where you can reach it. Pins can be see-through, let clicks through, be hidden
  from captures, and come back after a restart (Settings › Capture, off at first;
  the idea is andresguibarra/garabatapp's).
- **Scroll capture takes a page to its very end**, with every row once: the
  last rows are there, the footer or cookie banner is there once, and lists
  whose rows look almost the same keep all of them. Scroll too far at once and
  the bar asks you to scroll back, instead of leaving a gap without a word.
- Auto Scroll no longer stops in the middle of a page. When it can't go on, the
  bar says why, and you scroll on yourself. ⌃⌥A turns it on and off from any
  app, and scroll capture works without the Accessibility permission as long as
  you scroll yourself.
- Undo last part (⌃⌥Z) takes back what the last scroll added. A capture waits
  while another app's window covers the page (idea from iTvX/macshot), warns
  before the image is as long as it can get, and keeps what it has when the
  Space changes or a display is unplugged. The other displays stay free
  meanwhile (ported from lifedever/macshot).
- Pages between sidebars that follow them more slowly, or that scroll along and then stay as
  on documentation sites, are captured whole. A page can also be scrolled with the arrow
  keys or the scroller, and going back up a little no longer costs its last rows.
- Fixed: during a scroll capture the letters of the tools still worked. U uploaded the first
  screen and F pinned it, which ended the capture.
- Scroll capture compares pictures more than twice as fast, so fast scrolling
  loses its place less often (ported from dr-baker/macshot), and it no longer
  takes a sidebar that ends in the middle of the page for a fixed bar (ported
  from Max Yu's fork). The first letters of the text beside a sidebar are no
  longer wiped out (also ported from there).
- A picture that a page loads only when it comes into view is in a scroll capture
  as it looks loaded, not as a gray box, and a playing video is shown as it was at
  one moment, not in strips from many.
- Fixed: ⌘C during a scroll capture didn't copy the image unless the settings
  said so.
- Fixed: on macOS 15 macshot could crash when a capture ended (ported from
  whuib/macshot).
- Fixed: after sleep, or after plugging in or rearranging displays, the overlay
  could come up on the wrong display or in the wrong size (upstream issue #522).
- Fixed: Recent Captures copied another capture than the one you clicked when a new
  one was saved while the menu was open. The same mistake in the history panel's
  menu could delete the wrong capture.
- Fixed: with a 1x monitor as the main display, a Retina capture lost half of its
  pixels when it was beautified (the approach follows fxzer/macshot), or flipped or
  turned from its preview or in the history.
- Fixed: a capture that is longer than WebP or JPEG allows, as a scroll capture can be,
  couldn't be saved or dragged out. It is a PNG now.
- Fixed: flipping the picture in the editor left turned shapes, lines through several
  points, added pictures and translations where they were, so a cover could miss what it
  was to hide. Typed words, numbers and emoji stay readable.
- Fixed: a color picked for a selected label didn't reach its letters, and a new color was
  no step to undo. Bold or a new size for several labels gave all of them the same font
  and size. A label could lose the end of its last word when it was made bold.
- Fixed: Undo after pasting a copy of an automatic cover took all of those covers away.
- Fixed: Done in the editor's top bar was dark on dark on a Mac in light mode, and some
  hints in Settings lost their last line in Czech, Spanish, French and other languages.
- Fixed: images saved at standard resolution, and the pictures in the history,
  had a darker or see-through line along their edges.
- Fixed: ⌘Z after moving a slider for a selected arrow or box undid the step
  before it, and closing the editor right after such a change lost it without a
  question.
- Fixed: a new capture started with the color, sizes, styles and Beautify picture
  of an earlier one, not with those you picked last in an editor window.

#### Redaction and privacy

- The censor tool starts with Solid, and a tooltip on each style says what it
  leaves of the original. New style Scramble (ported from Kianuni's upstream
  PR #583).
- Every pixel a censor touches is covered in every output. The original could
  show at the edges, under copies of a censor, after switching the style, and
  inside a loupe.
- Fixed: text behind a redaction on a see-through window, such as a terminal,
  could be read from the transparency of the saved picture.
- Fixed: a shape filled with 91 to 99% opacity counted as a redaction but let the original
  through, which came back when somebody changed the picture's levels. It is opaque now.
- Automatic redaction finds much more: tokens of many services, private keys,
  passwords in addresses and commands, IPv6 and MAC addresses, international
  phone numbers. It reads large captures in full detail; on a whole Retina
  display it used to find almost nothing and say nothing.
- It also finds passwords and keys that only a word beside, above or before them gives
  away, in forms, tables, commands, settings files and sentences (English words).
- It waits for macOS's accurate text model, which can take a minute the first
  time (Esc cancels). When some text could be read only roughly, the covers stay,
  macshot says so, and nothing is copied or saved by itself.
- Copy, Save, Pin, Upload and all other outputs wait for a redaction that is
  still running. If it finds nothing or fails, macshot says so and nothing
  leaves.
- History keeps only the finished picture of a capture with a redaction
  (Settings › Capture brings the old behavior back; ported from Gilad Peleg's
  fork). Saving a `.macshot` project with redactions asks whether to flatten
  them. Translate no longer sends covered text to the translation service.
- Saved images carry the mark macOS gives its own screenshots, so Spotlight
  finds them (Settings › Capture; ported from coledeb's upstream PR #572).
- Save All keeps the previews of files it could not save. A file you dragged
  out, shared or copied stays for at least a day (it was five minutes at the
  next launch). Answers from the network are no longer cached on disk (ported
  from Artyom Lemelson's upstream PR #570).

#### The app

- Settings › Permissions lists every permission macshot can use, what it is
  for and whether macshot has it, with a button that asks macOS or opens the
  right page of System Settings. macOS 27 calls Accessibility "Device Control and
  Data Access"; macshot says so wherever it asks for it.
- Settings › About › Copy Diagnostics copies a text for a problem report:
  version, Mac, displays, permissions, settings and macshot's last log lines,
  without names, paths, links, keys or anything typed or captured. macshot
  notices when its last run ended without quitting and says so there.
- The system log no longer gets file names or other names from macshot, and
  every failure macshot shows is logged.
- The suite has about 4,100 tests now. They are built with the optimizer, which
  makes the slowest of them a hundred times as fast: all of them take about 20
  minutes on an M1 Max. Fork CI tests each variant in a job of its own.

## 2026-12-22

- The three branches the first round left out are finished and merged. They
  cover screenshot output, starting a recording, and the Studio timeline.
- Screenshots keep the text you are still typing: Copy, Save, Pin, Upload,
  OCR and Done include it, and closing the editor asks about it. Editing a
  label again can't lose it any more, and one undo brings back its old
  wording (partly ported from lifedever/macshot).
- Screenshots keep every pixel: Copy, Save, Open in Editor, crops, flips,
  effects, `.macshot` projects and selections across displays no longer
  resample the capture, also when an image is neither 1x nor 2x. Plain
  captures of most of a screen are ready faster (ported from
  dr-baker/macshot).
- Recording setup shows the live screen instead of a frozen picture, and
  what surrounds the area stays dimmed until the take ends (ported in part
  from lifedever/macshot). With "Hide recording controls" on, only the border
  stays once the take starts.
- A capture delay counts down once and leaves your app in front, so its menus
  and hover states stay open. Esc calls it off from any app, and so does the
  record shortcut for a recording. The countdown follows the toolbar's Dark
  or Light look.
- Previews of earlier screenshots no longer end up in a recording.
  Double-clicking or pressing Command-C during recording setup no longer
  takes a screenshot instead. The microphone and camera alerts show above
  the overlay, and opening System Settings from one ends the setup.
- Studio plays its preview at 1x, 1.5x or 2x (ported from Matthew Feroz's
  upstream PR #545), and dragging on the timeline no longer makes the
  preview flash.
- Studio can remove pauses and filler words, using speech recognition on
  this Mac (ported from mrimpossible1/macshot-fork). It keeps what moves or
  changes on screen and your own texts, zooms and freeze frames, and one
  undo or Restore Removed Pauses brings everything back.
- Studio's zoomed timeline stays where you scroll it. Esc never cancels an
  export; its progress panel stays above the editor, also after a capture.
- With "Show capture overlay only on the display under the pointer", an app
  you switch to on another display during a capture is still in front when
  the capture ends. macshot used to bring back the app that was in front when
  the capture started.

## 2026-12-21

- Merged upstream's changes through 4.5.0-beta.4.
- With upstream's new "Show capture overlay only on the display under the
  pointer", an app you click on another display keeps the keyboard during a
  capture. The overlay used to take it back, so typing there could select
  the whole dimmed display, pick tools or even upload the capture.
- With upstream's new "Show capture overlay only on the display under the
  pointer", Capture Last Area dims the display its area is on, as it does
  upstream, and that display is captured first. The fork's capture flow
  hid the request from upstream's check, so only the pointer's display
  dimmed, and an area on another display wasn't restored.
- `scripts/build-local.sh` builds in a terminal with a UTF-8 locale, where it
  used to stop before building anything and still exit 0. A run that stops
  early now fails, `scripts/test-build-local.sh` included, and fork CI's
  build job, which passed without building, now needs both apps.

## 2026-12-05

- Recording: with Show Keystrokes set to Shortcuts Only, typed text is no
  longer stored with the take or shown in Studio; area recordings are pixel
  exact (upstream PR #536); trackpad taps count as clicks; the display stays
  awake while a take records (not while paused); the keyboard event tap is
  re-enabled when macOS turns it off.
- Recording durability: microphone audio no longer drops a sample at buffer
  joins (buzzing); a take that ends with a problem but plays is kept and
  opened; a slow finalization no longer deletes the take; takes cut off by a
  crash, or never delivered (Quit, a failed finalization), are offered at
  each launch until the notice is answered.
- Studio exports: Save, Copy and Upload write the size the Resolution menu
  shows; microphone and system audio are mixed into one track; GIFs default
  to the on-screen size (at most 1280 px, or their own size when only
  slightly larger) and encode in parallel; export
  results are reported after the editor closes; the editable pointer lands
  exactly on every click.
- Images: Retina output is tagged 144 DPI so it pastes at its on-screen size;
  WebP converts Display P3 to sRGB; clipboard formats encode in parallel.
- Capture lifecycle: a stale or revoked Screen Recording grant shows the
  permission window instead of a gray capture; Launch at login shows its real
  state and survives reinstalls; Esc works after Command-Tab mid-capture.
- Daily use: macshot no longer becomes the default app for videos or images;
  global shortcuts other than Capture Area moved to Control-Shift-Command;
  refused shortcuts are reported; macshot:// links are off until enabled;
  `macshot://open?file=` opens videos in the video editor; macOS 27 menu
  icons and a monospaced-font crash are fixed.
- [docs/USER_GUIDE.md](docs/USER_GUIDE.md) describes daily use, including a
  product-demo recording workflow.
- macshot stays in the Dock while any image or video editor is open,
  minimized ones included, and every editor that opens puts it back
  there. A Dock
  click with only minimized windows brings one back instead of opening
  Settings. A GIF opened through the video editor no longer keeps later
  video editors from handing focus back when they close.
- `scripts/build-local.sh` asks again before quitting a copy built before
  that change when it is out of the Dock, since it may be hiding a
  minimized editor, and it verifies that new builds declare the change.
- Review fixes: a take with microphone and system audio stays on offer
  until its audio-track prompt is answered; stopping a take never waits
  forever on ScreenCaptureKit or the webcam file; Studio result and upload
  toasts never cover a failure toast or appear in captures and recordings,
  and an upload's error goes to the failure toast; Studio Copy no longer
  replaces something copied while it rendered; a forced "Shortcuts only" is
  no longer remembered for later takes; a Login Items removal survives the
  next build from source; `build-local.sh` copies the build before quitting
  the running app and `--setup` reports an Xcode that doesn't run; the
  long-export verifier accepts one mixed audio track.
- More review fixes: Studio exports only the audio tracks a player plays
  (never alternate languages or a multi-track file's sources summed),
  copies a source as is only when it is an H.264 MP4, and estimates only the
  audio the trimmed timeline keeps; keystrokes from text expanders are read
  whole, and keypad Enter, F13–F20, Help and Clear are named (⌃- shows "-");
  Esc during a delayed capture, or a delay with no display, brings back the
  hidden editor windows; the status menu shows chords resolved at launch; a
  take without frames leaves no file; Open With handles every extension of
  the claimed types; `build-local.sh` skips expired signing identities,
  notices a running copy `lsappinfo` can't see, marks untracked files dirty
  whatever `status.showUntrackedFiles` says, and leaves a stale takeover
  guard to the user; `run-tests.sh` resolves packages with the system git.
- Capture Last Area on several displays no longer shows its overlay on the
  saved display before that display is captured (the screenshot held
  macshot's own overlay); the selection waits for its display.
- The repository is now [Am0stafa/Shoot](https://github.com/Am0stafa/Shoot).
  Fork CI recognises it by its id, which a rename keeps (gated on the old
  name, every job was skipped after the rename), and the docs use the new
  name. Fork CI's accurate-OCR tests skip on runners that can't load the
  model (no Neural Engine), as GitHub's macOS 27 virtual machines can't.

## 2026-12-04

- Development builds of the OCR service no longer pin upstream's signing
  team, so Xcode's Run (Cmd+R) works without an Apple account.
- A build counts as a release, and may update itself through Sparkle, only
  when it has both a Developer ID signature and an update feed. Builds made
  from source have no feed.
- Settings › About, Copy Screen Info and the About panel show the branch
  and commit a build made from source was built from.
- Settings opens with Command-comma from editor windows too.
- `scripts/build-local.sh`:
  - the offline build keeps its OCR service;
  - every build is verified before it is installed;
  - the update feed is removed and the revision stamped;
  - dSYMs are kept, the installed build's always;
  - builds target this Mac's architecture by default;
  - a running copy is quit gracefully, after asking, and the new build
    reopened; a copy with a window open is asked about again just before
    it quits;
  - stale copies are unregistered from LaunchServices;
  - `--setup` does a first install.
- `scripts/run-tests.sh` summarizes results with jq instead of inline Python.
- Added `scripts/sync-upstream.sh`, fork CI (`.github/workflows/fork-ci.yml`)
  and [docs/fork.md](docs/fork.md). The release workflow runs only upstream.
- Localization of the note that a build made from source doesn't update
  itself.

## 2026-11-12

- Builds made from source never update themselves through Sparkle: the
  update feed ships the upstream release, which would replace them.
- Debug builds of the app no longer pin upstream's signing team.
- Added `scripts/build-local.sh` and
  `scripts/create-local-signing-identity.sh`. Together they build, sign and
  install from source, and keep permissions across rebuilds.
- Tests leave no preference files behind after a run.
