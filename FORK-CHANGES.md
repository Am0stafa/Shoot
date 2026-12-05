# Changes in this fork

This repository, [Am0stafa/abdo-macshot](https://github.com/Am0stafa/abdo-macshot),
is a modified version of [macshot](https://github.com/sw33tLie/macshot) by
sw33tLie. It is licensed, like the original, under the GNU General Public
License v3.0 (see [LICENSE](LICENSE)). It is an unofficial fork, not
affiliated with or endorsed by the upstream author. As section 5(a) of the
license requires, this file states that the program was modified and when.

The complete record of the modifications is the commit history of the
`production-ready` branch since upstream's `main`:
`git log --no-merges upstream/main..production-ready`, or on GitHub,
[main...production-ready](https://github.com/Am0stafa/abdo-macshot/compare/main...production-ready).
How the fork is built, installed and kept in sync is in
[docs/fork.md](docs/fork.md).

Add a dated line here when a change lands on `production-ready`. Fork notes
never go in `CHANGELOG.md`, which follows upstream.

## 2026-12-05

- macshot stays in the Dock while any image or video editor is open,
  minimized ones included, and every editor that opens puts it back
  there. A Dock
  click with only minimized windows brings one back instead of opening
  Settings. A GIF opened through the video editor no longer keeps later
  video editors from handing focus back when they close.
- `scripts/build-local.sh` asks again before quitting a copy built before
  that change when it is out of the Dock, since it may be hiding a
  minimized editor, and it verifies that new builds declare the change.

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
