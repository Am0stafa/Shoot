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
